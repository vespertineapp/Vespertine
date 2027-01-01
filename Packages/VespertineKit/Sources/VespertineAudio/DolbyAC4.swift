//
// Vespertine: Dolby AC-4 (immersive stereo and Atmos Music masters in MP4).
// SPDX-License-Identifier: GPL-3.0-or-later
//
// AVFoundation can identify some tracks even when the channel decoder cannot open them.
import AVFoundation
import CoreMedia
import Foundation

public enum DolbyAC4 {
    public static let codecName = "Dolby AC-4"
    public static let channelCodec = "Dolby AC-4 (channel PCM)"
    public static let objectCodec = "Dolby AC-4 (A-JOC)"
    public static let directCodec = "Dolby AC-4 (objects)"
    public static func decoded(_ codec: String) -> Bool { codec == channelCodec || codec == objectCodec || codec == directCodec }
    /// Core Audio's format ID: 'ac-4'.
    static let formatID: AudioFormatID = 0x6163_2D34
    static let containerExtensions: Set<String> = ["mp4", "m4a", "m4b", "m4v", "mov"]

    /// The format of the file's first audio track when it is AC-4, else nil. Reads only the container's description of
    /// the track: the sample entry's bit depth (always 16 in an AC-4 entry) says nothing, so none is reported.
    public static func format(of url: URL) -> SourceFormat? {
        guard containerExtensions.contains(url.pathExtension.lowercased()), isMP4(url) else { return nil }
        guard let track = LoadedAudioTrack(AVURLAsset(url: url)), let description = track.format,
              CMFormatDescriptionGetMediaSubType(description) == formatID,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { return nil }
        var format = SourceFormat(encoding: .lossy, codec: codecName, sampleRate: asbd.mSampleRate, bitDepth: nil,
                            channels: Int(asbd.mChannelsPerFrame))
        format.ac4CodecParameter = codecParameter(at: url)
        return format
    }

    static func codecParameter(at url: URL) -> String? {
        guard containerExtensions.contains(url.pathExtension.lowercased()),
              let config = MP4.audioDescription(url, configuration: true)?.dac4 else { return nil }
        return codecParameter(config)
    }

    /// ETSI TS 103 190-2 Annex E.6 and E.13. Only match an exact advertised
    /// profile when the first presentation has a readable compatibility level.
    static func codecParameter(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, bytes[0] >> 5 == 1,
              bytes[1] & 1 != 0 || bytes[2] != 0 else { return nil }
        let version = (Int(bytes[0] & 31) << 2) | Int(bytes[1] >> 6)
        var bits = 24
        if version > 1 {
            bits += 1
            if bytes[3] & 0x80 != 0 {
                bits += 17
                if bytes[5] & 0x40 != 0 { bits += 128 }
            }
        }
        // ac4_bitrate_dsi is 66 bits, followed by byte alignment.
        var p = (bits + 66 + 7) / 8
        guard p + 2 <= bytes.count else { return nil }
        let presentation = bytes[p]
        var length = Int(bytes[p + 1])
        p += 2
        if length == 255 {
            guard p + 2 <= bytes.count else { return nil }
            length += Int(bytes[p]) * 256 + Int(bytes[p + 1])
            p += 2
        }
        guard length > 0, length <= bytes.count - p, presentation == 1 || presentation == 2,
              bytes[p] >> 3 != 6 else { return nil }
        return String(format: "ac-4.%02x.%02x.%02x", version, Int(presentation), Int(bytes[p] & 7))
    }

    /// Video frame rates by `frame_rate_index` (ETSI TS 103 190-1 table 83): an AC-4 frame lasts one video frame.
    static let frameRates = ["23.976", "24", "25", "29.97", "30", "47.95", "48", "50", "59.94", "60", "100", "119.88", "120", "23.44"]

    /// The frame rate of the stream, as `frame_rate_index`: from the MP4 sample entry's `dac4`, or the first raw frame's TOC.
    static func frameRateIndex(at url: URL) -> Int? {
        if containerExtensions.contains(url.pathExtension.lowercased()) {
            // ac4_dsi_version (3), bitstream_version (7), fs_index (1), frame_rate_index (4).
            guard let dsi = MP4.audioDescription(url, configuration: true)?.dac4, dsi.count >= 2 else { return nil }
            return Int(dsi[dsi.startIndex + 1] >> 1) & 15
        }
        if AC4TransportStream.extensions.contains(url.pathExtension.lowercased()) {
            return AC4TransportStream.firstFrame(at: url).flatMap(tocHeader)?.frameRateIndex
        }
        guard url.pathExtension.lowercased() == "ac4", let head = rawHead(url, 16) else { return nil }
        return tocFrameRateIndex(head)
    }

    /// Up to `count` bytes from the start of a raw AC-4 stream, after any ID3v2 tags: HLS packed audio starts each
    /// segment with one. Fewer when the file is shorter.
    static func rawHead(_ url: URL, _ count: Int) -> [UInt8]? {
        guard let file = try? PlaybackFile(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var offset: UInt64 = 0
        for _ in 0..<16 {
            guard (try? file.seek(toOffset: offset)) != nil, let data = try? file.read(upToCount: max(count, 10)) else { return nil }
            let b = [UInt8](data)
            // "ID3", version, flags, a 28-bit size in four 7-bit bytes, then a 10-byte footer when flagged.
            guard b.count >= 10, b[0] == 0x49, b[1] == 0x44, b[2] == 0x33, b[6..<10].allSatisfy({ $0 < 0x80 }) else {
                return b.isEmpty ? nil : Array(b.prefix(count))
            }
            let size = b[6..<10].reduce(UInt64(0)) { $0 << 7 | UInt64($1) }
            offset += 10 + size + (b[5] & 0x10 != 0 ? 10 : 0)
        }
        return nil
    }

    /// `frame_rate_index` from a raw sync frame's TOC (ETSI TS 103 190-1 4.2.1 and 4.3.3).
    static func tocFrameRateIndex(_ b: [UInt8]) -> Int? {
        guard b.count >= 4, b[0] == 0xAC, b[1] & 0xFE == 0x40 else { return nil }
        var bit = (b[2] == 0xFF && b[3] == 0xFF ? 7 : 4) * 8
        func read(_ n: Int) -> Int? {
            var v = 0
            for _ in 0..<n {
                guard bit / 8 < b.count else { return nil }
                v = v << 1 | Int(b[bit / 8] >> (7 - bit % 8)) & 1
                bit += 1
            }
            return v
        }
        guard var version = read(2) else { return nil }
        if version == 3 {
            // variable_bits(2)
            var value = 0
            while true {
                guard let part = read(2), let more = read(1) else { return nil }
                value += part
                if more == 0 { break }
                value = (value << 2) + 4
            }
            version += value
        }
        // sequence_counter, b_wait_frames [wait_frames, br_code], fs_index, frame_rate_index.
        guard read(10) != nil, let wait = read(1) else { return nil }
        if wait == 1 {
            guard let frames = read(3) else { return nil }
            if frames > 0, read(2) == nil { return nil }
        }
        guard read(1) != nil else { return nil }
        return read(4)
    }

    /// The decoder has no 48 kHz output clock for 29.97, 59.94 and 119.88 fps: a frame there is 1601.6, 800.8 or 400.4
    /// samples long. A short technical phrase naming the rate for the failure message, else nil.
    static func unsupportedFrameRate(at url: URL) -> String? {
        guard let index = frameRateIndex(at: url), [3, 8, 11].contains(index) else { return nil }
        return "\(codecName) · \(frameRates[index]) fps"
    }

    /// "Dolby AC-4 · …" naming what the decoder lacks for the stream (a transport stream's first AC-4 stream), when the core
    /// says; nil otherwise. Reads up to 50 frames, so only for a stream that has already failed to open.
    static func unsupportedFeature(at url: URL) -> String? {
        var pid: Int?
        if AC4TransportStream.extensions.contains(url.pathExtension.lowercased()) {
            guard let first = AC4TransportStream.tracks(at: url).first else { return nil }
            pid = first.pid
        }
        let reason: String
        switch AC4Decoder.refusal(url: url, transportPID: pid) {
        case 1: reason = String(localized: "speaker layout not supported", comment: "Why an AC-4 stream can't be played, after “Dolby AC-4 · ”.")
        case 2: reason = String(localized: "more audio parts than supported", comment: "Why an AC-4 stream can't be played, after “Dolby AC-4 · ”. The parts are the substreams a version of the soundtrack is built from.")
        case 3: reason = String(localized: "alternative audio parts not supported", comment: "Why an AC-4 stream can't be played, after “Dolby AC-4 · ”. Alternative parts: substreams that stand in for one another.")
        case 4: reason = String(localized: "object layout not supported", comment: "Why an AC-4 stream can't be played, after “Dolby AC-4 · ”. The layout of an object mix: its fixed channels (the bed).")
        default: return nil
        }
        return "\(codecName) · \(reason)"
    }

    /// An ISO base media file starts with an `ftyp` box: a cheap look before asking AVFoundation to open anything.
    private static func isMP4(_ url: URL) -> Bool {
        guard let file = try? PlaybackFile(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 8), head.count == 8 else { return false }
        return String(decoding: head[4..<8], as: UTF8.self) == "ftyp"
    }
}
