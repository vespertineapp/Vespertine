// SPDX-License-Identifier: GPL-3.0-or-later
//! Inspect presentation 0 and optionally pass the intact, timed IMS stream
//! to a local renderer. No PCM-to-spatial inference and no network access.
use macindecode_ac4_mp4::reader::*;
use macindecode_ac4_scene::*;
use std::{
    error::Error,
    fs::{File, OpenOptions},
    io::{BufReader, BufWriter, Read, Seek, SeekFrom, Write},
    path::Path,
};

fn inspect(path: &Path, mut raw: impl Write, mut events: impl Write) -> Result<(), Box<dyn Error>> {
    let mut file = BufReader::new(File::open(path)?);
    let header = read_mp4_metadata(&mut file, MAX_METADATA_BYTES)?;
    let media = header.metadata()?;
    let timeline = media.presentation_timeline::<16>()?;
    let rate = media.dsi().base_sampling_frequency.hz();
    let span = timeline
        .media_span_samples(rate)?
        .ok_or("no presentation")?;
    let length = timeline.presentation_duration_samples(rate)?;
    if rate != 48000
        || span.start_sample != 0
        || timeline.media_edit_count() > 1
        || timeline.priming_samples(rate)? != 0
        || media.sample_count() > 1_000_000
        || length == 0
    {
        return Err("expected one untrimmed 48 kHz IMS presentation".into());
    }
    let mut decoder =
        Ac4DecoderSession::new(Ac4DecoderConfig::new(PresentationSelection::Index(0)));
    let mut data = Vec::new();
    let mut sample = 0i64;
    let mut packets = 0;
    let mut known = 0;
    let mut extra = 0;
    writeln!(
        events,
        "access_unit,start_sample,control_sample,bytes,additional_parameters"
    )?;
    for (i, info) in media.sample_infos().enumerate() {
        let unit = info?;
        validate_sample_range(unit, header.file_len)?;
        if !(1..65535).contains(&unit.size)
            || timeline.media_time_samples(unit.composition_time, rate)? != sample
        {
            return Err("bad access unit or discontinuous clock".into());
        }
        file.seek(SeekFrom::Start(unit.offset))?;
        data.resize(unit.size as usize, 0);
        file.read_exact(&mut data)?;
        let context = AccessUnitContext::new(i as u64)
            .with_source_sample_start(sample)
            .with_presentation_sample_start(sample);
        let result = decoder.decode_access_unit(AccessUnit::new(&data, context))?;
        let mut frames = result.frames();
        let frame = frames.next().ok_or("missing scene")?;
        if frames.next().is_some() || frame.timeline().sample_rate() != rate {
            return Err("unexpected scene clock".into());
        }
        let ims = frame.ims_metadata().ok_or("presentation 0 is not IMS")?;
        for p in ims.payloads().filter(|p| p.id() == 18) {
            packets += 1;
            let params = match p.spatial_control_header() {
                Some(h) => {
                    known += 1;
                    if h.additional_parameters_present {
                        extra += 1;
                        "yes"
                    } else {
                        "no"
                    }
                }
                None => "unknown",
            };
            let t = p.presentation_sample_start().ok_or("missing timestamp")?;
            writeln!(events, "{i},{sample},{t},{},{params}", p.bytes().len())?;
        }
        sample += i64::from(frame.timeline().duration_samples());
        raw.write_all(&[0xac, 0x40])?;
        raw.write_all(&(unit.size as u16).to_be_bytes())?;
        raw.write_all(&data)?;
    }
    if packets == 0 || (sample as u64).abs_diff(length) > 48 {
        return Err("no IMS controls or unsupported edit".into());
    }
    raw.flush()?;
    events.flush()?;
    println!(
        "frames={sample} presentation={length} packets={packets} recognized={known} extended={extra}"
    );
    Ok(())
}

fn main() -> Result<(), Box<dyn Error>> {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let new = |p| {
        OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(p)
            .map(BufWriter::new)
    };
    match args.as_slice() {
        [source] => inspect(Path::new(source), std::io::sink(), std::io::sink()),
        [source, raw, events] => inspect(Path::new(source), new(raw)?, new(events)?),
        _ => Err("usage: vespertine-ims input.m4a [temporary.ac4 events.csv]".into()),
    }
}
