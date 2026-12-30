// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import Testing
@testable import VespertineAudio

/// Generated header with all channel sizes zero. This exercises the actual
/// decoder and sample clock but contains no encoded programme audio.
@Suite("Dolby E programme selection", .serialized)
struct DolbyEProgrammeTests {
    private func fixture(bits: Int, configuration: Int = 11, error: Bool = false,
                         words: Int = 3648, pair: Int = 0, badAt: Int? = nil) throws -> URL {
        let channels = pair + 2
        let file = try DolbyETests.wave(bits: bits, channels: channels, pair: pair, bursts: false)
        var wav = try Data(contentsOf: file)
        let bytes = bits == 16 ? 2 : 3
        if words == 3640 {
            wav.append(Data(repeating: 0, count: 400 * channels * bytes))
            for i in 0..<4 {
                wav[4 + i] = UInt8(truncatingIfNeeded: (wav.count - 8) >> (8 * i))
                wav[40 + i] = UInt8(truncatingIfNeeded: (wav.count - 44) >> (8 * i))
            }
        }
        func word(_ sample: Int, _ value: Int) {
            let index = 44 + ((sample / 2) * channels + pair + sample % 2) * bytes
            for i in 0..<bytes { wav[index + i] = UInt8(truncatingIfNeeded: value >> (8 * (i + 3 - bytes))) }
        }
        let (pa, pb, pc) = DolbyETests.preamble(bits: bits, dataType: error ? 0x9c : 0x1c)
        let sync = bits == 16 ? 0x078e00 : bits == 20 ? 0x0788e0 : 0x07888e
        // Revision, metadata size in words, programme configuration, current and original rate.
        let header = (UInt64(32) << 14) | (UInt64(configuration) << 8) | (words == 3640 ? 0x22 : 0x33)
        for frame in 0..<5 {
            let n = frame * (words == 3640 ? 4000 : 3840)
            word(n, Int(pa))
            word(n + 1, Int(pb))
            word(n + 2, Int(pc))
            word(n + 3, (words * bits) << (24 - bits))
            word(n + 4, frame == badAt ? 0 : sync)
            word(n + 5, Int(header >> (28 - bits)) << (24 - bits))
            word(n + 6, Int(header << (bits - 4)))
        }
        try wav.write(to: file)
        return file
    }

    @Test("Opt-in only, five bursts, native clock and exact seek", arguments: [16, 20, 24], [24, 25])
    func clock(_ bits: Int, _ fps: Int) throws {
        let rate = Double(fps * 1792)
        let file = try fixture(bits: bits, words: fps == 24 ? 3640 : 3648, pair: bits == 24 ? 2 : 0)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(!EngineSettings().dolbyE)
        #expect(throws: SourceOpenerError.self) { _ = try SourceOpener.probe(file) }
        let source = try SourceOpener.probe(file, decodeDolbyE: true)
        #expect(source.format.channels == 6 && source.format.sampleRate == rate)
        #expect(source.format.codec == "Dolby E")
        #expect(source.format.channelLabels == ImmersiveLayout.surround714.roles.map(\.channelLabel).enumerated()
            .filter { [0, 1, 2, 3, 6, 7].contains($0.offset) }.map(\.element))
        let plan = OutputPlan(mode: .pcm, deviceSampleRate: 48_000, decodedSampleRate: rate,
                              physicalBitDepth: 32, channels: 6, dsdConvertedToPCM: false, reason: "")
        let decoder = try SourceOpener.decoder(for: source, plan: plan, item: PlayableItem(url: file))
        #expect(decoder.length == 8960)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 10_000))
        for start: Int64 in [0, 1791, 1793, 8959, 8960, 400] {
            try decoder.seek(to: start)
            try decoder.decode(into: pcm)
            try #require(Int64(pcm.frameLength) == 8960 - start)
            #expect(decoder.position == 8960)
            for c in 0..<6 {
                let samples = UnsafeBufferPointer(start: pcm.floatChannelData![c], count: Int(pcm.frameLength))
                #expect(samples.allSatisfy { $0 == 0 })
            }
        }
    }

    @Test("Select the main 5.1 programme or the stereo pair explicitly")
    func programme() throws {
        let file = try fixture(bits: 16, configuration: 0)
        defer { try? FileManager.default.removeItem(at: file) }
        let main = try SourceOpener.probe(file, decodeDolbyE: true)
        #expect(main.format.channels == 6)
        #expect(try SourceOpener.probe(file, audioStream: 1, decodeDolbyE: true).format.channels == 2)
        #expect(throws: (any Error).self) { _ = try SourceOpener.probe(file, audioStream: 2, decodeDolbyE: true) }
    }

    @Test("Malformed bursts, unsupported configurations and random payloads never become PCM")
    func refusal() throws {
        for file in try [fixture(bits: 16, error: true), fixture(bits: 20, words: 3666),
                         fixture(bits: 24, configuration: 63), fixture(bits: 16, badAt: 2),
                         DolbyETests.wave(bits: 24), DolbyETests.wave(bits: 20), DolbyETests.wave(bits: 16)] {
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                _ = try SourceOpener.probe(file, decodeDolbyE: true)
                Issue.record("Carrier accepted")
            } catch {
                #expect(error.localizedDescription.contains("Dolby E"))
            }
        }
    }
}

extension DolbyEProgrammeTests {
    @Test("A lone truncated burst cannot fall through to PCM")
    func truncated() throws {
        let file = try fixture(bits: 16)
        defer { try? FileManager.default.removeItem(at: file) }
        let original = try Data(contentsOf: file)
        for frames in [3, 33, 80, 1825] {
            var truncated = Data(original.prefix(44 + 4 * frames))
            for i in 0..<4 {
                truncated[4 + i] = UInt8(truncatingIfNeeded: (truncated.count - 8) >> (8 * i))
                truncated[40 + i] = UInt8(truncatingIfNeeded: (frames * 4) >> (8 * i))
            }
            try truncated.write(to: file)
            #expect(throws: (any Error).self) { _ = try SourceOpener.probe(file) }
            #expect(throws: (any Error).self) { _ = try SourceOpener.probe(file, decodeDolbyE: true) }
        }
    }
}
