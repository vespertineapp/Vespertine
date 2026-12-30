// SPDX-License-Identifier: GPL-3.0-or-later
// Packet-oriented E-AC-3 JOC reconstruction. Runs on the decoder thread only.
use openjoc_api::*;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;

const LABELS: [&str; 12] = [
    "FL", "FR", "FC", "LFE", "Lb", "Rb", "Ls", "Rs", "TFL", "TFR", "TBL", "TBR",
];

const WIDE: [&str; 16] = [
    "FL", "FR", "FC", "LFE", "Lb", "Rb", "Ls", "Rs", "Lw", "Rw", "Ltf", "Rtf", "Ltm", "Rtm", "Ltr",
    "Rtr",
];
pub struct Joc {
    labels: &'static [&'static str],
    session: OpenJocSession,
    skip: usize,
    rendered: bool,
}

impl Joc {
    fn new(wide: bool) -> Option<Self> {
        let session = OpenJocSession::new(OpenJocConfig {
            speaker_layout: if wide { "9.1.6" } else { "7.1.4" }.into(),
            drc: DrcPolicy::Disabled,
            dialnorm: DialnormMode::Analog,
            ..Default::default()
        })
        .ok()?;
        // QMF delays availability only. The speaker stage adds a physical
        // gain-block delay and returns those samples in its final drain.
        Some(Self {
            session,
            labels: if wide { &WIDE } else { &LABELS },
            skip: FINAL_LINKED_GAIN_LATENCY_SAMPLES,
            rendered: false,
        })
    }
    fn push(&mut self, data: &[u8], out: &mut [f32]) -> Option<usize> {
        let status = if data.is_empty() {
            self.session.drain().ok()?
        } else {
            self.session
                .push_packet(OpenJocPacket {
                    data,
                    pts_samples: None,
                    discontinuity: false,
                    preroll: false,
                })
                .ok()?
        };
        if status == OpenJocStatus::OutputPending {
            return None;
        }
        let mut used = 0;
        while let Some(f) = self.session.receive_frame() {
            if f.sample_rate != 48000
                || f.channel_labels != self.labels
                || f.channel_count != self.labels.len()
                || f.sample_count.checked_mul(self.labels.len())? != f.interleaved_f32.len()
                || !f.interleaved_f32.iter().all(|s| s.is_finite())
            {
                return None;
            }
            self.rendered |= self.session.renders_decoded_objects()
                && self
                    .session
                    .diagnostics()
                    .oamd_total_object_count()
                    .is_some_and(|n| n > 0);
            if !self.rendered {
                return None;
            }
            let trim = self.skip.min(f.sample_count);
            self.skip -= trim;
            let src = &f.interleaved_f32[trim * self.labels.len()..];
            let end = used + src.len();
            let dst = out.get_mut(used..end)?;
            if self.labels.len() == 16 {
                // Keep the first 12 positions identical across all scene decoders.
                for (from, to) in src.chunks_exact(16).zip(dst.chunks_exact_mut(16)) {
                    for (i, j) in [0, 1, 2, 3, 4, 5, 6, 7, 10, 11, 14, 15, 8, 9, 12, 13]
                        .into_iter()
                        .enumerate()
                    {
                        to[i] = from[j];
                    }
                }
            } else {
                dst.copy_from_slice(src);
            }
            used = end;
        }
        Some(used / self.labels.len())
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vjoc_open_scene(wide: bool) -> *mut Joc {
    catch_unwind(|| Joc::new(wide).map(Box::new).map(Box::into_raw))
        .ok()
        .flatten()
        .unwrap_or(ptr::null_mut())
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vjoc_push(
    handle: *mut Joc,
    packet: *const u8,
    size: i32,
    out: *mut f32,
    capacity: i32,
) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        if !(0..=65536).contains(&size) || !(1..=8192).contains(&capacity) {
            return None;
        }
        let data = if size == 0 {
            &[][..]
        } else if packet.is_null() {
            return None;
        } else {
            unsafe { std::slice::from_raw_parts(packet, size as usize) }
        };
        if handle.is_null() || out.is_null() {
            return None;
        }
        let decoder = unsafe { &mut *handle };
        let output = unsafe {
            std::slice::from_raw_parts_mut(out, capacity as usize * decoder.labels.len())
        };
        decoder.push(data, output)
    }))
    .ok()
    .flatten()
    .map_or(-1, |n| n as i32)
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vjoc_close(handle: *mut Joc) {
    drop(unsafe { Box::from_raw(handle) });
}
