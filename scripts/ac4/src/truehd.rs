// SPDX-License-Identifier: GPL-3.0-or-later
// One decoder per raw or demuxed TrueHD stream. Require the object programme
// and complete matching metadata before exposing a speaker render to Swift.
use oadec_emdf::{Oamd, PAYLOAD_ID_OAMD, container::parse_evolution};
use oadec_render::{Renderer, Trims, layout};
use oadec_spatial::program::{Program, Timeline};
use oadec_truehd::{AccessUnit, Decoder, ExtraKind};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;

#[derive(Default)]
pub struct TrueHD {
    decoder: Option<Decoder>,
    scene: Option<(Program, Renderer)>,
    timeline: Timeline,
    samples: Vec<f32>,
}

impl TrueHD {
    fn push(&mut self, bytes: &[u8], output: &mut [f32]) -> Option<usize> {
        let (au, config) =
            AccessUnit::parse(bytes, self.decoder.as_ref().map(Decoder::config)).ok()?;
        if config.sampling_frequency != 48000 {
            return None;
        }
        if let Some(sync) = &au.major_sync {
            let extra = sync.channel_meaning.extra.as_ref()?;
            if extra.has_isf() || extra.dynamic_objects() == 0 {
                return None;
            }
            if self.decoder.is_none() {
                self.decoder = Some(Decoder::new(sync, 3).ok()?);
            }
        }
        if let Some(extra) = &au.extra {
            if !extra.header_parity_ok
                || extra.parity_ok == Some(false)
                || matches!(extra.kind, ExtraKind::Truncated)
            {
                return None;
            }
            if let ExtraKind::Evolution { frame, .. } = &extra.kind
                && !frame.is_empty()
            {
                let c = parse_evolution(frame).ok()?;
                for p in c.payloads_with_id(PAYLOAD_ID_OAMD) {
                    let md = Oamd::parse(&p.data).ok()?;
                    if md.elements.iter().any(|e| !e.size_ok) {
                        return None;
                    }
                    if md.object_element().is_none() {
                        continue;
                    }
                    let program = Program::from_oamd(&md);
                    if program.isf_objects != 0
                        || program.dynamic_objects == 0
                        || program.elements() > 16
                    {
                        return None;
                    }
                    if self.scene.is_none() {
                        let render = Renderer::for_program(layout("7.1.4")?, &program)
                            .ok()?
                            .with_initial_ramp();
                        self.scene = Some((program.clone(), render));
                    }
                    let (current, renderer) = self.scene.as_mut()?;
                    if *current != program {
                        return None;
                    }
                    let base = renderer.position();
                    let offset = u64::from(p.config.sample_offset.unwrap_or(0));
                    let at = self.timeline.payload_start(base, offset, &md);
                    renderer.set_bed_distribution(
                        md.program.bed_chan_distribute,
                        &md.program.beds,
                        at,
                    );
                    if let Some(trim) = md.trim_element() {
                        let trims = Trims::from_element(trim);
                        if renderer.trims() != &trims {
                            renderer.set_trims(trims, at);
                        }
                    }
                    let mut ok = true;
                    self.timeline
                        .push(&md, base, offset, |event| {
                            ok &= renderer.push_event(event).is_ok();
                        })
                        .ok()?;
                    if !ok {
                        return None;
                    }
                }
            }
        }
        let (program, renderer) = self.scene.as_mut()?;
        if let Some(sync) = &au.major_sync {
            let extra = sync.channel_meaning.extra.as_ref()?;
            if usize::from(extra.dynamic_objects()) != program.dynamic_objects
                || usize::from(extra.channels()) != program.elements()
            {
                return None;
            }
        }
        let block = self.decoder.as_mut()?.decode(bytes).ok()?;
        if block.channels != program.elements()
            || block.channels > 16
            || block.concealed
            || block.duplicate
            || block.pcm.len() != 40
        {
            return None;
        }
        self.samples.clear();
        for row in block.pcm {
            self.samples
                .extend(row[..block.channels].iter().map(|x| *x as f32 / 8388608.0));
        }
        renderer.render(&self.samples, output);
        output.iter().all(|x| x.is_finite()).then_some(40)
    }
}
#[unsafe(no_mangle)]
pub extern "C" fn vthd_open() -> *mut TrueHD {
    catch_unwind(|| Box::into_raw(Box::<TrueHD>::default())).unwrap_or(ptr::null_mut())
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vthd_push(
    handle: *mut TrueHD,
    packet: *const u8,
    size: i32,
    out: *mut f32,
    capacity: i32,
) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        if !(10..=8190).contains(&size)
            || capacity < 40
            || packet.is_null()
            || out.is_null()
            || handle.is_null()
        {
            return None;
        }
        let data = unsafe { std::slice::from_raw_parts(packet, size as usize) };
        let dest = unsafe { std::slice::from_raw_parts_mut(out, 40 * 12) };
        unsafe { &mut *handle }.push(data, dest)
    }))
    .ok()
    .flatten()
    .map_or(-1, |n| n as i32)
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vthd_close(handle: *mut TrueHD) {
    if !handle.is_null() {
        drop(unsafe { Box::from_raw(handle) });
    }
}
