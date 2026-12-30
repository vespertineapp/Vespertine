// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("TrueHD presentation 3", .enabled(if: TrueHDScene.available, "Set VESPERTINE_TRUEHD_SCENE (scripts/fetch-truehd-scene.sh)"))
struct TrueHDObjectTests {
    let url = TrueHDScene.url!

    @Test("A synthetic moving scene reaches 7.1.4 with sample-accurate timing")
    func scene() throws {
        let source = try SourceOpener.probe(url)
        try #require(source.format.codec == "Dolby Atmos (TrueHD)")
        try #require(source.decoderName.contains("oadec"))
        #expect(source.format.channelLabels?.count == 12)
        #expect(!source.exactAsIntegers)
        let decoder = try SourceOpener.pcmDecoder(for: url)
        try #require(decoder is TrueHDObjectDecoder)
        let b = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 997))
        var samples = [[Float]](repeating: [], count: 12)
        repeat {
            try decoder.decode(into: b)
            for c in 0..<12 {
                samples[c] += UnsafeBufferPointer(start: b.floatChannelData![c], count: Int(b.frameLength))
            }
        } while b.frameLength > 0
        try #require(samples.allSatisfy { $0.count == 96_000 && $0.allSatisfy(\.isFinite) })
        // Measure the authored tones independently over a whole number of cycles.
        func energy(_ hz: Double, _ start: Int) -> [Double] {
            (0..<12).map { c in
                var x = 0.0, y = 0.0
                for i in 0..<6_000 {
                    let phase = 2 * Double.pi * hz * Double(i) / 48_000
                    let sample = Double(samples[c][start + i])
                    x += sample * cos(phase)
                    y += sample * sin(phase)
                }
                return x * x + y * y
            }
        }
        for (hz, speakers) in [(440.0, [0]), (660, [1]), (880, [8, 9, 10, 11]), (1760, [4, 5])] {
            let e = energy(hz, 5_000)
            let sum = e.reduce(0, +)
            try #require(sum > 1)
            for c in speakers { #expect(abs(e[c] / sum - 1 / Double(speakers.count)) < 0.02) }
        }
        var last = -1.0
        for start in [5_000, 27_300, 45_700, 68_500, 87_300] {
            let e = energy(1320, start)
            let right = e[1] + e[5] + e[7] + e[9] + e[11]
            let left = e[0] + e[4] + e[6] + e[8] + e[10]
            let fraction = right / (left + right)
            #expect(fraction > last)
            last = fraction
        }
        #expect(last > 0.8)
        for event in [72_000, 24_000, 48_000] {
            #expect(abs(samples[2][event]) > 0.09)
            let start = event - 137
            try decoder.seek(to: Int64(start))
            try decoder.decode(into: b)
            try #require(b.frameLength == 997)
            for c in 0..<12 {
                #expect(samples[c][start..<(start + 997)].elementsEqual(UnsafeBufferPointer(start: b.floatChannelData![c], count: 997)))
            }
        }
    }

    @Test("A seek beyond the preroll recovers the moving scene across major syncs")
    func longSeek() throws {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".thd")
        defer { try? FileManager.default.removeItem(at: copy) }
        let scene = try Data(contentsOf: url)
        var joined = Data()
        for _ in 0..<4 { joined.append(scene) }
        try joined.write(to: copy)
        let decoder = try SourceOpener.pcmDecoder(for: copy)
        try #require(decoder is TrueHDObjectDecoder)
        let b = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 997))
        let target: Int64 = 3 * 96_000 + 24_000 - 123
        while decoder.position < target {
            let wanted = AVAudioFrameCount(min(997, target - decoder.position))
            try decoder.decode(into: b, length: wanted)
            try #require(b.frameLength == wanted)
        }
        try decoder.decode(into: b)
        try #require(b.frameLength == 997)
        let reference = (0..<12).map { Array(UnsafeBufferPointer(start: b.floatChannelData![$0], count: 997)) }
        try decoder.seek(to: target)
        try decoder.decode(into: b)
        try #require(b.frameLength == 997)
        for c in 0..<12 {
            #expect(reference[c].elementsEqual(UnsafeBufferPointer(start: b.floatChannelData![c], count: 997)))
        }
    }

    @Test("The visualizer can request the bed and an eligible receiver gets original MAT")
    func original() throws {
        let bed = try SourceOpener.pcmDecoder(for: url, renderDolbyObjects: false)
        #expect(bed is FFmpegDecoder)
        let source = try SourceOpener.probe(url)
        let receiver = TrueHDOutputTests.receiver([TrueHDOutputTests.mat(768_000, channels: 2)])
        let plan = FormatPlanner.plan(source: source.format, device: receiver, bitstream: true)
        try #require(plan.mode == .bitstream)
        let out = try SourceOpener.decoder(for: source, plan: plan, item: PlayableItem(url: url))
        #expect(out is TrueHDBitstreamDecoder)
        let b = try #require(AVAudioPCMBuffer(pcmFormat: out.processingFormat, frameCapacity: 15_360))
        try out.decode(into: b)
        try #require(b.frameLength == 15_360)
        #expect(b.int16ChannelData![0][2] == 0x16)
    }
}
