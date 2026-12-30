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

extension DolbyEProgrammeTests {
    @Test("A damaged initial preamble cannot silently shorten the programme")
    func missingPreamble() throws {
        let file = try marker(coded: 0, channels: 6)
        defer { try? FileManager.default.removeItem(at: file) }
        var data = try Data(contentsOf: file)
        data[44] ^= 1
        try data.write(to: file)
        #expect(throws: DolbyEError.self) { _ = try SourceOpener.probe(file, decodeDolbyE: true) }
    }
}

extension DolbyEProgrammeTests {
    /// Synthetic 16-bit Dolby E with one nonzero transform coefficient per
    /// segment on one coded channel. Zero CRC placeholders. The expected
    /// destinations come from the native pair order in the bundled decoder.
    private func marker(coded: Int, channels: Int) throws -> URL {
        let file = try fixture(bits: 16, configuration: channels == 6 ? 11 : 0)
        var wav = try Data(contentsOf: file)
        for frame in 0..<5 {
            let base = 44 + frame * 1920 * 4 + 8
            func field(_ bit: Int, _ width: Int, _ value: Int) {
                for i in 0..<width where value & (1 << (width - 1 - i)) != 0 {
                    let sample = (bit + i) / 16
                    let b = 15 - (bit + i) % 16
                    wav[base + sample * 2 + b / 8] |= 1 << (b % 8)
                }
            }
            let programmes = channels == 6 ? 1 : 2
            let sizes = 16 + 116
            field(sizes + 10 * coded, 10, 768)
            let gain = sizes + 10 * channels + 16 + 10 * programmes + 25 * coded + 5
            field(gain, 10, 960)
            field(gain + 10, 10, 960)
            for half in 0...1 {
                let start = (34 + (coded >= channels / 2 ? 1 : 0) + half * 770) * 16
                let lfe = coded == (channels == 6 ? 4 : 5)
                if !lfe { field(start + 2, 3, 7) }
                let snr = start + (lfe ? 2 + 21 * 5 : 5 + 4 + 43 * 5) + 7
                field(snr, 8, 255)
                field(snr + 9, 16, half == 0 ? 0x2000 : 0x1000)
            }
        }
        try wav.write(to: file)
        return file
    }

    @Test("Each coded marker reaches only its own programme and survives a backwards seek", arguments: [6, 8])
    func markers(_ channels: Int) throws {
        for coded in 0..<channels {
            let file = try marker(coded: coded, channels: channels)
            defer { try? FileManager.default.removeItem(at: file) }
            let target = (coded % (channels / 2)) * 2 + coded / (channels / 2)
            for programme in 0..<(channels == 6 ? 1 : 2) {
                let source = try SourceOpener.probe(file, audioStream: programme, decodeDolbyE: true)
                let plan = OutputPlan(mode: .pcm, deviceSampleRate: 48_000, decodedSampleRate: 44_800,
                                      physicalBitDepth: 32, channels: source.format.channels, dsdConvertedToPCM: false, reason: "")
                let decoder = try SourceOpener.decoder(for: source, plan: plan, item: PlayableItem(url: file))
                let pcm = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 8960))
                try decoder.decode(into: pcm)
                try #require(pcm.frameLength == 8960)
                var reference = [[Float]]()
                for c in 0..<(programme == 0 ? 6 : 2) {
                    let samples = UnsafeBufferPointer(start: pcm.floatChannelData![c], count: 8960)
                    let peak = samples.reduce(Float.zero) { max($0, abs($1)) }
                    let active = (programme * 6 + c) == target
                    #expect(active ? (0.48...0.50).contains(peak) : peak == 0)
                    reference.append(Array(samples[3581..<3861]))
                }
                try decoder.seek(to: 3581)
                try decoder.decode(into: pcm, length: 280)
                try #require(pcm.frameLength == 280)
                for c in reference.indices {
                    #expect(reference[c].elementsEqual(UnsafeBufferPointer(start: pcm.floatChannelData![c], count: 280)))
                }
            }
        }
    }
}
