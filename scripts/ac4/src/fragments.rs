// Vespertine: access units of a fragmented MP4 (HLS and DASH segments, CMAF), read from moof boxes.
// The core's reader sees only the empty sample tables of the init segment. ISO/IEC 14496-12 8.8.
// SPDX-License-Identifier: GPL-3.0-or-later
use std::io::{Read, Seek, SeekFrom};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Sample {
    pub offset: u64,
    pub size: u32,
    /// Composition time in media ticks, before the edit list.
    pub time: i64,
    pub duration: u32,
    pub sync: bool,
}

const MAX_MOOF_BYTES: u64 = 16 << 20;
const NON_SYNC: u32 = 0x1_0000;

fn u32_at(data: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_be_bytes(data.get(at..at.checked_add(4)?)?.try_into().ok()?))
}

fn u64_at(data: &[u8], at: usize) -> Option<u64> {
    Some(u64::from_be_bytes(data.get(at..at.checked_add(8)?)?.try_into().ok()?))
}

/// Child boxes of a payload as (type, payload). Stops at the first malformed header.
fn children(data: &[u8]) -> impl Iterator<Item = ([u8; 4], &[u8])> {
    let mut at = 0usize;
    std::iter::from_fn(move || {
        let size = u32_at(data, at)? as usize;
        let kind: [u8; 4] = data.get(at + 4..at + 8)?.try_into().ok()?;
        let (size, header) = match size {
            0 => (data.len() - at, 8),
            1 => (usize::try_from(u64_at(data, at + 8)?).ok()?, 16),
            n => (n, 8),
        };
        let end = at.checked_add(size).filter(|&e| e <= data.len() && size >= header)?;
        let payload = &data[at + header..end];
        at = end;
        Some((kind, payload))
    })
}

fn child<'a>(data: &'a [u8], kind: &[u8; 4]) -> Option<&'a [u8]> {
    children(data).find(|(k, _)| k == kind).map(|(_, p)| p)
}

/// The defaults for one track from `moov/mvex/trex`, or `None` when the movie is not fragmented.
#[derive(Clone, Copy)]
struct Defaults {
    track: u32,
    description: u32,
    duration: u32,
    size: u32,
    flags: u32,
}

fn track_id(trak: &[u8]) -> Option<u32> {
    let tkhd = child(trak, b"tkhd")?;
    match tkhd.first()? {
        0 => u32_at(tkhd, 12),
        1 => u32_at(tkhd, 20),
        _ => None,
    }
}

fn defaults(moov: &[u8], trak: &[u8]) -> Option<Defaults> {
    let track = track_id(trak)?;
    let mvex = child(moov, b"mvex")?;
    children(mvex)
        .filter(|(k, _)| k == b"trex")
        .find_map(|(_, t)| {
            (u32_at(t, 4)? == track).then_some(Defaults {
                track,
                description: u32_at(t, 8)?,
                duration: u32_at(t, 12)?,
                size: u32_at(t, 16)?,
                flags: u32_at(t, 20)?,
            })
        })
}

/// Samples of one `traf`. `moof` is the file offset of its moof box, `data_end` the end of the
/// previous traf's data.
fn traf(
    payload: &[u8],
    d: Defaults,
    moof: u64,
    data_end: &mut u64,
    time: &mut Option<u64>,
    out: &mut Vec<Sample>,
    limit: usize,
) -> Option<()> {
    let tfhd = child(payload, b"tfhd")?;
    let flags = u32_at(tfhd, 0)? & 0xFF_FFFF;
    if u32_at(tfhd, 4)? != d.track {
        return Some(());
    }
    let mut at = 8;
    let mut field = |present: bool, wide: bool| -> Option<Option<u64>> {
        if !present {
            return Some(None);
        }
        let v = if wide { u64_at(tfhd, at)? } else { u64::from(u32_at(tfhd, at)?) };
        at += if wide { 8 } else { 4 };
        Some(Some(v))
    };
    let base_offset = field(flags & 0x01 != 0, true)?;
    let description = field(flags & 0x02 != 0, false)?.map_or(d.description, |v| v as u32);
    let duration = field(flags & 0x08 != 0, false)?.map_or(d.duration, |v| v as u32);
    let size = field(flags & 0x10 != 0, false)?.map_or(d.size, |v| v as u32);
    let sample_flags = field(flags & 0x20 != 0, false)?.map_or(d.flags, |v| v as u32);
    // Only the first sample entry is the AC-4 configuration the decoder was set up with.
    if description != 1 {
        return None;
    }
    let base = match base_offset {
        Some(b) => b,
        None if flags & 0x02_0000 != 0 => moof,
        None => *data_end,
    };
    if let Some(tfdt) = child(payload, b"tfdt") {
        *time = Some(match tfdt.first()? {
            0 => u64::from(u32_at(tfdt, 4)?),
            1 => u64_at(tfdt, 4)?,
            _ => return None,
        });
    }
    let mut next = base;
    for (kind, trun) in children(payload) {
        if &kind != b"trun" {
            continue;
        }
        let version = *trun.first()?;
        let f = u32_at(trun, 0)? & 0xFF_FFFF;
        let count = u32_at(trun, 4)? as usize;
        if count > limit.saturating_sub(out.len()) {
            return None;
        }
        let mut at = 8;
        if f & 0x01 != 0 {
            next = base.checked_add_signed(i64::from(u32_at(trun, at)? as i32))?;
            at += 4;
        }
        let first_flags = if f & 0x04 != 0 {
            at += 4;
            Some(u32_at(trun, at - 4)?)
        } else {
            None
        };
        for i in 0..count {
            let mut take = |present: bool| -> Option<Option<u32>> {
                if !present {
                    return Some(None);
                }
                at += 4;
                Some(Some(u32_at(trun, at - 4)?))
            };
            let dur = take(f & 0x100 != 0)?.unwrap_or(duration);
            let len = take(f & 0x200 != 0)?.unwrap_or(size);
            let fl = take(f & 0x400 != 0)?;
            let cto = take(f & 0x800 != 0)?.map_or(0, |v| {
                if version == 0 { i64::from(v) } else { i64::from(v as i32) }
            });
            let fl = fl.or(if i == 0 { first_flags } else { None }).unwrap_or(sample_flags);
            // Without any tfdt, the first fragment starts at zero.
            let start = time.unwrap_or(0);
            out.push(Sample {
                offset: next,
                size: len,
                time: i64::try_from(start).ok()?.checked_add(cto)?,
                duration: dur,
                sync: fl & NON_SYNC == 0,
            });
            next = next.checked_add(u64::from(len))?;
            *time = Some(start.checked_add(u64::from(dur))?);
        }
    }
    *data_end = next;
    Some(())
}

/// All samples of the AC-4 track in file order, or `None` when the file has no movie fragments
/// for it.
/// `moov` and `trak` are box payloads, `file_len` the length of the whole file.
pub(crate) fn samples<R: Read + Seek>(
    input: &mut R,
    file_len: u64,
    moov: &[u8],
    trak: &[u8],
    limit: usize,
) -> Option<Vec<Sample>> {
    let d = defaults(moov, trak)?;
    let mut out = Vec::new();
    let mut time = None;
    let mut offset = 0u64;
    while offset < file_len {
        input.seek(SeekFrom::Start(offset)).ok()?;
        let mut header = [0u8; 16];
        input.read_exact(&mut header[..8]).ok()?;
        let (size, header_len) = match u32_at(&header, 0)? {
            0 => (file_len - offset, 8),
            1 => {
                input.read_exact(&mut header[8..]).ok()?;
                (u64_at(&header, 8)?, 16)
            }
            n => (u64::from(n), 8),
        };
        let end = offset.checked_add(size).filter(|&e| e <= file_len && size >= header_len)?;
        if &header[4..8] == b"moof" {
            if size > MAX_MOOF_BYTES {
                return None;
            }
            let mut moof = vec![0u8; (size - header_len) as usize];
            input.read_exact(&mut moof).ok()?;
            let mut data_end = offset;
            for (kind, payload) in children(&moof) {
                if &kind == b"traf" {
                    traf(payload, d, offset, &mut data_end, &mut time, &mut out, limit)?;
                }
            }
        }
        offset = end;
    }
    // A segment cut from a longer programme keeps that programme's clock. Play it from its first
    // fragment.
    let first = out.iter().map(|s| s.time).min()?;
    for s in &mut out {
        s.time -= first;
    }
    Some(out)
}
