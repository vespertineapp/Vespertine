// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Explicit surround file formats")
struct SurroundFormatTests {
    private func fixture(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/Formats"))
    }

    @Test("A clear DTS core reaches the receiver intact from raw and selected container tracks",
          arguments: ["core-51.dts", "core-pair.mka"])
    func dtsCore(_ name: String) throws {
        let url = try fixture(name)
        let stream = name.hasSuffix("mka") ? 1 : nil
        let source = try SourceOpener.probe(url, audioStream: stream)
        try #require(source.format.codec == "DTS")
        #expect(SourceInspector.canBitstream(url, codec: source.format.codec))
        #expect(!source.canBitstream(PlayableItem(url: url, regionStartFrame: 1, regionFrameLength: 500)))
        #expect(source.canBitstream(PlayableItem(url: url, audioStream: stream)))
        let plan = FormatPlanner.plan(source: source.format, device: TrueHDOutputTests.receiver(nil), bitstream: true)
        try #require(plan.mode == .bitstream)
        let decoder = try SourceOpener.decoder(for: source, plan: plan, item: PlayableItem(url: url))
        let block = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 113))
        var words = [UInt16]()
        repeat {
            try decoder.decode(into: block)
            words += UnsafeBufferPointer(start: block.int16ChannelData![0], count: Int(block.frameLength) * 2).map(UInt16.init(bitPattern:))
        } while block.frameLength > 0
        try #require(words.count == 6 * 1024)
        let raw = try Data(contentsOf: fixture("core-51.dts"))
        var payload = Data()
        for i in stride(from: 0, to: words.count, by: 1024) {
            #expect(Array(words[i..<(i + 4)]) == [0xf872, 0x4e1f, 11, 8192])
            for word in words[(i + 4)..<(i + 516)] {
                payload.append(UInt8(word >> 8))
                payload.append(UInt8(truncatingIfNeeded: word))
            }
            #expect(words[(i + 516)..<(i + 1024)].allSatisfy { $0 == 0 })
        }
        #expect(raw == payload)
        try decoder.seek(to: 1_202)
        #expect(decoder.position == 1_024)
        try decoder.decode(into: block)
        #expect(UInt16(bitPattern: block.int16ChannelData![0][0]) == 0xf872)
    }

    private func wave(_ channels: Int, _ kind: UInt32, _ bits: Int, _ data: Data, mask: UInt32 = 0) -> Data {
        func le<T: FixedWidthInteger>(_ n: T) -> Data { withUnsafeBytes(of: n.littleEndian) { Data($0) } }
        var out = Data("RIFF".utf8)
        out += le(UInt32(70 + data.count))
        out += Data("WAVEJUNK".utf8)
        out += le(UInt32(1)) + Data([0, 0])
        out += Data("fmt ".utf8)
        out += le(UInt32(40)) + le(UInt16(0xfffe)) + le(UInt16(channels))
        let width = channels * bits / 8
        out += le(UInt32(48_000)) + le(UInt32(48_000 * width)) + le(UInt16(width))
        out += le(UInt16(bits)) + le(UInt16(22)) + le(UInt16(bits)) + le(mask)
        out += le(kind) + Data([0x21, 0x07, 0xd3, 0x11, 0x86, 0x44, 0xc8, 0xc1, 0xca, 0, 0, 0])
        out += Data("data".utf8) + le(UInt32(data.count)) + data
        return out
    }

    @Test func checkCarrierBeforeMixingAxes() throws {
        let url = TrueHDPackingTests.temporary("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        var data = Data(count: 3072 * 8)
        for offset in [0, 1536 * 8] {
            data.replaceSubrange(offset..<(offset + 4), with: [0x72, 0xf8, 0x1f, 0x4e])
            data[offset + 8] = 1
        }
        try wave(4, 1, 16, data).write(to: url)
        #expect(throws: DTSError.self) { _ = try SourceOpener.probe(url) }
        #expect(!SourceInspector.allowsOriginal(url))
    }

    @Test("First-order B-format channels are axes, never four independent speakers", arguments: [16, 24, 32])
    func ambisonics(_ depth: Int) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + (depth == 16 ? ".amb" : ".wav"))
        defer { try? FileManager.default.removeItem(at: url) }
        var data = Data()
        for i in 0..<4 {
            for c in 0..<4 {
                let positive = i == c
                let word = depth == 32 ? Float(positive ? 0.5 : 0).bitPattern : positive ? UInt32(1 << (depth - 2)) : 0
                for b in 0..<(depth / 8) { data.append(UInt8(truncatingIfNeeded: word >> (b * 8))) }
            }
        }
        try wave(4, depth == 32 ? 3 : 1, depth, data).write(to: url)
        let source = try SourceOpener.probe(url)
        try #require(source.format.codec == "Ambisonics B-Format")
        #expect(!source.exactAsIntegers && source.decoderName.contains("FuMa"))
        let decoder = try SourceOpener.pcmDecoder(for: url)
        try #require(decoder.processingFormat.channelCount == 12 && decoder.length == 4)
        let b = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 8))
        try decoder.decode(into: b)
        try #require(b.frameLength == 4)
        let p = b.floatChannelData!
        #expect(p[0][0] == p[11][0] && p[0][0] > 0)
        #expect(p[0][1] > 0 && p[4][1] < 0)
        #expect(p[0][2] > 0 && p[1][2] < 0)
        #expect(p[8][3] > 0 && p[0][3] < 0)
        #expect((0..<4).allSatisfy { p[3][$0] == 0 })
        let height = p[8][3]
        try decoder.seek(to: 3)
        try decoder.decode(into: b)
        #expect(b.frameLength == 1 && p[8][0] == height)
        try decoder.decode(into: b)
        #expect(b.frameLength == 0)
    }

    @Test("Unknown higher order and incomplete or speaker-masked B-Format are refused")
    func malformed() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".amb")
        defer { try? FileManager.default.removeItem(at: url) }
        for input in [wave(9, 1, 16, Data(count: 90)), wave(4, 1, 16, Data(count: 7)),
                      wave(4, 1, 16, Data(count: 80), mask: 15)] {
            try input.write(to: url)
            #expect(throws: (any Error).self) { try SourceOpener.probe(url) }
        }
    }

    @Test("Core framing requires an exact size, sync, packing and matching clock")
    func dtsPacking() throws {
        let url = try fixture("core-51.dts")
        let raw = try Data(contentsOf: url)
        let be = Array(raw.prefix(1024))
        var le = be
        for i in stride(from: 0, to: le.count, by: 2) { le.swapAt(i, i + 1) }
        let reference = try DTSCoreCarrierDecoder.wrap(be, rate: 48_000)
        #expect(try DTSCoreCarrierDecoder.wrap(le, rate: 48_000) == reference)
        #expect(throws: (any Error).self) { try DTSCoreCarrierDecoder.wrap(be, rate: 44_100) }
        for invalid in [Array(be.dropLast()), be + [0x64, 0x58, 0x20, 0x25], [0x1f, 0xff, 0xe8, 0] + Array(be.dropFirst(4))] {
            #expect(throws: (any Error).self) { try DTSCoreCarrierDecoder.wrap(invalid, rate: 48_000) }
        }
        let bad = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".dts")
        defer { try? FileManager.default.removeItem(at: bad) }
        try (raw + Data([0x7f, 0xfe, 0x80])).write(to: bad)
        #expect(throws: (any Error).self) { try DTSCoreCarrierDecoder(url: bad, stream: nil, rate: 48_000) }
        #expect(throws: (any Error).self) {
            try NetworkPlaybackCache.cancellingReads(when: { true }) {
                try DTSCoreCarrierDecoder(url: url, stream: nil, rate: 48_000)
            }
        }
    }

    @Test("Horizontal FuMa preserves signed 24-bit samples and accepts odd data padding")
    func horizontal() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".amb")
        defer { try? FileManager.default.removeItem(at: url) }
        var padded = wave(3, 1, 24, Data([0, 0, 0, 0, 0, 0x80, 0, 0, 0]))
        padded.append(0)
        padded[4] += 1
        try padded.write(to: url)
        let decoder = try SourceOpener.pcmDecoder(for: url)
        try #require(decoder.processingFormat.channelCount == 4)
        let b = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 8))
        try decoder.decode(into: b)
        #expect((0..<4).map { b.floatChannelData![$0][0] } == [-0.25, -0.25, 0.25, 0.25])
        #expect(throws: (any Error).self) { try decoder.seek(to: 2) }
    }

    @Test("Nonfinite sound-field components are rejected before reaching the mixer")
    func nonfinite() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try wave(4, 3, 32, Data([0, 0, 0x80, 0x7f]) + Data(count: 12)).write(to: url)
        // The carrier check now reads the unmixed axes during open.
        #expect(throws: DTSError.self) { _ = try SourceOpener.pcmDecoder(for: url) }
    }
}

extension SurroundFormatTests {
    @Test("FuMa WXY and WXYZ reach the same floor speakers as ACN/SN3D", arguments: [3, 4], [false, true])
    func fumaCircle(axes: Int, seven: Bool) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).amb")
        defer { try? FileManager.default.removeItem(at: url) }
        let planes = AmbisonicTests.circle(order: 1, n3d: false)
        var data = Data()
        for i in planes[0].indices {
            for sample in [planes[0][i] / Float(2).squareRoot(), planes[3][i], planes[1][i], planes[2][i]].prefix(axes) {
                withUnsafeBytes(of: sample.bitPattern.littleEndian) { data.append(contentsOf: $0) }
            }
        }
        try wave(axes, 3, 32, data).write(to: url)
        try AmbisonicTests.checkCircle(url, order: 1, seven: seven)
        try AmbisonicTests.checkCircle(url, order: 1, seven: seven, folded: true, fumaAxes: axes)
    }
}
