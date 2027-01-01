// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import Testing
@testable import VespertineAudio

struct CarrierScreenTests {
    @Test func checkOncePerFileRevision() throws {
        let url = TrueHDPackingTests.temporary("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1]).write(to: url)
        var scans = 0
        func check() throws {
            _ = try PCMCarrier.checked(url, stream: nil) { scans += 1; return (nil, nil) }
        }
        try check()
        try check()
        #expect(scans == 1)
        try Data([2]).write(to: url, options: .atomic)
        try check()
        #expect(scans == 2)
    }

    @Test func burstsInsideLosslessFLAC() throws {
        // Two 1,536-frame stereo blocks. Each starts with F872 4E1F 0001 0000, followed by zeros.
        let flac = try #require(Bundle.module.url(forResource: "iec61937", withExtension: "flac", subdirectory: "Fixtures"))
        #expect(!SourceInspector.allowsOriginal(flac))
        #expect(throws: DTSError.self) { _ = try SourceOpener.probe(flac) }
    }

    @Test(arguments: ["aiff", "aifc", "caf"])
    func containerDoesNotDecideSafety(_ ext: String) throws {
        let url = TrueHDPackingTests.temporary(ext)
        defer { try? FileManager.default.removeItem(at: url) }
        func write(_ encoded: Bool) throws {
            let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true))
            var settings = format.settings
            settings[AVLinearPCMIsBigEndianKey] = ext == "aiff"
            let file = try AVAudioFile(forWriting: url, settings: settings)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 3072))
            buffer.frameLength = 3072
            let planes = try #require(buffer.floatChannelData)
            for c in 0...1 { planes[c].initialize(repeating: 0, count: 3072) }
            if encoded {
                for i in [0, 1536] {
                    planes[0][i] = -1934.0 / 32768
                    planes[1][i] = 0x4e1f / 32768.0
                    planes[0][i + 1] = 1.0 / 32768
                }
            }
            try file.write(from: buffer)
        }
        try write(false)
        #expect(SourceInspector.allowsOriginal(url))
        try write(true)
        #expect(!SourceInspector.allowsOriginal(url))
        #expect(throws: DTSError.self) { _ = try SourceOpener.probe(url) }
    }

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

    @Test(arguments: [AVAudioCommonFormat.pcmFormatInt32, .pcmFormatFloat32, .pcmFormatFloat64])
    func wideWords(_ type: AVAudioCommonFormat) throws {
        let url = TrueHDPackingTests.temporary("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let words = try IEC61937.burst(type: IEC61937.typeAC3, payload: [11, 119], lengthInBytes: false, period: 1536)
        func write(_ encoded: Bool) throws {
            let format = try #require(AVAudioFormat(commonFormat: type, sampleRate: 48_000, channels: 2, interleaved: true))
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 3072))
            buffer.frameLength = 3072
            let planes = try #require(buffer.floatChannelData)
            for i in 0..<3072 {
                for c in 0...1 { planes[c][i] = encoded ? Float(words[(2 * i + c) % words.count]) / 32768 : 0.125 }
            }
            try file.write(from: buffer)
        }
        try write(false)
        #expect(try SourceOpener.probe(url).format.channels == 2)
        try write(true)
        #expect(throws: DTSError.self) { _ = try SourceOpener.probe(url) }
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

    @Test(arguments: [48_000, 528_000, 32_767])
    func quietLeadIn(_ offset: Int) throws {
        let url = TrueHDPackingTests.temporary("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        var channels = [[Int32]](repeating: .init(repeating: 0, count: offset + 16_386), count: 2)
        if offset == 48_000 { channels[0][0] = 1 }
        if offset == 32_767 {
            for i in 0..<7 { channels[0][i] = 1 }
            for i in 2..<8 { channels[1][offset + i] = 1 }
        }
        for i in [offset, offset + 16_384] {
            channels[0][i] = -1934
            channels[1][i] = 0x4e1f
            channels[0][i + 1] = 17
        }
        try GoldenFixtures.writeWAV(ints: channels, bits: 16, rate: 48_000, to: url)
        #expect(throws: DTSError.self) { _ = try SourceOpener.probe(url) }
    }

    @Test func finiteWindowAfterOnset() throws {
        let url = TrueHDPackingTests.temporary("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        var channels = [[Int32]](repeating: .init(repeating: 0, count: 20_000), count: 2)
        for i in 0..<8 { channels[0][i] = 1 }
        for i in [16_386, 16_386 + 1536] {
            channels[0][i] = -1934
            channels[1][i] = 0x4e1f
            channels[0][i + 1] = 1
        }
        try GoldenFixtures.writeWAV(ints: channels, bits: 16, rate: 48_000, to: url)
        #expect(try SourceOpener.probe(url).format.channels == 2)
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
        if offset == 24_000 {
            let silent = [Int32](repeating: 0, count: channels[0].count)
            try GoldenFixtures.writeWAV(ints: [silent, silent] + channels.map { $0.map { $0 << 8 } }, bits: 24, rate: 48_000, to: url)
            #expect(throws: DTSError.self) { _ = try SourceOpener.probe(url) }
        }
    }
}
