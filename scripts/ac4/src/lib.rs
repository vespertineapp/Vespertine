// Vespertine: bounded, seekable AC-4 channel and object playback.
// SPDX-License-Identifier: GPL-3.0-or-later
mod carrier;
mod ims;
mod joc;
mod render;
mod truehd;
use macindecode_ac4_bitstream::{Ac4Toc, SyncFrameIter};
use macindecode_ac4_decode::native::resampler::OutputRate;
use macindecode_ac4_mp4::reader::*;
use macindecode_ac4_scene::*;
use std::ffi::c_void;
use std::io::{self, BufReader, Read, Seek, SeekFrom};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;

type ReadAt = extern "C" fn(*mut c_void, u64, *mut u8, i32) -> i32;
struct Source {
    context: *mut c_void,
    read_at: ReadAt,
    len: u64,
    pos: u64,
}
impl Read for Source {
    fn read(&mut self, data: &mut [u8]) -> io::Result<usize> {
        let count = data
            .len()
            .min((self.len - self.pos) as usize)
            .min(i32::MAX as usize);
        if count == 0 {
            return Ok(0);
        }
        let got = (self.read_at)(self.context, self.pos, data.as_mut_ptr(), count as i32) as usize;
        if got > count {
            return Err(io::ErrorKind::InvalidData.into());
        }
        self.pos += got as u64;
        Ok(got)
    }
}
impl Seek for Source {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        self.pos = match to {
            SeekFrom::Start(n) => Some(n),
            SeekFrom::Current(n) => self.pos.checked_add_signed(n),
            SeekFrom::End(n) => self.len.checked_add_signed(n),
        }
        .filter(|&p| p <= self.len)
        .ok_or(io::ErrorKind::InvalidInput)?;
        Ok(self.pos)
    }
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Format {
    length: u64,
    rate: u32,
    mask: u32,
    objects: u32,
    ims: u32,
    scene_channels: u32,
}

impl Format {
    fn channels(self) -> usize {
        if self.scene_channels != 0 {
            self.scene_channels as usize
        } else {
            self.mask.count_ones() as usize
        }
    }
}

#[derive(Clone, Copy)]
struct Unit {
    offset: u64,
    size: u32,
    start: u64,
    sync: bool,
}

const MAX_UNITS: usize = 1_000_000;
type Input = BufReader<Source>;

fn raw_payload(bytes: &[u8]) -> Option<&[u8]> {
    let frame = SyncFrameIter::new(bytes).next()?.ok()?;
    if frame.total_size != bytes.len() || frame.verify_crc(bytes) == Some(false) {
        return None;
    }
    Some(frame.raw_frame)
}

fn index(input: &mut Input, raw: bool, carrier: bool) -> Option<(Vec<Unit>, Format, u64)> {
    let mut units = Vec::new();
    let mut format = Format::default();
    if raw {
        let mut bytes = Vec::new();
        let mut offset = 0;
        while read_sync_frame(input, &mut bytes).ok()? {
            if units.len() >= MAX_UNITS {
                return None;
            }
            let toc = Ac4Toc::parse(raw_payload(&bytes)?).ok()?;
            let rate = toc.base_sampling_frequency_hz()?;
            if format.rate != 0 && rate != format.rate {
                return None;
            }
            format.rate = rate;
            units.push(Unit {
                offset,
                size: bytes.len() as u32,
                start: format.length,
                sync: toc.iframe_global,
            });
            // A raw carrier has its own IEC clock. In particular, 29.97,
            // 59.94 and 119.88 fps have no fixed-size PCM frame.
            if !carrier {
                format.length += u64::from(
                    OutputRate::from_toc(&toc)?.frame_samples(toc.codec_frame_len_base(1)?)?,
                );
            }
            offset += bytes.len() as u64;
        }
        return Some((units, format, 0));
    }
    let bytes = read_mp4_metadata(input, MAX_METADATA_BYTES).ok()?;
    let media = bytes.metadata().ok()?;
    if media.sample_count() as usize > MAX_UNITS {
        return None;
    }
    let timeline = media.presentation_timeline::<16>().ok()?;
    let rate = media.dsi().base_sampling_frequency.hz();
    let span = timeline.media_span_samples(rate).ok()??;
    if span.start_sample != 0 || timeline.media_edit_count() > 1 {
        return None;
    }
    let priming = timeline.priming_samples(rate).ok()?;
    let mut end = 0;
    for info in media.sample_infos() {
        let s = info.ok()?;
        validate_sample_range(s, bytes.file_len).ok()?;
        if s.size == 0 || s.size as usize > MAX_ACCESS_UNIT_BYTES {
            return None;
        }
        let start =
            u64::try_from(timeline.media_time_samples(s.composition_time, rate).ok()?).ok()?;
        if start != end {
            return None;
        }
        let next = s.composition_time.checked_add(i64::from(s.duration))?;
        end = u64::try_from(timeline.media_time_samples(next, rate).ok()?).ok()?;
        if end <= start {
            return None;
        }
        units.push(Unit {
            offset: s.offset,
            size: s.size,
            start,
            sync: s.is_sync,
        });
    }
    // Movie timescale rounding can put the edit a fraction of a millisecond beyond the last sample.
    format.length = timeline
        .presentation_duration_samples(rate)
        .ok()?
        .min(end.checked_sub(priming)?);
    format.rate = rate;
    Some((units, format, priming))
}

fn speaker(s: SpeakerLabel) -> Option<u32> {
    use SpeakerLabel::*;
    Some(match s {
        Left => 1,
        Right => 2,
        Center => 4,
        Lfe => 8,
        LeftRear => 16,
        RightRear => 32,
        LeftSurround => 0x200,
        RightSurround => 0x400,
        TopFrontLeft => 0x1000,
        TopFrontRight => 0x4000,
        TopRearLeft => 0x8000,
        TopRearRight => 0x20000,
        _ => return None,
    })
}

fn session() -> Ac4DecoderSession {
    Ac4DecoderSession::new(
        Ac4DecoderConfig::new(PresentationSelection::Index(0)).with_decode_mode(DecodeMode::Full),
    )
}

pub struct Decoder {
    input: Input,
    raw: bool,
    units: Vec<Unit>,
    format: Format,
    priming: u64,
    session: Ac4DecoderSession,
    renderer: render::Renderer,
    estimate_ims: bool,
    wide: bool,
    spatial: Option<ims::Estimate>,
    stereo: Vec<f32>,
    next: usize,
    packet: Vec<u8>,
    pcm: Vec<f32>,
    cursor: usize,
    position: u64,
}

// An audio sync does not imply an independent IMS control. Until the first
// presentation has been identified, keep the priming history as well.
fn preroll_start(units: &[Unit], format: Format, estimate_ims: bool, target: u64) -> usize {
    if format.ims == 3 || (estimate_ims && format.channels() == 0) {
        return 0;
    }
    let before = target.saturating_sub(u64::from(format.rate));
    let restart = units.partition_point(|u| u.start <= before);
    units[..restart].iter().rposition(|u| u.sync).unwrap_or(0)
}

impl Decoder {
    fn open(source: Source, raw: bool, estimate_ims: bool, wide: bool) -> Option<Box<Self>> {
        let mut input = BufReader::with_capacity(65536, source);
        let (units, format, priming) = index(&mut input, raw, false)?;
        if format.length == 0 {
            return None;
        }
        let mut d = Box::new(Self {
            input,
            raw,
            units,
            format,
            priming,
            session: session(),
            renderer: Default::default(),
            estimate_ims,
            wide,
            spatial: None,
            stereo: Vec::new(),
            next: 0,
            packet: vec![],
            pcm: vec![],
            cursor: 0,
            position: 0,
        });
        d.seek(0)?;
        Some(d)
    }

    fn decode(&mut self) -> Option<()> {
        let unit = *self.units.get(self.next)?;
        let distance = i64::try_from(unit.offset)
            .ok()?
            .checked_sub(self.input.stream_position().ok()? as i64)?;
        self.input.seek_relative(distance).ok()?;
        self.packet.resize(unit.size as usize, 0);
        self.input.read_exact(&mut self.packet).ok()?;
        let data = if self.raw {
            raw_payload(&self.packet)?
        } else {
            &self.packet
        };
        let context = AccessUnitContext::new(self.next as u64)
            .with_source_sample_start(unit.start as i64)
            .with_priming_samples(self.priming)
            .with_presentation_sample_start(unit.start as i64 - self.priming as i64);
        let result = self
            .session
            .decode_access_unit(AccessUnit::new(data, context))
            .ok()?;
        if !matches!(result.status(), DecodeStatus::Decoded) {
            return None;
        }
        self.pcm.clear();
        self.cursor = 0;
        for frame in result.frames() {
            if frame.timeline().sample_rate() != self.format.rate {
                return None;
            }
            if frame.presentation().path() == ScenePath::Ajoc {
                if self.format.channels() != 0 && self.format.objects == 0 {
                    return None;
                }
                self.renderer.render(frame, self.wide, &mut self.pcm)?;
                self.format.scene_channels = if self.wide { 16 } else { 12 };
                self.format.objects = frame.objects().len() as u32;
                continue;
            }
            if self.format.objects != 0 || frame.presentation().path() != ScenePath::ChannelBased {
                return None;
            }
            if let Some(ims) = frame.ims_metadata() {
                if self.format.ims == 0 {
                    self.format.ims = match ims.source_content() {
                        ImsSourceContent::DolbyAtmos => 2,
                        _ => 1,
                    };
                }
            }
            let [bed] = frame.beds() else { return None };
            if !matches!(bed.source(), SceneElementSource::NativeChannels { .. }) {
                return None;
            }
            let mut mask = 0;
            let channels = bed.components().len();
            let frames = frame.timeline().duration_samples() as usize;
            if channels == 0 || channels > 12 || frames == 0 || frames > 16384 {
                return None;
            }
            let base = self.pcm.len();
            self.pcm.resize(base + channels * frames, 0.0);
            for component in bed.components() {
                let bit = speaker(component.speaker())?;
                if mask & bit != 0 {
                    return None;
                }
                mask |= bit;
            }
            let estimate = self.estimate_ims
                && self.format.rate == 48000
                && mask == 3
                && frame.ims_metadata().is_some();
            let output_mask = if estimate { 0 } else { mask };
            if self.format.channels() != 0
                && (self.format.mask != output_mask || (self.format.ims == 3) != estimate)
            {
                return None;
            }
            self.format.mask = output_mask;
            for component in bed.components() {
                let c = (mask & (speaker(component.speaker())? - 1)).count_ones() as usize;
                let samples = component.plane().samples();
                if samples.len() != frames {
                    return None;
                }
                for (i, &s) in samples.iter().enumerate() {
                    if !s.is_finite() {
                        return None;
                    }
                    self.pcm[base + i * channels + c] = s;
                }
            }
            if estimate {
                self.format.ims = 3;
                self.format.scene_channels = if self.wide { 16 } else { 12 };
                // Close the previous overlap before resetting a discontinuous scene.
                self.stereo.clear();
                self.stereo.extend_from_slice(&self.pcm[base..]);
                self.pcm.truncate(base);
                if (frame.diagnostics().discontinuity()
                    || frame.diagnostics().configuration_changed())
                    && let Some(mut prev) = self.spatial.take()
                {
                    prev.finish(&mut self.pcm)?;
                }
                let estimate = self
                    .spatial
                    .get_or_insert_with(|| ims::Estimate::new(self.wide));
                for control in frame.ims_metadata()?.payloads() {
                    if let Some(header) = control.spatial_control_header()
                        && control.bytes().len() > 2
                    {
                        let independent = header.audio_frame_marker
                            == macindecode_ac4_bitstream::emdf::ImsAudioFrameMarker::Independent;
                        estimate.control(control.codec_sample_start(), independent);
                    }
                }
                estimate.render(
                    frame.timeline().codec_sample_start(),
                    &self.stereo,
                    &mut self.pcm,
                )?;
            }
        }
        self.next += 1;
        if self.next == self.units.len()
            && let Some(spatial) = &mut self.spatial
        {
            spatial.finish(&mut self.pcm)?;
        }
        if self.pcm.is_empty() && self.spatial.is_none() {
            return None;
        }
        Some(())
    }

    fn seek(&mut self, position: u64) -> Option<()> {
        if position > self.format.length {
            return None;
        }
        self.position = position;
        if position == self.format.length {
            return Some(());
        }
        let target = position + self.priming;
        // Reconstruct overlap and filter history from an earlier independent frame. Some MP4s
        // omit stss, so a sample listed as sync can actually be dependent. Retry from the start.
        let first = preroll_start(&self.units, self.format, self.estimate_ims, target);
        if self.preroll(first, target).is_some() {
            return Some(());
        }
        if first == 0 {
            return None;
        }
        self.preroll(0, target)
    }

    fn preroll(&mut self, first: usize, target: u64) -> Option<()> {
        self.session = session();
        self.renderer = Default::default();
        self.spatial = None;
        self.next = first;
        let mut skip = target.checked_sub(self.units.get(first)?.start)?;
        loop {
            self.decode()?;
            let channels = self.format.channels();
            let count = (self.pcm.len() / channels) as u64;
            if skip < count {
                self.cursor = skip as usize * channels;
                return Some(());
            }
            skip -= count;
        }
    }

    fn read(&mut self, out: &mut [f32]) -> Option<i32> {
        let ch = self.format.channels();
        let want = (out.len() / ch).min((self.format.length - self.position) as usize);
        let mut done = 0;
        while done < want {
            if self.cursor == self.pcm.len() {
                self.decode()?
            }
            let n = (want - done).min((self.pcm.len() - self.cursor) / ch);
            out[done * ch..(done + n) * ch]
                .copy_from_slice(&self.pcm[self.cursor..self.cursor + n * ch]);
            self.cursor += n * ch;
            done += n;
        }
        self.position += done as u64;
        Some(done as i32)
    }
}

// The scene engine needs more stack than a macOS dispatch worker provides. Keep the
// decoder on one explicitly sized thread. The reader is exclusively owned there;
// all control and PCM requests are synchronous and run off the render thread.
use std::sync::mpsc::{Receiver, SyncSender, sync_channel};
use std::thread::{Builder, JoinHandle};

// SAFETY: Swift retains PlaybackFile until close joins the worker. File access
// happens only on that worker, including the initial probe.
unsafe impl Send for Source {}
enum Command {
    Read(Vec<f32>),
    Seek(u64),
}
pub struct Worker {
    commands: SyncSender<Command>,
    results: Receiver<(i32, Vec<f32>)>,
    thread: JoinHandle<()>,
    buffer: Vec<f32>,
    channels: usize,
}
impl Worker {
    fn start(source: Source, raw: bool, estimate_ims: bool, wide: bool) -> Option<(Self, Format)> {
        let (ready, opened) = sync_channel(0);
        let (commands, requests) = sync_channel(0);
        let (reply, results) = sync_channel(0);
        let thread = Builder::new()
            .name("Vespertine AC-4".into())
            .stack_size(8 << 20)
            .spawn(move || {
                let Some(mut decoder) = Decoder::open(source, raw, estimate_ims, wide) else {
                    return;
                };
                if ready.send(decoder.format).is_err() {
                    return;
                }
                while let Ok(command) = requests.recv() {
                    let answer = match command {
                        Command::Read(mut pcm) => (decoder.read(&mut pcm).unwrap_or(-1), pcm),
                        Command::Seek(frame) => (
                            if decoder.seek(frame).is_some() { 0 } else { -1 },
                            Vec::new(),
                        ),
                    };
                    if reply.send(answer).is_err() {
                        break;
                    }
                }
            })
            .ok()?;
        let Ok(format) = opened.recv() else {
            let _ = thread.join();
            return None;
        };
        Some((
            Self {
                commands,
                results,
                thread,
                buffer: Vec::new(),
                channels: format.channels(),
            },
            format,
        ))
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vac4_open_scene(
    context: *mut c_void,
    read_at: ReadAt,
    len: u64,
    raw: bool,
    estimate_ims: bool,
    wide: bool,
    format: *mut Format,
) -> *mut Worker {
    catch_unwind(|| {
        if len > i64::MAX as u64 {
            return ptr::null_mut();
        }
        let Some((worker, info)) = Worker::start(
            Source {
                context,
                read_at,
                len,
                pos: 0,
            },
            raw,
            estimate_ims,
            wide,
        ) else {
            return ptr::null_mut();
        };
        unsafe { *format = info }
        Box::into_raw(Box::new(worker))
    })
    .unwrap_or(ptr::null_mut())
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vac4_read(handle: *mut Worker, out: *mut f32, frames: i32) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        let w = unsafe { &mut *handle };
        if !(0..=32768).contains(&frames) {
            return None;
        }
        w.buffer.resize(frames as usize * w.channels, 0.0);
        w.commands
            .send(Command::Read(std::mem::take(&mut w.buffer)))
            .ok()?;
        let (count, pcm) = w.results.recv().ok()?;
        if count > 0 && count <= frames {
            unsafe { ptr::copy_nonoverlapping(pcm.as_ptr(), out, count as usize * w.channels) }
        }
        w.buffer = pcm;
        Some(count)
    }))
    .ok()
    .flatten()
    .unwrap_or(-1)
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vac4_seek(handle: *mut Worker, frame: u64) -> bool {
    catch_unwind(AssertUnwindSafe(|| {
        let w = unsafe { &mut *handle };
        w.commands.send(Command::Seek(frame)).is_ok() && matches!(w.results.recv(), Ok((0, _)))
    }))
    .unwrap_or(false)
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vac4_close(handle: *mut Worker) {
    let worker = unsafe { Box::from_raw(handle) };
    drop(worker.commands);
    let _ = worker.thread.join();
}
