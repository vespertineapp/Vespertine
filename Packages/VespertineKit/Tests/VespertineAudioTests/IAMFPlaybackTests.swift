// SPDX-License-Identifier: GPL-3.0-or-later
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

}
