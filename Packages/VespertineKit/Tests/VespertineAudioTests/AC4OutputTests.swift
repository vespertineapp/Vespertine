// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import CoreAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Dolby AC-4 receiver and speaker rendering")
struct AC4OutputTests {
    private func fixture(_ data: [UInt8]) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ac4")
        try Data(data).write(to: file)
        return file
    }

    // A timing header and dummy data. No audio decoder can open the payload.
    private func frame(_ count: Int = 5, independent: Bool = true) -> [UInt8] {
        [0xac, 0x40, UInt8(count >> 8), UInt8(truncatingIfNeeded: count), 0x80, 0x07, independent ? 0x70 : 0x50]
            + [UInt8](repeating: 0xa5, count: count - 3)
    }

    @Test func mutedCarrierWithoutDecoder() throws {
        let url = try fixture(frame() + frame())
        defer { try? FileManager.default.removeItem(at: url) }
        let rig = ReceiverSessionTests.Rig()
        let links = [EncodedFormat(formatID: DolbyAC4.formatID, minRate: 48_000, maxRate: 48_000, channels: 2)]
        rig.listed.withLock { $0 = [ReceiverSessionTests.output(TrueHDOutputTests.receiver(links))] }
        rig.settings.digitalVolumeDB = -120
        rig.engine.update(settings: rig.settings)
        rig.engine.play(PlayableItem(url: url))
        try rig.sync()
        #expect(rig.attempts.withLock { $0.isEmpty })
        #expect(rig.engine.snapshot.lastError != nil)
    }

    @Test("Only a fixed-width AC-4 link can carry IEC 61937-14")
    func routing() throws {
        let url = try fixture(frame() + frame(independent: false))
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try SourceOpener.probe(url, ac4Rates: [48_000])
        let link = EncodedFormat(formatID: DolbyAC4.formatID, minRate: 48_000, maxRate: 48_000, channels: 2)
        let device = TrueHDOutputTests.receiver([link])
        let plan = FormatPlanner.plan(source: source.format, device: device, bitstream: true)
        #expect(plan.mode == .bitstream && plan.encodedFormatID == DolbyAC4.formatID)
        #expect(plan.channels == 2 && plan.deviceSampleRate == 48_000)
        #expect(FormatPlanner.plan(source: source.format, device: device).mode == .pcm)
        var pcm = source.format
        pcm.codec = DolbyAC4.channelCodec
        pcm.channels = 2
        #expect(FormatPlanner.plan(source: pcm, device: TrueHDOutputTests.receiver(nil), bitstream: true).mode == .pcm)
        pcm.ac4CarrierRate = nil
        #expect(FormatPlanner.plan(source: pcm, device: device, bitstream: true).mode == .pcm)
        let good = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: DolbyAC4.formatID,
            mFormatFlags: 0, mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        func accepts(_ a: AudioStreamBasicDescription, _ b: AudioStreamBasicDescription) -> Bool {
            OutputSession.carries(DolbyAC4.formatID, physical: a, virtual: b, rate: 48_000, channels: 2)
        }
        #expect(accepts(good, good))
        var bad = good
        bad.mFormatID = kAudioFormatLinearPCM
        #expect(!accepts(bad, good) && !accepts(good, bad))
        bad = good
        bad.mBytesPerPacket = 0
        #expect(!accepts(bad, good) && !accepts(good, bad))
        bad = good
        bad.mFormatFlags = kAudioFormatFlagIsBigEndian
        #expect(!accepts(good, bad))
        let decoder = try SourceOpener.decoder(for: source, plan: plan, item: PlayableItem(url: url))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 97))
        var words: [UInt16] = []
        repeat {
            try decoder.decode(into: buffer)
            let samples = UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength) * 2)
            words.append(contentsOf: samples.map(UInt16.init(bitPattern:)))
        } while buffer.frameLength > 0
        try #require(words.count == 8192)
        #expect(Array(words.prefix(9)) == [0xf872, 0x4e1f, 0xd18, 72, 0xac40, 5, 0x8007, 0x70a5, 0xa500])
        #expect(words[9..<4096].allSatisfy { $0 == 0 })
        #expect(words[4096] == 0xf872 && words[4103] == 0x50a5)
        try decoder.seek(to: 3500)
        #expect(decoder.position == 0)
        try decoder.decode(into: buffer)
        #expect(UInt16(bitPattern: buffer.int16ChannelData![0][0]) == 0xf872)
    }

    @Test("Every MP4 access unit gets one sync header and retains its payload")
    func mp4Packets() throws {
        let stub = try #require(Bundle.module.url(forResource: "dolby-ac4-ims-stub.mp4", withExtension: nil, subdirectory: "Fixtures"))
        var mp4 = try Data(contentsOf: stub)
        let start = try #require(mp4.range(of: Data("mdat".utf8))).upperBound
        try #require(mp4.count - start == 24 * 96)
        for i in 0..<24 {
            let offset = start + i * 96
            mp4.replaceSubrange(offset..<(offset + 96), with: frame(96).dropFirst(4))
            mp4[offset + 95] = UInt8(i)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        try mp4.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let d = try #require(AC4CarrierDecoder(url: url, rates: [48_000]))
        let b = try #require(AVAudioPCMBuffer(pcmFormat: d.processingFormat, frameCapacity: 2048))
        for i in 0..<24 {
            try d.decode(into: b)
            try #require(b.frameLength == 2048)
            let words = b.int16ChannelData![0]
            #expect(words[3] == 800 && UInt16(bitPattern: words[4]) == 0xac40 && words[5] == 96)
            for j in 0..<48 {
                let off = start + i * 96 + 2 * j
                let expected = UInt16(mp4[off]) << 8 | UInt16(mp4[off + 1])
                if UInt16(bitPattern: words[6 + j]) != expected { Issue.record("MP4 packet mismatch"); return }
            }
        }
        #expect(d.position == d.length)
    }

    @Test("Raw fractional AC-4 carrier cadence is independent of PCM decoder support")
    func fractional() throws {
        for (code, periods) in [(3, [1602, 1601, 1602, 1601, 1602]), (8, [801, 801, 800, 801, 801]), (11, [400, 401, 400, 401, 400])] {
            var data: [UInt8] = []
            for seq in 0..<10 {
                var unit = frame()
                unit[5] = UInt8(seq << 4 | 4 | (code >> 2))
                unit[6] = UInt8((code & 3) << 6 | 0x30)
                data += unit
            }
            let url = try fixture(data)
            defer { try? FileManager.default.removeItem(at: url) }
            let decoder = try #require(AC4CarrierDecoder(url: url, rates: [48_000]))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 2048))
            for samples in periods + periods {
                try decoder.decode(into: buffer, length: UInt32(samples))
                #expect(buffer.frameLength == samples)
                #expect(UInt16(bitPattern: buffer.int16ChannelData![0][0]) == 0xf872)
                #expect(buffer.int16ChannelData![0][2] == Int16(code << 8 | 0x18))
            }
            #expect(decoder.position == decoder.length)
        }
    }

    @Test("A large frame requires HBR4 for the entire file")
    func highRate() throws {
        let url = try fixture(frame() + frame(8192))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(AC4CarrierDecoder(url: url, rates: [48_000]) == nil)
        let d = try #require(AC4CarrierDecoder(url: url, rates: [48_000, 192_000]))
        #expect(d.processingFormat.sampleRate == 192_000 && d.length == 16_384)
        try d.seek(to: 8193)
        #expect(d.position == 8192)
        let b = try #require(AVAudioPCMBuffer(pcmFormat: d.processingFormat, frameCapacity: 8192))
        try d.decode(into: b)
        #expect(b.int16ChannelData![0][2] == 0xd38 && b.int16ChannelData![0][3] == 8196)
    }

    @Test("Reject truncated, dependent, corrupt CRC and oversized input before opening the link")
    func invalid() throws {
        for bytes in [Array(frame().dropLast()), frame(independent: false), [0xac, 0x41] + frame().dropFirst(2) + [0, 0], frame(32752)] {
            let url = try fixture(Array(bytes))
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(AC4CarrierDecoder(url: url, rates: [48_000, 192_000]) == nil)
        }
    }

    private var scene: URL {
        Bundle.module.url(forResource: "ajoc-move.ac4", withExtension: nil, subdirectory: "Fixtures/Formats")!
    }

    @Test("Eight objects, a separate LFE, and a timed move from centre to top rear right", arguments: [ImmersiveLayout.surround714, .surround916])
    func objectPlayback(layout: ImmersiveLayout) throws {
        let channels = layout.roles.count
        let source = try SourceOpener.probe(scene, sceneLayout: layout)
        // A test run with explicit tables must exercise the source engine.
        // The fallback must not turn a failed preflight into a passing test.
        if let path = ProcessInfo.processInfo.environment["VESPERTINE_STAGEWEFT_TABLES"], !path.isEmpty {
            #expect(source.decoderName.hasPrefix("Stageweft"))
        }
        #expect(source.format.codec == DolbyAC4.objectCodec)
        #expect(source.format.channelLabels == layout.roles.map(\.channelLabel))
        #expect(!source.matchesScene(layout.wide ? .surround714 : .surround916, estimateIMS: false))
        let plan = OutputPlan(mode: .pcm, deviceSampleRate: 48_000, decodedSampleRate: 48_000,
                              physicalBitDepth: 32, channels: channels, dsdConvertedToPCM: false, reason: "")
        let pcm = try SourceOpener.decoder(for: source, plan: plan, item: PlayableItem(url: scene))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: pcm.processingFormat, frameCapacity: 997))
        var samples = [[Float]](repeating: [], count: channels)
        try #require(pcm.processingFormat.channelCount == channels)
        repeat {
            try pcm.decode(into: buffer)
            for c in 0..<channels {
                samples[c].append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength)))
            }
        } while buffer.frameLength > 0
        try #require(samples.allSatisfy { $0.count == 30_720 && $0.allSatisfy(\.isFinite) })
        func rms(_ channel: Int, _ start: Int) -> Float {
            (samples[channel][start..<(start + 2048)].reduce(0) { $0 + $1 * $1 } / 2048).squareRoot()
        }
        for c in [0, 1, 3, 4, 5, 7, 8, 9] {
            #expect((0.03...0.055).contains(rms(c, 8192)))
            #expect((0.03...0.055).contains(rms(c, 20480)))
        }
        #expect(rms(2, 8192) > 0.03 && rms(11, 8192) == 0)
        #expect(rms(2, 20480) == 0 && rms(11, 20480) > 0.03)
        #expect(rms(2, 14336) > 0.01 && rms(11, 14336) > 0.01)
        #expect(samples[6].allSatisfy { $0 == 0 } && samples[10].allSatisfy { $0 == 0 })
        try pcm.seek(to: 15_300)
        try pcm.decode(into: buffer)
        try #require(buffer.frameLength == 997)
        for c in 0..<channels {
            let got = UnsafeBufferPointer(start: buffer.floatChannelData![c], count: 997)
            #expect(got.elementsEqual(samples[c][15_300..<16_297]))
        }
    }

    @Test("A receiver refusing normal AC-4 gets HBR4 before PCM", arguments: [false, true])
    func retryLink(refuseBoth: Bool) throws {
        let formats = [48_000.0, 192_000].map { EncodedFormat(formatID: DolbyAC4.formatID, minRate: $0, maxRate: $0, channels: 2) }
        let device = OutputDevice(id: 4521, uid: "ac4-hdmi", name: "HDMI", manufacturer: "", modelUID: nil,
                                  transport: .hdmi, nominalSampleRate: 48_000,
                                  capabilities: TrueHDOutputTests.receiver(formats), hasHardwareVolume: false, isDefault: true)
        let engine = PlaybackEngine()
        defer { engine.stopAndWait() }
        let rates = Locked<[Double]>([])
        let accepted = DispatchSemaphore(value: 0)
        engine.outputListing = { [device] in [device] }
        engine.sessionFactory = { _, plan in
            if plan.encodedFormatID == DolbyAC4.formatID {
                rates.withLock { $0.append(plan.deviceSampleRate) }
                if plan.deviceSampleRate == 48_000 || refuseBoth { throw DTSError.decoding }
            }
            let session = try OutputSession(simulating: plan, rate: plan.deviceSampleRate, bufferFrames: 512)
            session.simulated!.held = true
            if (refuseBoth && plan.mode == .pcm) || (!refuseBoth && plan.mode == .bitstream) { accepted.signal() }
            return session
        }
        var settings = EngineSettings()
        settings.deviceUID = device.uid
        settings.bitstreamDeviceUIDs = [device.uid]
        engine.update(settings: settings)
        engine.play(PlayableItem(url: scene))
        try #require(accepted.wait(timeout: .now() + 10) == .success)
        #expect(rates.withLock { $0 } == [48_000, 192_000])
    }

    @Test("Both carrier types preserve all object metadata through the output converter", arguments: [1, 4])
    func objectCarrier(factor: Int) throws {
        let rate = Double(factor * 48_000)
        let link = EncodedFormat(formatID: DolbyAC4.formatID, minRate: rate, maxRate: rate, channels: 2)
        let source = try SourceOpener.probe(scene, ac4Rates: [rate])
        let plan = FormatPlanner.plan(source: source.format, device: TrueHDOutputTests.receiver([link]), bitstream: true)
        try #require(plan.mode == .bitstream && plan.encodedFormatID == DolbyAC4.formatID)
        let decoder = try SourceOpener.decoder(for: source, plan: plan, item: PlayableItem(url: scene))
        let ring = try #require(AudioFormats.float32(sampleRate: rate, channels: 2, interleaved: true, layout: nil))
        let converter = try #require(OutputSession.converter(from: decoder.processingFormat, to: ring, plan: plan))
        let frames = AVAudioFrameCount(2048 * factor)
        let input = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: frames))
        let output = try #require(AVAudioPCMBuffer(pcmFormat: ring, frameCapacity: frames))
        var data = Data()
        for _ in 0..<15 {
            try decoder.decode(into: input)
            try #require(input.frameLength == frames)
            try converter.convert(to: output, from: input)
            try #require(output.frameLength == frames)
            let floats = UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(frames) * 2)
            let words = floats.map { UInt16(bitPattern: Int16(clamping: Int(($0 * 32768).rounded()))) }
            try #require(words[0] == 0xf872 && words[1] == 0x4e1f && words[2] == (factor == 1 ? 0xd18 : 0xd38))
            let size = Int(words[3]) / (factor == 1 ? 8 : 1)
            try #require(size > 4 && size + 16 <= Int(frames) * 4)
            for i in 0..<size {
                data.append(UInt8(truncatingIfNeeded: words[4 + i / 2] >> (i.isMultiple(of: 2) ? 8 : 0)))
            }
        }
        let file = try Data(contentsOf: scene)
        #expect(data == file)
        #expect(decoder.position == decoder.length)
    }
}
