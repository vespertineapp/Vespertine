// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import Testing
@testable import VespertineAudio
import VespertineLibrary

struct IAMFPlaybackTests {
    /// Two small channel-identification ramps, with a trim at each edge.
    private func fixture() -> Data {
        var data = Data()
        func obu(_ header: UInt8, _ bytes: [UInt8]) {
            data.append(contentsOf: [header, UInt8(bytes.count)])
            data.append(contentsOf: bytes)
        }
        obu(248, [105,97,109,102,0,0])
        obu(0, [1,105,112,99,109,8,0,0,1,16,0,0,187,128])
        obu(8, [2,0,1,1,0,0,32,16,1,1])
        let gain: [UInt8] = [5,128,247,2,128,0,0]
        let presentation: [UInt8] = [3,0,1,1,2,0,0]
        let layout: [UInt8] = [1,128,0,0,0,0,0]
        let tags: [UInt8] = [1] + Array("title\0Ramp\0".utf8)
        obu(16, presentation + gain + gain + layout + tags)
        for frame in 0..<2 {
            var audio: [UInt8] = frame == 0 ? [0,2] : [1,0]
            for i in 0..<8 {
                let v = UInt8(1 + i + 8 * frame)
                audio += [v,0,2*v,0]
            }
            obu(50, audio)
        }
        return data
    }

    @Test func layoutDuringPlayback() throws {
        let file = TrueHDPackingTests.temporary("iamf")
        let rig = ReceiverSessionTests.Rig()
        defer { rig.engine.stopAndWait(); try? FileManager.default.removeItem(at: file) }
        try fixture().write(to: file)
        rig.settings.bitstreamDeviceUIDs = []
        rig.engine.update(settings: rig.settings)
        var caps = DeviceCapabilities(sampleRates: [48_000], physicalFormats: [], outputChannels: 6, supportsDoP: false)
        rig.listed.withLock { $0 = [ReceiverSessionTests.output(caps, transport: .usb)] }
        rig.engine.play(PlayableItem(url: file))
        try rig.sync()
        try #require(rig.engine.currentSessionForTesting != nil)
        caps.speakerLabels = ChannelLayouts.standardLabels(channels: 2)
        try rig.plug(ReceiverSessionTests.output(caps, transport: .usb))
        #expect(rig.attempts.withLock { $0.count } == 1)
        caps.speakerLabels = ChannelLayouts.standardLabels(channels: 6)
        try rig.plug(ReceiverSessionTests.output(caps, transport: .usb))
        #expect(rig.attempts.withLock { $0.count } == 2)
    }

    @Test func iamfScanAndGaplessRender() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iamf")
        try fixture().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(SourceInspector.supportedExtensions.contains("iamf"))
        let track = try MetadataReader.read(url: file, artwork: nil)
        #expect(track.codec == "Eclipsa Audio (IAMF) · LPCM")
        #expect(track.title == "Ramp")
        #expect(track.channels == 2)
        #expect(track.sampleRate == 48000)
        #expect(abs(track.duration - 13.0 / 48000) < 1e-10)
        let result = try GoldenRender.render([PlayableItem(url: file), PlayableItem(url: file)], device: GoldenDevices.dac)
        #expect(result.sessions.count == 1)
        let session = try #require(result.sessions.first)
        #expect(session.frames == 26)
        let expected = (3...15).flatMap { [Float($0) / 32768, Float($0 * 2) / 32768] }
        #expect(session.words.map { Float(bitPattern: $0) } == expected + expected)
    }

    /// Opening and seeking read through the player's file access, so a skip or
    /// stop on the engine thread ends a long index or seek. The decoder stays usable.
    @Test func iamfReadsStopWhenCancelled() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iamf")
        try fixture().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(throws: CancellationError.self) {
            try NetworkPlaybackCache.cancellingReads(when: { true }) { _ = try IAMFDecoder(file, output: .stereo, mixID: nil) }
        }
        let decoder = try IAMFDecoder(file, output: .stereo, mixID: nil)
        #expect(throws: CancellationError.self) {
            try NetworkPlaybackCache.cancellingReads(when: { true }) { try decoder.seek(to: 7) }
        }
        try decoder.seek(to: 7)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 64))
        try decoder.decode(into: buffer, length: 64)
        #expect(buffer.frameLength == 6)
        #expect(buffer.floatChannelData?[0][0] == 10.0 / 32768)
    }

    @Test func iamfOutputsAndMixSelection() throws {
        let source = try IAMFProgram(fixture())
        for (system, width) in [(0,2), (1,6), (8,8), (3,10), (9,12), (13,16)] {
            let player = try IAMFRenderer(source, output: system, mixID: 3)
            let audio = try player.read(8192)
            #expect(audio.count == width)
            #expect(audio[0].count == 13)
            let front = try #require(IAMFOutput(rawValue: system)?.permutation.first)
            #expect(audio[front][0] == 3.0 / 32768)
            try player.seek(7)
            #expect(try player.read(20) == audio.map { Array($0.suffix(6)) })
        }
        #expect(throws: IAMFError.self) { try IAMFRenderer(source, output: 0, mixID: 999) }
    }

    // REQ: IAMF-001
    @Test func iamfRenderedSignalIsNeverBitPerfect() {
        let source = SourceFormat(encoding: .pcm, codec: "Eclipsa Audio (IAMF) · LPCM", sampleRate: 48000, bitDepth: 16, channels: 2)
        let plan = FormatPlanner.plan(source: source, device: GoldenDevices.dac.capabilities)
        let link = AppliedFormat(sampleRate: 48000, physicalBitDepth: 24, physicalIsInteger: true,
                                 virtualChannels: 2, exclusive: true, bufferFrames: 512)
        let path = SignalPath(source: source, decoderName: "IAMF", plan: plan, applied: link, deviceName: "DAC", deviceUID: "test",
                              deviceProfile: DeviceProfile(kind: .usbDAC, tag: "USB", canBeBitPerfect: true, symbol: "x"),
                              volume: .hardware, replayGainDB: nil)
        #expect(!path.isBitPerfect)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VESPERTINE_IAMF_TESTS"] != nil))
    func iamfContainerScan() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VESPERTINE_IAMF_TESTS"]))
        for suffix in [".iamf", "_s.mp4", "_f.mp4"] {
            for (number, codec) in [("002", "LPCM"), ("023", "Opus"), ("072", "FLAC"), ("076", "AAC")] {
                let url = directory.appendingPathComponent("test_000" + number + suffix)
                let track = try MetadataReader.read(url: url, artwork: nil)
                #expect(track.codec == "Eclipsa Audio (IAMF) · " + codec)
                #expect(track.channels == 2)
                #expect(track.sampleRate == (number == "002" ? 16000 : 48000))
                #expect(track.duration == (number == "076" ? 0.512 : 0.5))
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VESPERTINE_IAMF_TESTS"] != nil))
    func iamfMovieTags() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VESPERTINE_IAMF_TESTS"]))
        func word(_ value: Int) -> Data {
            var integer = UInt32(value).bigEndian
            return withUnsafeBytes(of: &integer) { Data($0) }
        }
        func box(_ name: String, _ payload: Data) throws -> Data {
            word(payload.count + 8) + (try #require(name.data(using: .isoLatin1))) + payload
        }
        func tag(_ name: String, _ payload: Data, kind: Int = 1) throws -> Data {
            try box(name, box("data", word(kind) + word(0) + payload))
        }
        var entries = try tag("©nam", Data("Two tones".utf8))
        entries += try tag("©ART", Data("Studio".utf8))
        entries += try tag("©alb", Data("Rooms".utf8))
        entries += try tag("©cmt", Data("Take 8".utf8))
        entries += try tag("trkn", Data([0,0,0,2,0,12,0,0]), kind: 0)
        entries += try tag("disk", Data([0,0,0,1,0,3]), kind: 0)
        let user = try box("udta", box("meta", word(0) + box("ilst", entries)))
        for suffix in ["_s.mp4", "_f.mp4"] {
            let source = directory.appendingPathComponent("test_000002" + suffix)
            let handle = try FileHandle(forReadingFrom: source)
            defer { try? handle.close() }
            var data = try #require(try handle.read(upToCount: 65536))
            let header = try #require(data.range(of: Data("moov".utf8))).lowerBound
            try #require(header >= 4)
            let start = header - 4
            let length = data[start..<header].reduce(0) { $0 << 8 | Int($1) }
            try #require(length >= 8 && length <= data.count - start)
            // In these fixtures mdat precedes moov or uses a moof-relative offset.
            data.replaceSubrange(start..<header, with: word(length + user.count))
            data.insert(contentsOf: user, at: start + length)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            try data.write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let track = try MetadataReader.read(url: file, artwork: nil)
            #expect(track.title == "Two tones" && track.artist == "Studio" && track.album == "Rooms")
            #expect(track.comment == "Take 8")
            #expect(track.trackNumber == 2 && track.trackTotal == 12)
            #expect(track.discNumber == 1 && track.discTotal == 3)
        }
    }
}
