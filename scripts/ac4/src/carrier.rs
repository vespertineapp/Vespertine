// SPDX-License-Identifier: GPL-3.0-or-later
// IEC 61937-14 normal and HBR4. Work on the original sync frames, independently
// of the scene decoder. No mixed subtypes, truncation, or partial burst seeks.
use super::*;

#[repr(C)]
pub struct CarrierInfo {
    length: u64,
    base_rate: u32,
    factor: u32,
}

pub struct Carrier {
    input: Input,
    raw: bool,
    units: Vec<Unit>,
    next: usize,
    factor: usize,
    base_rate: u32,
    length: u64,
    packet: Vec<u8>,
    burst: Vec<i16>,
    cursor: usize,
}

// Tables 5-8, 11-14. At fractional rates put each boundary at the nearest
// carrier frame. Anchor the five-frame cycle to the ETSI 103 190-2 §5.11
// counter, continuing it across a counter reset.
fn period(code: u8, phase: usize) -> Option<usize> {
    let fifths = *[
        10010, 10000, 9600, 8008, 8000, 5005, 5000, 4800, 4004, 4000, 2400, 2002, 2000, 10240,
    ]
    .get(code as usize)?;
    Some(((phase + 1) * fifths + 2) / 5 - (phase * fifths + 2) / 5)
}

fn packet(input: &mut Input, unit: Unit, raw: bool, bytes: &mut Vec<u8>) -> Option<Ac4Toc> {
    let size = unit.size as usize;
    let header = if raw { 0 } else { 4 };
    if size + header > 32752 {
        return None;
    }
    let current = input.stream_position().ok()? as i64;
    input
        .seek_relative(i64::try_from(unit.offset).ok()?.checked_sub(current)?)
        .ok()?;
    bytes.resize(size + header, 0);
    if !raw {
        bytes[..2].copy_from_slice(&[0xac, 0x40]);
        bytes[2..4].copy_from_slice(&(size as u16).to_be_bytes());
    }
    input.read_exact(&mut bytes[header..]).ok()?;
    Ac4Toc::parse(raw_payload(bytes)?).ok()
}

fn pack(bytes: &[u8], code: u8, frames: usize, factor: usize, out: &mut Vec<i16>) -> Option<()> {
    // Two complete IEC 60958 frames separate the payload from the next preamble.
    if bytes.len() + 16 > frames * 4 || !matches!(factor, 1 | 4) {
        return None;
    }
    let pc = if factor == 1 { 0x18 } else { 0x38 } | (i16::from(code) << 8);
    let pd = u16::try_from(bytes.len() * if factor == 1 { 8 } else { 1 }).ok()?;
    out.clear();
    out.extend([0xf872_u16 as i16, 0x4e1f, pc, pd as i16]);
    for w in bytes.chunks(2) {
        out.push(i16::from_be_bytes([w[0], w.get(1).copied().unwrap_or(0)]));
    }
    out.resize(frames * 2, 0);
    Some(())
}

impl Carrier {
    fn open(source: Source, raw: bool, available: u32) -> Option<(Self, CarrierInfo)> {
        let mut input = BufReader::with_capacity(65536, source);
        let (mut units, format, priming) = index(&mut input, raw, true)?;
        // Never play a hidden edit or omit part of a sync frame.
        if priming != 0 || units.is_empty() {
            return None;
        }
        let mut bytes = Vec::new();
        let mut phase = 0;
        let mut length = 0u64;
        let mut minimum = 1;
        for (i, unit) in units.iter_mut().enumerate() {
            let toc = packet(&mut input, *unit, raw, &mut bytes)?;
            if toc.base_sampling_frequency_hz()? != format.rate
                || (toc.fs_index == 0 && toc.frame_rate_index != 13)
                || (i == 0 && !toc.iframe_global)
                || (!raw && unit.start.abs_diff(length) > 1)
            {
                return None;
            }
            phase = if toc.sequence_counter == 0 && i != 0 {
                (phase + 1) % 5
            } else {
                toc.sequence_counter as usize % 5
            };
            let samples = period(toc.frame_rate_index, phase)?;
            if bytes.len() + 16 > samples * 16 {
                return None;
            }
            if bytes.len() + 16 > samples * 4 {
                minimum = 4;
            }
            unit.start = length;
            unit.sync = toc.iframe_global;
            length += samples as u64;
        }
        // MP4 movie timescale rounding can shorten the final frame by a fraction of a millisecond.
        if !raw && format.length.abs_diff(length) > u64::from(format.rate / 1000) {
            return None;
        }
        let available = if format.rate == 44_100 {
            available >> 1
        } else {
            available
        };
        let factor = [1, 4]
            .into_iter()
            .find(|&x| x >= minimum && available & x != 0)?;
        let info = CarrierInfo {
            length: length * u64::from(factor),
            base_rate: format.rate,
            factor,
        };
        Some((
            Self {
                input,
                raw,
                units,
                next: 0,
                factor: factor as usize,
                base_rate: format.rate,
                length,
                packet: bytes,
                burst: vec![],
                cursor: 0,
            },
            info,
        ))
    }
    fn seek(&mut self, frame: u64) -> Option<u64> {
        let factor = self.factor as u64;
        if frame > self.length * factor {
            return None;
        }
        self.next = if frame == self.length * factor {
            self.units.len()
        } else {
            let n = self.units.partition_point(|u| u.start * factor <= frame);
            self.units[..n].iter().rposition(|u| u.sync)?
        };
        self.burst.clear();
        self.cursor = 0;
        Some(self.units.get(self.next).map_or(self.length, |u| u.start) * factor)
    }
    fn read(&mut self, out: &mut [i16]) -> Option<i32> {
        let mut filled = 0;
        while filled < out.len() {
            if self.cursor == self.burst.len() {
                let Some(&u) = self.units.get(self.next) else {
                    break;
                };
                let toc = packet(&mut self.input, u, self.raw, &mut self.packet)?;
                let end = self
                    .units
                    .get(self.next + 1)
                    .map_or(self.length, |u| u.start);
                let samples = (end - u.start) as usize;
                if toc.iframe_global != u.sync
                    || toc.base_sampling_frequency_hz()? != self.base_rate
                    || !(0..5).any(|p| period(toc.frame_rate_index, p) == Some(samples))
                {
                    return None;
                }
                pack(
                    &self.packet,
                    toc.frame_rate_index,
                    samples * self.factor,
                    self.factor,
                    &mut self.burst,
                )?;
                self.cursor = 0;
                self.next += 1;
            }
            let n = (self.burst.len() - self.cursor).min(out.len() - filled);
            out[filled..filled + n].copy_from_slice(&self.burst[self.cursor..self.cursor + n]);
            self.cursor += n;
            filled += n;
        }
        Some((filled / 2) as i32)
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vac4_carrier_open(
    context: *mut c_void,
    read_at: ReadAt,
    len: u64,
    raw: bool,
    available: u32,
    info: *mut CarrierInfo,
) -> *mut Carrier {
    catch_unwind(|| {
        if len > i64::MAX as u64 {
            return None;
        }
        let (c, format) = Carrier::open(
            Source {
                context,
                read_at,
                len,
                pos: 0,
            },
            raw,
            available,
        )?;
        unsafe {
            *info = format;
        }
        Some(Box::into_raw(Box::new(c)))
    })
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vac4_carrier_read(
    handle: *mut Carrier,
    out: *mut i16,
    frames: i32,
) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        if !(1..=32768).contains(&frames) {
            return None;
        }
        unsafe { (&mut *handle).read(std::slice::from_raw_parts_mut(out, frames as usize * 2)) }
    }))
    .ok()
    .flatten()
    .unwrap_or(-1)
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vac4_carrier_seek(handle: *mut Carrier, frame: u64) -> i64 {
    catch_unwind(AssertUnwindSafe(|| unsafe { (&mut *handle).seek(frame) }))
        .ok()
        .flatten()
        .map_or(-1, |v| v as i64)
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vac4_carrier_close(handle: *mut Carrier) {
    drop(unsafe { Box::from_raw(handle) });
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn fractional_periods() {
        for (code, expected) in [
            (3, [1602, 1601, 1602, 1601, 1602]),
            (8, [801, 801, 800, 801, 801]),
            (11, [400, 401, 400, 401, 400]),
        ] {
            assert_eq!(std::array::from_fn(|p| period(code, p).unwrap()), expected);
        }
        assert_eq!(period(13, 0), Some(2048));
        assert_eq!(period(14, 0), None);
    }
    #[test]
    fn preambles_and_maximum_payload() {
        let mut out = vec![];
        for (factor, pc, pd) in [(1, 0xd18, 40), (4, 0xd38, 5)] {
            let n = 2048 * factor;
            pack(&[0xac, 0x40, 0, 1, 0xff], 13, n, factor, &mut out).unwrap();
            assert_eq!(
                &out[..7],
                &[
                    0xf872_u16 as i16,
                    0x4e1f,
                    pc,
                    pd,
                    0xac40_u16 as i16,
                    1,
                    -256
                ]
            );
            assert_eq!(out.len(), 2 * n);
            assert!(out[7..].iter().all(|&v| v == 0));
            assert!(pack(&vec![0; n * 4 - 16], 13, n, factor, &mut out).is_some());
            assert!(pack(&vec![0; n * 4 - 15], 13, n, factor, &mut out).is_none());
        }
    }
}
