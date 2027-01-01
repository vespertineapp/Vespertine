// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VespertineAudio

struct CarrierScreenTests {
    @Test func ordinarySamples() {
        var rng = SplitMix(seed: 487)
        for index in 0..<1002 {
            var samples = [[Int32]](repeating: .init(repeating: 0, count: 2048), count: 2)
            for c in 0...1 {
                let frequency = 0.005 + 0.45 * rng.unit()
                for i in samples[c].indices {
                    let noise = rng.unit() * 2 - 1
                    let wave = sin(frequency * Double(i))
                    let value = index == 0 ? noise : index == 1 ? (wave < 0 ? -1.0 : 1.0) : 0.7 * wave + 0.3 * noise
                    samples[c][i] = Int32(max(-32768, min(32767, Int(value * 32768)))) << 8
                }
            }
            #expect(PCMCarrier.burst(samples) == nil)
            #expect(DTSDecoder.streamStart(samples) == nil)
            #expect(DolbyECarrier.find(samples) == nil)
        }
    }

    @Test func wideCapture() {
        var samples = [[Int32]](repeating: .init(repeating: 0, count: 4096), count: 8)
        for i in [0, 3840] {
            samples[0][i] = -1934 << 8
            samples[1][i] = 0x4e1f << 8
            samples[2][i] = 22 << 8
        }
        #expect(PCMCarrier.burst(samples) == "Dolby TrueHD")
    }

    @Test func exactRepeat() {
        var samples = [[Int32]](repeating: .init(repeating: 0, count: 16_384), count: 2)
        func put(_ i: Int, _ type: Int32) {
            samples[0][i] = -1934 << 8
            samples[1][i] = 0x4e1f << 8
            samples[0][i + 1] = type << 8
        }
        for (type, period) in [(1, 1536), (11, 512), (12, 1024), (13, 2048), (21, 6144), (22, 15360)] {
            put(0, Int32(type))
            put(period - 1, Int32(type))
            #expect(PCMCarrier.burst(samples) == nil)
            put(period, 31)
            #expect(PCMCarrier.burst(samples) == nil)
            put(period, Int32(type))
            #expect(PCMCarrier.burst(samples) != nil)
            samples = [[Int32]](repeating: .init(repeating: 0, count: 16_384), count: 2)
        }
    }

    @Test(arguments: [0, 8191, 24_000, 320_000])
    func leader(_ offset: Int) throws {
        let url = TrueHDPackingTests.temporary("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        var channels = [[Int32]](repeating: .init(repeating: 0, count: offset + 3072), count: 2)
        for i in [offset, offset + 1536] {
            channels[0][i] = -1934
            channels[1][i] = 0x4e1f
            channels[0][i + 1] = 1
            channels[1][i + 1] = 12_288
        }
        try GoldenFixtures.writeWAV(ints: channels, bits: 16, rate: 48_000, to: url)
        do {
            _ = try SourceOpener.probe(url)
            Issue.record("IEC bursts reached PCM")
        } catch DTSError.unsupported(let reason) {
            #expect(reason.contains("IEC 61937"))
        }
        channels[0][offset + 1] = 28
        try GoldenFixtures.writeWAV(ints: channels, bits: 16, rate: 48_000, to: url)
        do {
            _ = try SourceOpener.probe(url, decodeDolbyE: false)
            Issue.record("Dolby E reached PCM")
        } catch SourceOpenerError.undecodable(.dolbyE, _) {}
        let raw = try Data(contentsOf: #require(Bundle.module.url(forResource: "core-51.dts", withExtension: nil, subdirectory: "Fixtures/Formats")))
        for i in 0..<6 {
            for j in 0..<512 {
                let p = i * 1024 + j * 2
                channels[j % 2][offset + i * 512 + j / 2] = Int32(Int16(bitPattern: UInt16(raw[p]) << 8 | UInt16(raw[p + 1])))
            }
        }
        try GoldenFixtures.writeWAV(ints: channels, bits: 16, rate: 48_000, to: url)
        #expect(try SourceOpener.probe(url).format.codec == "DTS")
    }
}
