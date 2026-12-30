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
    public static func decoded(_ codec: String) -> Bool { codec == channelCodec || codec == objectCodec }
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

    /// An ISO base media file starts with an `ftyp` box: a cheap look before asking AVFoundation to open anything.
    private static func isMP4(_ url: URL) -> Bool {
        guard let file = try? PlaybackFile(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 8), head.count == 8 else { return false }
        return String(decoding: head[4..<8], as: UTF8.self) == "ftyp"
    }
}
