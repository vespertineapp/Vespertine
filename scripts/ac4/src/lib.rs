// Vespertine: bounded, seekable AC-4 channel and object playback.
// SPDX-License-Identifier: GPL-3.0-or-later
mod carrier;
mod fragments;
mod ims;
mod joc;
mod presentations;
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
    /// The presentation playing (zero-based, in TOC order).
    presentation: u32,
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

/// Skips an ID3v2 tag at the current position (ID3v2.4 section 3.1). Leaves the position
/// unchanged when there is none.
fn skip_id3(input: &mut Input) -> Option<()> {
    let mut header = [0u8; 10];
    let mut got = 0;
    while got < header.len() {
        match input.read(&mut header[got..]).ok()? {
            0 => break,
            n => got += n,
        }
    }
    let size = &header[6..];
    if got < 10 || &header[..3] != b"ID3" || size.iter().any(|&b| b >= 0x80) {
        return input.seek_relative(-(got as i64)).ok();
    }
    let size = size.iter().fold(0i64, |n, &b| n << 7 | i64::from(b));
    let footer = if header[5] & 0x10 != 0 { 10 } else { 0 };
    input.seek_relative(size + footer).ok()
}

fn index(input: &mut Input, raw: bool, carrier: bool) -> Option<(Vec<Unit>, Format, u64)> {
    let mut units = Vec::new();
    let mut format = Format::default();
    if raw {
        let mut bytes = Vec::new();
        loop {
            // HLS packed audio puts an ID3 tag (the segment's timestamp) before each segment.
            skip_id3(input)?;
            let offset = input.stream_position().ok()?;
            match read_sync_frame(input, &mut bytes) {
                Ok(true) => {}
                Ok(false) => break,
                // A stream cut off inside its last frame, as a capture or a partial copy can be:
                // play the whole frames before it.
                Err(MediaReadError::Io(e))
                    if e.kind() == io::ErrorKind::UnexpectedEof && !units.is_empty() =>
                {
                    break;
                }
                Err(_) => return None,
            }
            if units.len() >= MAX_UNITS {
                return None;
            }
            let toc = Ac4Toc::parse(raw_payload(&bytes)?).ok()?;
            // A capture can start inside a group of frames: play from its first I-frame.
            if units.is_empty() && !toc.iframe_global {
                continue;
            }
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
        }
        return (!units.is_empty()).then_some((units, format, 0));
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
    // HLS and DASH segments keep their samples in movie fragments: the init segment's tables are
    // empty.
    let fragments = if media.sample_count() == 0 {
        let header = if bytes.bytes.get(..4)? == [0, 0, 0, 1] { 16 } else { 8 };
        let moov = bytes.bytes.get(header..)?;
        let trak = media.track().trak.payload;
        fragments::samples(input, bytes.file_len, moov, trak, MAX_UNITS)?
    } else {
        Vec::new()
    };
    let samples = media
        .sample_infos()
        .map(|info| {
            let s = info.ok()?;
            Some(fragments::Sample {
                offset: s.offset,
                size: s.size,
                time: s.composition_time,
                duration: s.duration,
                sync: s.is_sync,
            })
        })
        .chain(fragments.into_iter().map(Some));
    let mut end = 0;
    for s in samples {
        let s = s?;
        s.offset.checked_add(u64::from(s.size)).filter(|&e| e <= bytes.file_len)?;
        if s.size == 0 || s.size as usize > MAX_ACCESS_UNIT_BYTES {
            return None;
        }
        let start = u64::try_from(timeline.media_time_samples(s.time, rate).ok()?).ok()?;
        if start != end {
            return None;
        }
        let next = s.time.checked_add(i64::from(s.duration))?;
        end = u64::try_from(timeline.media_time_samples(next, rate).ok()?).ok()?;
        if end <= start {
            return None;
        }
        units.push(Unit {
            offset: s.offset,
            size: s.size,
            start,
            sync: s.sync,
        });
    }
    if units.is_empty() {
        return None;
    }
    // Movie timescale rounding can put the edit a fraction of a millisecond beyond the last sample.
    // A fragmented movie may declare no duration at all.
    let declared = timeline.presentation_duration_samples(rate).ok()?;
    let available = end.checked_sub(priming)?;
    format.length = if declared == 0 { available } else { declared.min(available) };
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

fn session(presentation: u32) -> Ac4DecoderSession {
    Ac4DecoderSession::new(
        Ac4DecoderConfig::new(PresentationSelection::Index(presentation))
            .with_decode_mode(DecodeMode::Full),
    )
}

/// More presentations than any stream seen declares (SkipArmstrong has six); a damaged TOC can claim many.
const MAX_PRESENTATIONS: u32 = 32;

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
    presentation: u32,
}

// An audio sync does not imply an independent IMS control. Until the first
// presentation has been identified, keep the priming history as well.
// A container can list every sample as sync (no stss, or the trex defaults of many fragmented
// MP4s): `independent` checks the frame's own TOC before a restart is chosen.
fn preroll_start(
    units: &[Unit],
    format: Format,
    estimate_ims: bool,
    target: u64,
    mut independent: impl FnMut(usize) -> Option<bool>,
) -> Option<usize> {
    if format.ims == 3 || (estimate_ims && format.channels() == 0) {
        return Some(0);
    }
    let before = target.saturating_sub(u64::from(format.rate));
    let mut end = units.partition_point(|u| u.start <= before);
    while let Some(i) = units[..end].iter().rposition(|u| u.sync) {
        if i == 0 || independent(i)? {
            return Some(i);
        }
        end = i;
    }
    Some(0)
}

fn independent(input: &mut Input, packet: &mut Vec<u8>, raw: bool, unit: Unit) -> Option<bool> {
    input.seek(SeekFrom::Start(unit.offset)).ok()?;
    packet.resize(unit.size as usize, 0);
    input.read_exact(packet).ok()?;
    let data = if raw { raw_payload(packet)? } else { &packet[..] };
    Some(Ac4Toc::parse(data).ok()?.iframe_global)
}

impl Decoder {
    /// `presentation`: the one to play, or a negative number for the first one that decodes.
    fn open(
        source: Source,
        raw: bool,
        estimate_ims: bool,
        wide: bool,
        presentation: i32,
    ) -> Option<Box<Self>> {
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
            session: session(0),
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
            presentation: 0,
        });
        let candidates = match u32::try_from(presentation) {
            Ok(p) => p..p.checked_add(1)?,
            Err(_) => 0..d.presentations()?.min(MAX_PRESENTATIONS),
        };
        let indexed = d.format;
        for p in candidates {
            d.presentation = p;
            d.format = indexed;
            d.format.presentation = p;
            if d.seek(0).is_some() {
                return Some(d);
            }
        }
        None
    }

    /// How many presentations the first frame's TOC declares.
    fn presentations(&mut self) -> Option<u32> {
        let unit = *self.units.first()?;
        self.input.seek(SeekFrom::Start(unit.offset)).ok()?;
        self.packet.resize(unit.size as usize, 0);
        self.input.read_exact(&mut self.packet).ok()?;
        let data = if self.raw { raw_payload(&self.packet)? } else { &self.packet[..] };
        Some(Ac4Toc::parse(data).ok()?.n_presentations)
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
        // Reconstruct overlap and filter history from an earlier independent frame. If that
        // still fails, retry from the start.
        let (units, raw) = (&self.units, self.raw);
        let (input, packet) = (&mut self.input, &mut self.packet);
        let first = preroll_start(units, self.format, self.estimate_ims, target, |i| {
            independent(input, packet, raw, units[i])
        })?;
        if self.preroll(first, target).is_some() {
            return Some(());
        }
        if first == 0 {
            return None;
        }
        self.preroll(0, target)
    }

    fn preroll(&mut self, first: usize, target: u64) -> Option<()> {
        self.session = session(self.presentation);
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
    fn start(
        source: Source,
        raw: bool,
        estimate_ims: bool,
        wide: bool,
        presentation: i32,
    ) -> Option<(Self, Format)> {
        let (ready, opened) = sync_channel(0);
        let (commands, requests) = sync_channel(0);
        let (reply, results) = sync_channel(0);
        let thread = Builder::new()
            .name("Vespertine AC-4".into())
            .stack_size(8 << 20)
            .spawn(move || {
                let Some(mut decoder) = Decoder::open(source, raw, estimate_ims, wide, presentation)
                else {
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
    presentation: i32,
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
            presentation,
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

#[cfg(test)]
mod tests {
    use super::*;

    fn mp4_box(kind: &[u8; 4], parts: &[&[u8]]) -> Vec<u8> {
        let len: usize = parts.iter().map(|p| p.len()).sum();
        let mut out = ((len + 8) as u32).to_be_bytes().to_vec();
        out.extend_from_slice(kind);
        parts.iter().for_each(|p| out.extend_from_slice(p));
        out
    }

    fn words(values: &[u32]) -> Vec<u8> {
        values.iter().flat_map(|v| v.to_be_bytes()).collect()
    }

    // The init segment of an HLS or DASH stream: empty sample tables, defaults in mvex/trex.
    // DSI from scripts/make-ac4-fixture.py: version 1, one stereo presentation, 48 kHz.
    fn init(timescale: u32) -> Vec<u8> {
        let dac4 = [
            0x20, 0xba, 0x02, 0x40, 0x00, 0x00, 0x00, 0x1f, 0xff, 0xff, 0xff, 0xe0, 0x02, 0x0f,
            0xf8, 0x80, 0x00, 0x00, 0x42, 0x00, 0x00, 0x02, 0x50, 0x10, 0x00, 0x00, 0x03, 0x08,
            0xc0, 0x01, 0x0f, 0xf8, 0x80, 0x00, 0x00, 0x42, 0x00, 0x00, 0x02, 0x50, 0x10, 0x00,
            0x00, 0x03, 0x00, 0x80,
        ];
        // Audio sample entry: reserved, data reference 1, reserved, 2 channels, 16 bits, rate.
        let mut entry = vec![0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0];
        entry.extend([0, 2, 0, 16, 0, 0, 0, 0]);
        entry.extend(words(&[48_000 << 16]));
        let entry = mp4_box(b"ac-4", &[&entry, &mp4_box(b"dac4", &[&dac4])]);
        let empty = words(&[0, 0]);
        let stbl = mp4_box(
            b"stbl",
            &[
                &mp4_box(b"stsd", &[&words(&[0, 1]), &entry]),
                &mp4_box(b"stts", &[&empty]),
                &mp4_box(b"stsc", &[&empty]),
                &mp4_box(b"stsz", &[&words(&[0, 0, 0])]),
                &mp4_box(b"stco", &[&empty]),
            ],
        );
        let mdhd = mp4_box(b"mdhd", &[&words(&[0, 0, 0, timescale, 0, 0x55c4_0000])]);
        let hdlr = mp4_box(b"hdlr", &[&words(&[0, 0]), b"soun", &[0; 13]]);
        let mdia = mp4_box(b"mdia", &[&mdhd, &hdlr, &mp4_box(b"minf", &[&stbl])]);
        let tkhd = mp4_box(b"tkhd", &[&words(&[7, 0, 0, 7, 0, 0]), &[0; 60]]);
        let mut mvhd = words(&[0, 0, 0, 1000, 0, 0x10000, 0x100 << 16]);
        mvhd.extend([0; 76]);
        let trex = mp4_box(b"trex", &[&words(&[0, 7, 1, 2048, 0, 0x0101_0000])]);
        let mvhd = mp4_box(b"mvhd", &[&mvhd]);
        let trak = mp4_box(b"trak", &[&tkhd, &mdia]);
        let moov = mp4_box(b"moov", &[&mvhd, &trak, &mp4_box(b"mvex", &[&trex])]);
        [mp4_box(b"ftyp", &[b"iso6", &[0; 4], b"iso6"]), moov].concat()
    }

    // One moof + mdat: durations and sizes per sample. The first sample is flagged sync, the
    // others take the trex default (not sync).
    fn fragment(start: u64, durations: &[u32], sizes: &[u32], fill: u8) -> Vec<u8> {
        let mut trun = words(&[0x0305, durations.len() as u32, 0, 0x0200_0000]);
        for (d, s) in durations.iter().zip(sizes) {
            trun.extend(words(&[*d, *s]));
        }
        let tfdt = [words(&[1 << 24]), start.to_be_bytes().to_vec()].concat();
        let moof = |trun: &[u8]| {
            let tfhd = mp4_box(b"tfhd", &[&words(&[0x02_0000, 7])]);
            let tfdt = mp4_box(b"tfdt", &[&tfdt]);
            let traf = mp4_box(b"traf", &[&tfhd, &tfdt, &mp4_box(b"trun", &[trun])]);
            mp4_box(b"moof", &[&mp4_box(b"mfhd", &[&words(&[0, 1])]), &traf])
        };
        // The data offset counts from the moof (default-base-is-moof) to just past the mdat header.
        let length = moof(&trun).len();
        trun[8..12].copy_from_slice(&((length + 8) as u32).to_be_bytes());
        let moof = moof(&trun);
        let total: u32 = sizes.iter().sum();
        let data = vec![fill; total as usize];
        [moof, mp4_box(b"mdat", &[&data])].concat()
    }

    extern "C" fn read_vec(context: *mut c_void, offset: u64, out: *mut u8, count: i32) -> i32 {
        let data = unsafe { &*(context as *const Vec<u8>) };
        let start = (offset as usize).min(data.len());
        let n = (count as usize).min(data.len() - start);
        unsafe { ptr::copy_nonoverlapping(data[start..].as_ptr(), out, n) };
        n as i32
    }

    fn index_of(file: &Vec<u8>) -> Option<(Vec<Unit>, Format, u64)> {
        let source = Source {
            context: file as *const _ as *mut c_void,
            read_at: read_vec,
            len: file.len() as u64,
            pos: 0,
        };
        index(&mut BufReader::new(source), false, false)
    }

    #[test]
    fn fragmented_mp4_lists_every_access_unit() {
        let init = init(48_000);
        let first = fragment(0, &[2048; 3], &[100, 90, 80], 1);
        let second = fragment(3 * 2048, &[2048; 2], &[70, 60], 2);
        let file = [init.clone(), first.clone(), second.clone()].concat();
        let (units, format, priming) = index_of(&file).expect("fragmented MP4 is indexed");
        assert_eq!(priming, 0);
        assert_eq!(format.rate, 48_000);
        assert_eq!(format.length, 5 * 2048);
        let starts: Vec<u64> = units.iter().map(|u| u.start).collect();
        assert_eq!(starts, [0, 2048, 4096, 6144, 8192]);
        let sizes: Vec<u32> = units.iter().map(|u| u.size).collect();
        assert_eq!(sizes, [100, 90, 80, 70, 60]);
        let sync: Vec<bool> = units.iter().map(|u| u.sync).collect();
        assert_eq!(sync, [true, false, false, true, false]);
        // Each unit points at its own bytes in its own mdat.
        for (u, fill) in units.iter().zip([1, 1, 1, 2, 2]) {
            let bytes = &file[u.offset as usize..(u.offset + u64::from(u.size)) as usize];
            assert!(bytes.iter().all(|&b| b == fill));
        }
        assert_eq!(units[3].offset as usize, init.len() + first.len() + second.len() - 130);
    }

    #[test]
    fn a_segment_cut_from_a_longer_programme_starts_at_its_first_fragment() {
        // HLS segments keep the programme clock: here the first fragment is at 10 s.
        let first = fragment(480_000, &[1920; 2], &[10, 10], 1);
        let file = [init(48_000), first, fragment(483_840, &[1920], &[10], 1)].concat();
        let (units, format, _) = index_of(&file).expect("indexed from its first fragment");
        let starts: Vec<u64> = units.iter().map(|u| u.start).collect();
        assert_eq!(starts, [0, 1920, 3840]);
        assert_eq!(format.length, 3 * 1920);
    }

    #[test]
    fn a_seek_restarts_at_a_real_i_frame_when_every_sample_is_listed_as_sync() {
        let units: Vec<Unit> = (0..100)
            .map(|i| Unit { offset: 0, size: 1, start: i * 1920, sync: true })
            .collect();
        let format = Format { rate: 48_000, mask: 3, ..Default::default() };
        let mut checked = vec![];
        // I-frames every 25 units. A second before frame 60 is in unit 35: back to unit 25.
        let first = preroll_start(&units, format, false, 60 * 1920, |i| {
            checked.push(i);
            Some(i % 25 == 0)
        });
        assert_eq!(first, Some(25));
        assert_eq!(checked, (25..=35).rev().collect::<Vec<_>>());
        // Sync flags that are right cost one check.
        let marked: Vec<Unit> = units
            .iter()
            .map(|&u| Unit { sync: u.start % (25 * 1920) == 0, ..u })
            .collect();
        let mut count = 0;
        let first = preroll_start(&marked, format, false, 60 * 1920, |i| {
            count += 1;
            Some(i % 25 == 0)
        });
        assert_eq!((first, count), (Some(25), 1));
    }

    // A raw frame: sync word, size, a TOC for 2048 samples at 48 kHz, filler.
    fn raw_frame(fill: u8) -> Vec<u8> {
        vec![0xac, 0x40, 0, 5, 0x80, 0x07, 0x70, fill, fill]
    }

    fn id3(body: usize) -> Vec<u8> {
        let mut tag = b"ID3\x04\x00\x00".to_vec();
        tag.extend([0, 0, (body >> 7) as u8 & 0x7f, body as u8 & 0x7f]);
        tag.extend(vec![0x50; body]);
        tag
    }

    fn raw_index(file: &Vec<u8>) -> Option<(Vec<Unit>, Format, u64)> {
        let source = Source {
            context: file as *const _ as *mut c_void,
            read_at: read_vec,
            len: file.len() as u64,
            pos: 0,
        };
        index(&mut BufReader::new(source), true, false)
    }

    #[test]
    fn hls_packed_audio_skips_its_id3_tags() {
        let (a, b, c) = (raw_frame(1), raw_frame(2), raw_frame(3));
        let file = [id3(63), a.clone(), b.clone(), id3(200), c.clone()].concat();
        let (units, format, _) = raw_index(&file).expect("ID3 tags are skipped");
        let offsets: Vec<u64> = units.iter().map(|u| u.offset).collect();
        assert_eq!(offsets, [73, 82, 301]);
        assert_eq!(format.length, 3 * 2048);
        for (u, frame) in units.iter().zip([a, b, c]) {
            assert_eq!(&file[u.offset as usize..][..u.size as usize], &frame[..]);
        }
    }

    #[test]
    fn a_raw_stream_cut_inside_its_last_frame_plays_the_whole_frames() {
        let mut file = [raw_frame(1), raw_frame(2), raw_frame(3)].concat();
        file.truncate(file.len() - 2);
        let (units, format, _) = raw_index(&file).expect("the whole frames play");
        assert_eq!(units.len(), 2);
        assert_eq!(format.length, 2 * 2048);
        // Not a frame at all, or nothing whole: refused.
        assert!(raw_index(&raw_frame(1)[..7].to_vec()).is_none());
        assert!(raw_index(&[raw_frame(1), vec![0x12, 0x34, 0, 0]].concat()).is_none());
    }

    #[test]
    fn a_capture_starting_between_i_frames_plays_from_the_first_one() {
        let mut dependent = raw_frame(1);
        dependent[6] = 0x50;
        let file = [dependent.clone(), dependent.clone(), raw_frame(2), dependent].concat();
        let (units, format, _) = raw_index(&file).expect("played from the I-frame");
        let offsets: Vec<u64> = units.iter().map(|u| u.offset).collect();
        assert_eq!(offsets, [18, 27]);
        assert_eq!(format.length, 2 * 2048);
    }

    #[test]
    fn fragments_with_gaps_or_bad_ranges_are_refused() {
        let init = init(48_000);
        // A gap between fragments: the second starts one unit late.
        let first = fragment(0, &[2048], &[10], 1);
        let gap = [init.clone(), first, fragment(4096, &[2048], &[10], 1)].concat();
        assert!(index_of(&gap).is_none());
        // A sample running past the end of the file.
        let mut cut = [init.clone(), fragment(0, &[2048; 2], &[10, 10], 1)].concat();
        cut.truncate(cut.len() - 1);
        assert!(index_of(&cut).is_none());
        // An init segment alone has nothing to play.
        assert!(index_of(&init).is_none());
    }
}
