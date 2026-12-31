// Vespertine: the presentations of an AC-4 stream (languages, commentary, layouts), as the core's own inspector reports them
// from the stream's first frames, for a player that lets the listener choose one; and why a stream doesn't decode.
// SPDX-License-Identifier: GPL-3.0-or-later
use super::*;
use macindecode_ac4_inspect::{
    FieldStatus, InspectInputFormat, InspectSourceHint, ReportedField, inspect_bytes,
};

/// One presentation. Text fields are NUL-terminated UTF-8, empty when the stream doesn't say.
#[repr(C)]
pub struct PresentationInfo {
    pub index: u32,
    /// ISO 639 language code.
    pub language: [u8; 16],
    /// The inspector's one-line summary: layout and role ("5.1", "Main + Associated" …).
    pub summary: [u8; 96],
    /// The presentation type ("Channel-Based", "Object-Based", "IMS" …).
    pub kind: [u8; 32],
}

/// Frames looked at: enough to cover a TOC that changes in the first seconds, few enough to stay quick.
const FRAMES: usize = 50;

fn copy(field: &ReportedField, out: &mut [u8]) {
    out.fill(0);
    if field.status != FieldStatus::Present {
        return;
    }
    let text = match field.value.as_ref() {
        Some(value) => value.as_str().map(str::to_owned).unwrap_or_else(|| value.to_string()),
        None => return,
    };
    put(&text, out);
}

fn put(text: &str, out: &mut [u8]) {
    out.fill(0);
    // Whole UTF-8 characters only, leaving room for the terminator.
    let mut end = text.len().min(out.len().saturating_sub(1));
    while end > 0 && !text.is_char_boundary(end) {
        end -= 1;
    }
    out[..end].copy_from_slice(&text.as_bytes()[..end]);
}

/// The first frames as an Annex G stream: raw input as it is, MP4 samples behind a sync word and size.
fn annex_g(input: &mut Input, raw: bool) -> Option<Vec<u8>> {
    // A carrier index: no output clock is needed to list what the stream holds (29.97 fps has none here).
    let (units, _, _) = index(input, raw, true)?;
    let mut bytes = Vec::new();
    let mut packet = Vec::new();
    for unit in units.iter().take(FRAMES) {
        input.seek(SeekFrom::Start(unit.offset)).ok()?;
        packet.resize(unit.size as usize, 0);
        input.read_exact(&mut packet).ok()?;
        if !raw {
            let size = packet.len();
            bytes.extend_from_slice(&[0xAC, 0x40]);
            if size < 0xFFFF {
                bytes.extend_from_slice(&(size as u16).to_be_bytes());
            } else {
                bytes.extend_from_slice(&[0xFF, 0xFF]);
                bytes.extend_from_slice(&u32::try_from(size).ok()?.to_be_bytes()[1..]);
            }
        }
        bytes.extend_from_slice(&packet);
    }
    Some(bytes)
}

/// Languages from an MP4's `dac4`, one per presentation in the DSI's order: frames often leave them out. The first language
/// tag of each presentation's substream groups.
fn dsi_languages(input: &mut Input) -> Option<Vec<Option<String>>> {
    input.seek(SeekFrom::Start(0)).ok()?;
    let bytes = read_mp4_metadata(input, MAX_METADATA_BYTES).ok()?;
    let media = bytes.metadata().ok()?;
    let dsi = media.dsi().v1().ok()??;
    let mut out = Vec::new();
    for presentation in dsi.presentations().take(MAX_PRESENTATIONS as usize) {
        let mut language = None;
        if let Some(presentation) = presentation.ok()?.v1().ok()? {
            for group in presentation.substream_groups() {
                let tag = group.ok()?.content_type.and_then(|content| content.language_tag);
                if let (None, Some(tag)) = (&language, tag) {
                    language = String::from_utf8(tag.iter().collect()).ok();
                }
            }
        }
        out.push(language);
    }
    Some(out)
}

pub(crate) fn list(source: Source, raw: bool) -> Option<Vec<PresentationInfo>> {
    let mut input = BufReader::with_capacity(65536, source);
    let languages = if raw { None } else { dsi_languages(&mut input) };
    let bytes = annex_g(&mut input, raw)?;
    let report = inspect_bytes(&bytes, InspectSourceHint::new(None, InspectInputFormat::AnnexG)).ok()?;
    Some(
        report
            .presentations
            .iter()
            .map(|p| {
                let mut info = PresentationInfo {
                    index: u32::try_from(p.index).unwrap_or(u32::MAX),
                    language: [0; 16],
                    summary: [0; 96],
                    kind: [0; 32],
                };
                copy(&p.language, &mut info.language);
                // The DSI's order isn't bound to the TOC's: use it only when both list the same number.
                if info.language[0] == 0
                    && let Some(languages) = languages.as_ref().filter(|l| l.len() == report.presentations.len())
                    && let Some(Some(language)) = languages.get(p.index)
                {
                    put(language, &mut info.language);
                }
                copy(&p.summary, &mut info.summary);
                copy(&p.presentation_type, &mut info.kind);
                info
            })
            .collect(),
    )
}

/// Writes up to `max` presentations to `out` and returns how many the stream has, or -1 when it can't be read.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vac4_presentations(
    context: *mut c_void,
    read_at: ReadAt,
    len: u64,
    raw: bool,
    out: *mut PresentationInfo,
    max: i32,
) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        if len > i64::MAX as u64 || max < 0 || (max > 0 && out.is_null()) {
            return None;
        }
        let source = Source { context, read_at, len, pos: 0 };
        // The parser shares the decoder's appetite for stack: run it on a thread sized like the decoder's.
        let list = std::thread::Builder::new()
            .stack_size(8 << 20)
            .spawn(move || list(source, raw))
            .ok()?
            .join()
            .ok()??;
        let count = i32::try_from(list.len()).ok()?;
        for (i, info) in list.into_iter().take(max as usize).enumerate() {
            unsafe { out.add(i).write(info) }
        }
        Some(count)
    }))
    .ok()
    .flatten()
    .unwrap_or(-1)
}

/// Why presentation 0 of a stream doesn't decode, from the first frames, as a code: 1 an unsupported speaker layout,
/// 2 more substreams than the core takes, 3 multiple, HSF or alternative substreams, 4 an object assignment of the bed;
/// 0 when it decodes or the reason is another one (the frame rate has its own check).
fn refusal(source: Source, raw: bool) -> Option<i32> {
    let mut input = BufReader::with_capacity(65536, source);
    // A carrier index: it lists frames at any frame rate.
    let (units, _, _) = index(&mut input, raw, true)?;
    let mut decoder = session(0);
    let mut packet = Vec::new();
    for (i, unit) in units.iter().take(FRAMES).enumerate() {
        input.seek(SeekFrom::Start(unit.offset)).ok()?;
        packet.resize(unit.size as usize, 0);
        input.read_exact(&mut packet).ok()?;
        let data = if raw { raw_payload(&packet)? } else { &packet[..] };
        if let Err(e) = decoder.decode_access_unit(AccessUnit::new(data, AccessUnitContext::new(i as u64))) {
            return Some(reason(&format!("{e:?}")));
        }
    }
    Some(0)
}

/// The core's error, as its debug text names it (the kinds are nested enums of the core's own).
fn reason(error: &str) -> i32 {
    if error.contains("\"native speaker layout\"") {
        1
    } else if error.contains("TopologyCapacityExceeded") {
        2
    } else if error.contains("alternative substreams") {
        3
    } else if error.contains("FullbandObjectAssignment") {
        4
    } else {
        0
    }
}

/// Returns `refusal`'s code, or -1 when the stream can't be read.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vac4_refusal(context: *mut c_void, read_at: ReadAt, len: u64, raw: bool) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        if len > i64::MAX as u64 {
            return None;
        }
        let source = Source { context, read_at, len, pos: 0 };
        std::thread::Builder::new()
            .stack_size(8 << 20)
            .spawn(move || refusal(source, raw))
            .ok()?
            .join()
            .ok()?
    }))
    .ok()
    .flatten()
    .unwrap_or(-1)
}

#[cfg(test)]
mod tests {
    use super::*;

    extern "C" fn read_vec(context: *mut c_void, offset: u64, out: *mut u8, count: i32) -> i32 {
        let data = unsafe { &*(context as *const Vec<u8>) };
        let start = (offset as usize).min(data.len());
        let n = (count.max(0) as usize).min(data.len() - start);
        unsafe { ptr::copy_nonoverlapping(data.as_ptr().add(start), out, n) };
        n as i32
    }

    #[test]
    fn text_is_cut_at_whole_characters() {
        let mut out = [0xFFu8; 6];
        put("ééééé", &mut out);
        assert_eq!(&out, b"\xC3\xA9\xC3\xA9\0\0");
        put("eng", &mut out);
        assert_eq!(&out, b"eng\0\0\0");
    }

    #[test]
    fn reasons_from_the_cores_errors() {
        // As the core reports them for real streams (speaker layout, ten LF substreams, alternative substreams, a
        // nine-signal bed object assignment, then 29.97 fps, which has its own check).
        for (text, code) in [
            ("DecodeError { kind: Unsupported(NativeChannelTool(\"native speaker layout\")) }", 1),
            ("DecodeError { kind: Unsupported(TopologyCapacityExceeded { what: LfSubstreams, declared: 10, limit: 8 }) }", 2),
            ("DecodeError { kind: Unsupported(NativeChannelTool(\"multiple, HSF or alternative substreams\")) }", 3),
            ("DecodeError { kind: Unsupported(FullbandObjectAssignment { bed_signals: 9, isf_signals: 0 }) }", 4),
            ("DecodeError { kind: Unsupported(NativeChannelTool(\"native output sample-rate conversion\")) }", 0),
        ] {
            assert_eq!(reason(text), code, "{text}");
        }
    }

    #[test]
    fn bad_arguments_and_garbage_are_refused() {
        let mut garbage: Vec<u8> = (0..20_000u32).map(|i| (i.wrapping_mul(2_654_435_761) >> 13) as u8).collect();
        garbage[..2].copy_from_slice(&[0xAC, 0x40]);
        let context = &mut garbage as *mut Vec<u8> as *mut c_void;
        let len = garbage.len() as u64;
        unsafe {
            assert_eq!(vac4_presentations(context, read_vec, len, true, ptr::null_mut(), 4), -1);
            assert_eq!(vac4_presentations(context, read_vec, len, true, ptr::null_mut(), -1), -1);
            assert_eq!(vac4_presentations(context, read_vec, u64::MAX, true, ptr::null_mut(), 0), -1);
            assert_eq!(vac4_presentations(context, read_vec, len, true, ptr::null_mut(), 0), -1);
            assert_eq!(vac4_refusal(context, read_vec, u64::MAX, true), -1);
            assert_eq!(vac4_refusal(context, read_vec, len, true), -1);
        }
    }
}
