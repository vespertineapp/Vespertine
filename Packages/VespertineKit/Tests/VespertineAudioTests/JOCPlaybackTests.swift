// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("E-AC-3 JOC speaker rendering")
struct JOCPlaybackTests {
    let url = Bundle.module.url(forResource: "joc-714.ec3", withExtension: nil, subdirectory: "Fixtures/Formats")!

    @Test("Centre, top front left, top back right, rear left, side right and bass retain their own destinations", arguments: [ImmersiveLayout.surround714, .surround916])
    func speakers(layout: ImmersiveLayout) throws {
        try verify(url, layout: layout, destinations: [[2], [8], [11], [4], [7], [3]])
    }

    @Test("Wides and top middles play independently on 9.1.6 and split across neighbours on 7.1.4",
          arguments: [ImmersiveLayout.surround714, .surround916])
    func wides(layout: ImmersiveLayout) throws {
        let wide = try #require(Bundle.module.url(forResource: "joc-916.ec3", withExtension: nil, subdirectory: "Fixtures/Formats"))
        let targets = layout.wide ? [[12], [13], [14], [15], [9], [10]] : [[0, 6], [1, 7], [8, 10], [9, 11], [9], [10]]
        try verify(wide, layout: layout, destinations: targets)
    }

    private func verify(_ url: URL, layout: ImmersiveLayout, destinations: [[Int]]) throws {
        let channels = layout.roles.count
        let source = try SourceOpener.probe(url, sceneLayout: layout)
        try #require(source.format.codec == DolbyAtmos.codecName)
        #expect(source.format.channelLabels == layout.roles.map(\.channelLabel))
        #expect(!source.matchesScene(layout.wide ? .surround714 : .surround916, estimateIMS: false))
        let plan = OutputPlan(mode: .pcm, deviceSampleRate: 48_000, decodedSampleRate: 48_000,
                              physicalBitDepth: 32, channels: channels, dsdConvertedToPCM: false, reason: "")
        #expect(source.decoderName.contains("OpenJOC"))
        let decoder = try SourceOpener.decoder(for: source, plan: plan, item: PlayableItem(url: url))
        try #require(decoder.processingFormat.channelCount == channels)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 997))
        var samples = [[Float]](repeating: [], count: channels)
        repeat {
            try decoder.decode(into: buffer)
            for c in 0..<channels {
                samples[c] += UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength))
            }
        } while buffer.frameLength > 0
        try #require(samples.allSatisfy { $0.count == 25 * 1536 && $0.allSatisfy(\.isFinite) })
        for (i, targets) in destinations.enumerated() {
            let start = i * 6144 + 2048
            for c in 0..<channels {
                let energy = samples[c][start..<(start + 2048)].reduce(Float.zero) { $0 + $1 * $1 }
                #expect(targets.contains(c) ? energy > 1 : energy < 0.1)
            }
            try decoder.seek(to: Int64(start))
            try decoder.decode(into: buffer)
            for c in 0..<channels {
                #expect(samples[c][start..<(start + 997)].elementsEqual(UnsafeBufferPointer(start: buffer.floatChannelData![c], count: 997)))
            }
        }
        try decoder.seek(to: decoder.length)
        try decoder.decode(into: buffer)
        #expect(buffer.frameLength == 0)
    }

    @Test("Original E-AC-3 reaches the receiver without local rendering")
    func receiver() throws {
        let source = try SourceOpener.probe(url)
        let device = TrueHDOutputTests.receiver(nil)
        let plan = FormatPlanner.plan(source: source.format, device: device, bitstream: true)
        try #require(plan.mode == .bitstream)
        let carrier = try SourceOpener.decoder(for: source, plan: plan, item: PlayableItem(url: url))
        let b = try #require(AVAudioPCMBuffer(pcmFormat: carrier.processingFormat, frameCapacity: 6144))
        let data = [UInt8](try Data(contentsOf: url))
        for offset in stride(from: 0, to: data.count, by: 4096) {
            try carrier.decode(into: b)
            try #require(b.frameLength == 6144)
            let words = b.int16ChannelData![0]
            #expect(words[2] == 21 && words[3] == 4096)
            let matches = (0..<2048).allSatisfy { i in
                let hi = UInt16(data[offset + i * 2])
                let lo = UInt16(data[offset + i * 2 + 1])
                return UInt16(bitPattern: words[4 + i]) == (hi << 8 | lo)
            }
            #expect(matches)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VESPERTINE_JOC_FILE"] != nil))
    func localFile() throws {
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VESPERTINE_JOC_FILE"]!)
        let pcm = try SourceOpener.pcmDecoder(for: url)
        try #require(pcm is JOCDecoder)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: pcm.processingFormat, frameCapacity: 4096))
        let midpoint = pcm.length / 8192 * 4096
        var reference: [[Float]] = []
        var peaks = [Float](repeating: 0, count: 12)
        repeat {
            let start = pcm.position
            try pcm.decode(into: buffer)
            for c in 0..<12 {
                let plane = UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength))
                if start == midpoint { reference.append(Array(plane)) }
                for x in plane { peaks[c] = max(peaks[c], abs(x)) }
            }
        } while buffer.frameLength > 0
        #expect(pcm.position == pcm.length)
        try #require(reference.count == 12)
        try pcm.seek(to: midpoint)
        try pcm.decode(into: buffer)
        var delta: Float = 0
        for c in 0..<12 {
            try #require(reference[c].count == Int(buffer.frameLength))
            for i in reference[c].indices { delta = max(delta, abs(reference[c][i] - buffer.floatChannelData![c][i])) }
        }
        print("JOC rendered \(pcm.length) frames, peaks \(peaks), seek delta \(delta)")
        #expect(delta < 0.0001)
    }
}
