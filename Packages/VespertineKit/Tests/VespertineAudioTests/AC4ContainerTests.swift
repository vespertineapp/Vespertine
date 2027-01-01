// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import SFBAudioEngine
import Testing
@testable import VespertineAudio

/// AC-4 access units in the containers real files use: HLS and DASH segments keep them in movie fragments.
/// The files are written here from the synthetic `ajoc-move.ac4` stream; no media is stored.
@Suite("Dolby AC-4 containers")
struct AC4ContainerTests {
    private static let raw = Bundle.module.url(forResource: "ajoc-move.ac4", withExtension: nil, subdirectory: "Fixtures/Formats")!
    private static let stub = Bundle.module.url(forResource: "dolby-ac4-ims-stub.mp4", withExtension: nil, subdirectory: "Fixtures")!

    @Test("An HLS or DASH segment (fragmented MP4) plays the same samples as the raw stream, and seeks")
    func fragmented() throws {
        let units = try MP4Writer.units(Data(contentsOf: Self.raw))
        try #require(units.count == 15)
        let dsi = try #require(MP4.audioDescription(Self.stub, configuration: true)?.dac4)
        // Four units per fragment, and a clock that starts 10 s in, as a segment cut from a programme has it.
        let file = MP4Writer.movie(units, dsi: dsi, timescale: 48_000, duration: 2048, fragment: 4, start: 480_000)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try file.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(UndecodedFormat.undecodable(at: url) == .ac4)
        let expected = try Self.decode(Self.raw)
        let fragmented = try SourceOpener.pcmDecoder(for: url)
        #expect(fragmented.length == 30_720)
        let got = try Self.decode(url)
        #expect(got.count == expected.count && got.indices.allSatisfy { got[$0] == expected[$0] })
        #if canImport(Stageweft)
        // Only each fragment's first sample is flagged as a sync sample here, though every frame is one. That conflict,
        // common in real segments, must not change which decoder plays the file.
        #expect(try SourceOpener.probe(url).decoderName == SourceOpener.probe(Self.raw).decoderName)
        #endif
        try fragmented.seek(to: 15_300)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: fragmented.processingFormat, frameCapacity: 997))
        try fragmented.decode(into: buffer)
        try #require(buffer.frameLength == 997)
        for c in 0..<Int(buffer.format.channelCount) {
            #expect(UnsafeBufferPointer(start: buffer.floatChannelData![c], count: 997).elementsEqual(expected[c][15_300..<16_297]))
        }
    }

    @Test("HLS packed audio (raw AC-4 with an ID3 tag per segment), cut inside its last frame, plays its whole frames")
    func packedAudio() throws {
        let units = try MP4Writer.units(Data(contentsOf: Self.raw))
        try #require(units.count == 15)
        // An ID3v2.4 tag with one 53-byte PRIV frame, as an HLS packager writes the segment's timestamp.
        let id3 = Data("ID3".utf8) + Data([4, 0, 0, 0, 0, 0, 63]) + Data("PRIV".utf8) + Data([0, 0, 0, 53, 0, 0]) + Data(count: 53)
        var file = Data()
        for (i, unit) in units.enumerated() {
            if i % 5 == 0 { file += id3 }
            file += Data([0xAC, 0x40, UInt8(unit.count >> 8), UInt8(unit.count & 0xFF)]) + unit
        }
        file += Data([0xAC, 0x40, UInt8(units[0].count >> 8), UInt8(units[0].count & 0xFF)]) + units[0].prefix(20)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ac4")
        try file.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(UndecodedFormat.undecodable(at: url) == .ac4)
        #expect(DolbyAC4.frameRateIndex(at: url) == 13)
        let expected = try Self.decode(Self.raw)
        let got = try Self.decode(url)
        #expect(got.count == expected.count && got.indices.allSatisfy { got[$0] == expected[$0] })
        #expect(try SourceOpener.pcmDecoder(for: url).length == 30_720)
        #if canImport(Stageweft)
        // The cut must not change which decoder plays the file.
        #expect(try SourceOpener.probe(url).decoderName == SourceOpener.probe(Self.raw).decoderName)
        #endif
    }

    /// Every channel of a whole file, planar.
    static func decode(_ url: URL) throws -> [[Float]] {
        let pcm = try SourceOpener.pcmDecoder(for: url)
        let channels = Int(pcm.processingFormat.channelCount)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: pcm.processingFormat, frameCapacity: 4096))
        var out = [[Float]](repeating: [], count: channels)
        repeat {
            try pcm.decode(into: buffer)
            for c in 0..<channels {
                out[c].append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength)))
            }
        } while buffer.frameLength > 0
        return out
    }
}

/// A small MP4 writer for AC-4 access units: one sound track, as a plain movie or as an init segment followed by
/// movie fragments (ISO/IEC 14496-12 8.8, default-base-is-moof, as HLS and DASH write them).
enum MP4Writer {
    /// The access units of a raw AC-4 stream (sync word, then a 16-bit or 24-bit size, then the frame, then a CRC for 0xAC41).
    static func units(_ data: Data) -> [Data] {
        let b = [UInt8](data)
        var out: [Data] = [], p = 0
        while p + 4 <= b.count, b[p] == 0xAC, b[p + 1] & 0xFE == 0x40 {
            var size = Int(b[p + 2]) << 8 | Int(b[p + 3]), header = 4
            if size == 0xFFFF, p + 7 <= b.count { size = Int(b[p + 4]) << 16 | Int(b[p + 5]) << 8 | Int(b[p + 6]); header = 7 }
            guard p + header + size <= b.count else { break }
            out.append(Data(b[(p + header)..<(p + header + size)]))
            p += header + size + (b[p + 1] == 0x41 ? 2 : 0)
        }
        return out
    }

    static func box(_ type: String, _ parts: Data...) -> Data {
        let body = parts.reduce(Data(), +)
        return u32(UInt32(8 + body.count)) + Data(type.utf8) + body
    }

    static func u32(_ values: UInt32...) -> Data { Data(values.flatMap { withUnsafeBytes(of: $0.bigEndian, Array.init) }) }
    static func u64(_ value: UInt64) -> Data { Data(withUnsafeBytes(of: value.bigEndian, Array.init)) }

    /// `duration` is each unit's length in `timescale` ticks. `fragment` units per movie fragment, or nil for a plain
    /// movie. `start` is the first fragment's decode time.
    static func movie(_ units: [Data], dsi: Data, timescale: UInt32, duration: UInt32, fragment: Int? = nil, start: UInt64 = 0) -> Data {
        let total = fragment == nil ? UInt32(units.count) * duration : 0
        // Audio sample entry: reserved, data reference 1, reserved, 2 channels, 16 bits, 48 kHz.
        let entry = box("ac-4", Data(count: 6), Data([0, 1]), Data(count: 8), Data([0, 2, 0, 16, 0, 0, 0, 0]), u32(48_000 << 16),
                        box("dac4", dsi))
        func moov(_ table: Data, _ extra: Data = Data()) -> Data {
            let stbl = box("stbl", box("stsd", u32(0, 1), entry), table)
            // ISO/IEC 14496-12 requires a data reference: one entry, flagged as this same file.
            let dinf = box("dinf", box("dref", u32(0, 1), box("url ", u32(1))))
            let mdia = box("mdia", box("mdhd", u32(0, 0, 0, timescale, total, 0x55C4_0000)),
                           box("hdlr", u32(0, 0), Data("soun".utf8), Data(count: 13)), box("minf", box("smhd", u32(0, 0)), dinf, stbl))
            let tkhd = box("tkhd", u32(7, 0, 0, 1, 0, total), Data(count: 60))
            let mvhd = box("mvhd", u32(0, 0, 0, timescale, total, 0x10000, 0x100 << 16), Data(count: 70), u32(2))
            return box("moov", mvhd, box("trak", tkhd, mdia), extra)
        }
        let ftyp = box("ftyp", Data("iso6".utf8), u32(0), Data("iso6mp41".utf8))
        guard let fragment else {
            let sizes = units.reduce(Data()) { $0 + u32(UInt32($1.count)) }
            func table(_ offset: UInt32) -> Data {
                box("stts", u32(0, 1, UInt32(units.count), duration)) + box("stsc", u32(0, 1, 1, UInt32(units.count), 1))
                    + box("stsz", u32(0, 0, UInt32(units.count)), sizes) + box("stco", u32(0, 1, offset))
            }
            let header = ftyp.count + moov(table(0)).count + 8
            return ftyp + moov(table(UInt32(header))) + box("mdat", units.reduce(Data(), +))
        }
        let empty = box("stts", u32(0, 0)) + box("stsc", u32(0, 0)) + box("stsz", u32(0, 0, 0)) + box("stco", u32(0, 0))
        var out = ftyp + moov(empty, box("mvex", box("trex", u32(0, 1, 1, duration, 0, 0x0001_0000))))
        for (n, first) in stride(from: 0, to: units.count, by: fragment).enumerated() {
            let part = Array(units[first..<min(first + fragment, units.count)])
            // trun: data offset, first-sample flags (sync), a size per sample. Other samples take trex's non-sync flags.
            func moof(_ offset: UInt32) -> Data {
                let trun = box("trun", u32(0x205, UInt32(part.count), offset, 0x0200_0000), part.reduce(Data()) { $0 + u32(UInt32($1.count)) })
                let traf = box("traf", box("tfhd", u32(0x02_0000, 1)), box("tfdt", u32(1 << 24), u64(start + UInt64(first) * UInt64(duration))), trun)
                return box("moof", box("mfhd", u32(0, UInt32(n + 1))), traf)
            }
            out += moof(UInt32(moof(0).count + 8)) + box("mdat", part.reduce(Data(), +))
        }
        return out
    }
}
