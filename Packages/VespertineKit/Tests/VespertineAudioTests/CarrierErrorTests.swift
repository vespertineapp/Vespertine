// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import SFBAudioEngine
import Testing
@testable import VespertineAudio

struct CarrierErrorTests {
    private final class Broken: DolbyFrameSource, TrueHDUnitSource {
        let totalSamples: Int64 = 6144
        let sampleRate = 48_000.0
        let isEnhanced = false
        let damagedPackets = 0
        func next() throws -> [UInt8]? { throw CocoaError(.fileReadUnknown) }
        func next() throws -> DolbyFrames.Frame? { throw CocoaError(.fileReadUnknown) }
        func seek(toSample sample: Int64) throws -> Int64 { throw CocoaError(.fileReadUnknown) }
    }

    @Test(arguments: [false, true])
    func failedRead(_ mat: Bool) throws {
        let url = TrueHDPackingTests.temporary("ac3")
        let decoder: PCMDecoding = mat ? TrueHDBitstreamDecoder(url: url, source: Broken()) : BitstreamDecoder(url: url, source: Broken())
        try decoder.open()
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 512))
        buffer.frameLength = 512
        #expect(throws: CocoaError.self) { try decoder.decode(into: buffer, length: 512) }
        #expect(buffer.frameLength == 0)
        #expect(decoder.position == 0)
    }

    @Test(arguments: [0, 2, 8])
    func wrongFormat(_ width: Int) throws {
        let decoder: PCMDecoding
        if width == 0 {
            decoder = try BitstreamDecoder.open(url: TrueHDBitstreamTests.url("dolby-digital-tones.ac3"))
        } else {
            decoder = try TrueHDBitstreamDecoder.open(url: TrueHDBitstreamTests.url("truehd-tones.mka"), channels: width)
        }
        let wrong = try #require(AVAudioFormat(standardFormatWithSampleRate: decoder.processingFormat.sampleRate, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: wrong, frameCapacity: 512))
        #expect(throws: (any Error).self) { try decoder.decode(into: buffer, length: 512) }
        #expect(buffer.frameLength == 0)
        #expect(decoder.position == 0)
        let valid = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 512))
        try decoder.decode(into: valid, length: 512)
        #expect(valid.frameLength == 512)
        #expect(valid.int16ChannelData?[0][0] == Int16(bitPattern: IEC61937.pa))
    }

    @Test(arguments: [false, true])
    func skipRefusedFile(_ queued: Bool) throws {
        let bad = PlayableItem(url: TrueHDPackingTests.temporary("wav"))
        defer { try? FileManager.default.removeItem(at: bad.url) }
        let burst = try IEC61937.burst(type: IEC61937.typeAC3, payload: [11, 119], lengthInBytes: false, period: 1536)
        let pair = (0...1).map { channel in
            stride(from: channel, to: burst.count * 2, by: 2).map { Int32(burst[$0 % burst.count]) }
        }
        try GoldenFixtures.writeWAV(ints: pair, bits: 16, rate: 48_000, to: bad.url)
        let rig = ReceiverSessionTests.Rig()
        let engine = rig.engine
        defer { engine.stopAndWait() }
        let first = PlayableItem(url: TrueHDBitstreamTests.url("dts-tones.dts"))
        let next = PlayableItem(url: TrueHDBitstreamTests.url("dolby-digital-tones.ac3"))
        let failures = Locked<[UUID]>([])
        engine.eventHandler = { event in
            if case .failed(let item?, _) = event { failures.withLock { $0.append(item.id) } }
        }
        engine.nextItemProvider = { $0.id == first.id ? bad : $0.id == bad.id ? next : nil }
        engine.play(queued ? first : bad)
        try rig.sync()
        let session = try #require(engine.currentSessionForTesting)
        try #require(rig.wait {
            if queued, let out = session.simulated, !out.isShutDown { _ = out.advance(seconds: 0.05) }
            return engine.snapshot.item?.id == next.id
        })
        #expect(rig.wait { failures.withLock { $0 } == [bad.id] })
        #expect(rig.attempts.withLock { $0.allSatisfy { $0.mode == .bitstream } })
    }
}
