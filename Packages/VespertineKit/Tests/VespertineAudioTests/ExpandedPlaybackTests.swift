// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import SFBAudioEngine
import Testing
import VespertineTestSupport
@testable import VespertineAudio

@Suite("Disc audio, AC-4 and receiver output")
struct ExpandedPlaybackTests {
    @Test("DVD-Audio timestamps restart inside a mix. Each clock gets an independent seek range.")
    func dvdClock() {
        var bytes = [UInt8](repeating: 0, count: 4096)
        bytes.replaceSubrange(0..<12, with: "DVDAUDIO-ATS".utf8)
        bytes[2049] = 1
        bytes[2055] = 127
        bytes[2063] = 16
        let title = 2064
        bytes[title + 2] = 3
        bytes[title + 3] = 3
        bytes[title + 11] = 16
        bytes[title + 13] = 76
        for i in 0..<3 {
            bytes[title + 16 + 20*i] = i == 2 ? 0x40 : 0
            bytes[title + 20 + 20*i] = UInt8(i + 1)
            bytes[title + 76 + 12*i + 7] = UInt8(i * 10)
            bytes[title + 76 + 12*i + 11] = UInt8(i * 10 + 9)
        }
        #expect(DVDVideoVolume.linearTitles(bytes, sectors: 30) == [0...19, 20...29])
        #expect(DVDVideoVolume.linearTitles(bytes, sectors: 29) == nil)
        bytes[title + 13] = 180
        #expect(DVDVideoVolume.linearTitles(bytes, sectors: 30) == nil)
    }

    @Test("MLP in a DVD-Audio ISO crosses AOB boundaries without dropping samples")
    func dvdAudio() throws {
        let raw = ContainerFormatTests.fixture("mlp-stereo.aob")
        let bytes = try Data(contentsOf: raw)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("Audio.iso")
        let files = ["ATS_01_1.AOB": Array(bytes.prefix(16384)), "ATS_01_2.AOB": Array(bytes.dropFirst(16384))]
        for fs in [DVDFixture.FileSystems.udf, .iso9660] {
            try Data(DVDFixture.image([:], audioTS: files, fileSystems: fs)).write(to: image)
            let titles = SourceInspector.dvdAudioTitles(image)
            let title = try #require(titles.first)
            #expect(titles.count == 1 && title.format.channels == 2 && title.format.sampleRate == 96_000)
            #expect(title.format.bitDepth == 24 && title.duration > 0)
            let ref = DVDStreamRef(location: title.ref.location(path: image.path, track: 1))
            #expect(ref == title.ref)
            let item = PlayableItem(url: image, dvd: ref)
            let source = try SourceOpener.pcmDecoder(for: image, item: item)
            let original = try SourceOpener.pcmDecoder(for: raw)
            func read(_ pcm: PCMDecoding) throws -> [Float] {
                let b = try #require(AVAudioPCMBuffer(pcmFormat: pcm.processingFormat, frameCapacity: 4096))
                var samples: [Float] = []
                repeat {
                    try pcm.decode(into: b)
                    samples += UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))
                } while b.frameLength > 0
                return samples
            }
            let reference = try read(original)
            #expect(reference.count > 20000)
            #expect(try read(source) == reference)
            try source.seek(to: 12345)
            #expect(try read(source) == Array(reference.dropFirst(12345)))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VESPERTINE_DVDA_ISO"] != nil))
    func privateDVDImage() throws {
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VESPERTINE_DVDA_ISO"]!)
        let titles = SourceInspector.dvdAudioTitles(url)
        try #require(!titles.isEmpty)
        for title in titles {
            let decoder = try SourceOpener.pcmDecoder(for: url, item: PlayableItem(url: url, dvd: title.ref))
            let b = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 8192))
            try decoder.decode(into: b)
            print("MLP title", title.ref.titleSet, title.format.channels, title.format.sampleRate, title.duration, b.frameLength)
            #expect(b.frameLength == 8192)
        }
    }

    @Test("Blu-ray LPCM retains its clock, precision and channel order across a seek")
    func bluray() throws {
        let name = "bluray-lpcm.m2ts"
        let decoded = try ContainerFormatTests.decode(name)
        #expect(decoded.format.sampleRate == 96_000)
        #expect(decoded.format.bitDepth == 24)
        #expect(decoded.format.encoding == .pcm)
        #expect(decoded.format.channels == 2)
        let pcm = try SourceOpener.pcmDecoder(for: ContainerFormatTests.fixture(name))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: pcm.processingFormat, frameCapacity: 1024))
        try pcm.seek(to: 3071)
        try pcm.decode(into: buffer)
        #expect(buffer.frameLength == 1024)
        for (c, frequency) in [500.0, 1500.0].enumerated() {
            let expected = decoded.audio[c]
            #expect(ContainerFormatTests.power(expected[...], frequency, rate: 96_000) >
                    100 * ContainerFormatTests.power(expected[...], 2000 - frequency, rate: 96_000))
            #expect(Array(UnsafeBufferPointer(start: buffer.floatChannelData![c], count: 1024)) == Array(expected[3071..<4095]))
        }
    }

    @Test("The selected transport stream goes to the receiver byte-for-byte", arguments: [0, 1])
    func receiver(index: Int) throws {
        let url = ContainerFormatTests.fixture("dolby-streams.ts")
        let streams = SourceInspector.audioStreams(in: url)
        #expect(streams.map(\.codec) == ["Dolby Digital", "Dolby Digital Plus"])
        let item = PlayableItem(url: url, audioStream: index)
        let source = try SourceOpener.probe(url, audioStream: index)
        let rate: Double = index == 0 ? 48_000 : 192_000
        let plan = OutputPlan(mode: .bitstream, deviceSampleRate: rate, decodedSampleRate: rate, physicalBitDepth: 16,
                              channels: 2, dsdConvertedToPCM: false, reason: "")
        let pcm = try SourceOpener.decoder(for: source, plan: plan, item: item)
        #expect(pcm.processingFormat.sampleRate == rate)
        let file = index == 0 ? "dolby-digital-tones.ac3" : "dolby-digital-plus-tones.ec3"
        let original = try #require(Bundle.module.url(forResource: file, withExtension: nil, subdirectory: "Fixtures"))
        let reference = try BitstreamDecoder.open(url: original)
        func words(_ decoder: PCMDecoding) throws -> [Int16] {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 8192))
            try decoder.decode(into: buffer)
            return Array(UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength) * 2))
        }
        #expect(try words(pcm) == words(reference))
        try pcm.seek(to: 0)
        try reference.seek(to: 0)
        #expect(try words(pcm) == words(reference))
        #expect((pcm as? BitstreamDecoder)?.concealedFrames == 0)
    }

    @Test("RealAudio with constant packet timestamps rewinds to the first packet after measuring duration")
    func realAudio() throws {
        let url = ContainerFormatTests.fixture("unclocked.ra")
        let decoder = try SourceOpener.pcmDecoder(for: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 16_384))
        try decoder.decode(into: buffer)
        #expect(decoder.length == 9760 && buffer.frameLength == 9760)
        try decoder.seek(to: 4880)
        try decoder.decode(into: buffer)
        #expect(buffer.frameLength == 4880)
    }

    @Test("Compressed formats cannot acquire a lossless badge from their container")
    func labels() {
        for codec in ["wmav2", "wmapro", "mp2float", "pcm_alaw", "pcm_mulaw", "atrac3p", "aac_latm"] {
            let d = FFmpegDecoder.describe(codec: codec, profile: "", bits: 24)
            #expect(!d.lossless && d.bits == nil)
        }
        for codec in ["pcm_dvd", "pcm_bluray", "wmalossless", "als", "ralf"] {
            let d = FFmpegDecoder.describe(codec: codec, profile: "", bits: 24)
            #expect(d.lossless && d.bits == 24)
        }
        #expect(BitstreamFormat(codec: DolbyAC4.channelCodec) == nil)
    }

    // Private listening material stays out of version control. Exercise actual decoder lifetime,
    // full playback, finite levels, seek/restart and EOF when a local corpus is available.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VESPERTINE_AC4_DIR"] != nil))
    func channelPCM() async throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VESPERTINE_AC4_DIR"]!)
        let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { UndecodedFormat.undecodable(at: $0) == .ac4 }
        try #require(!urls.isEmpty)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, url) in urls.enumerated() {
                if index >= 4 { try await group.next() }
                group.addTask { try Self.verify(url) }
            }
            try await group.waitForAll()
        }
    }

    private static func verify(_ url: URL) throws {
        let source = try SourceOpener.probe(url)
        #expect(source.format.codec == DolbyAC4.channelCodec && source.format.encoding == .lossy && source.format.bitDepth == nil)
        let pcm = try SourceOpener.pcmDecoder(for: url)
        let channels = Int(pcm.processingFormat.channelCount)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: pcm.processingFormat, frameCapacity: 8192))
        var peak: Float = 0
        var total: Int64 = 0
        let window = 4096
        var check = [[Float]](repeating: [], count: channels)
        let target = pcm.length / 2
        while true {
            try pcm.decode(into: buffer)
            if buffer.frameLength == 0 { break }
            let n = Int(buffer.frameLength)
            for c in 0..<channels {
                let data = buffer.floatChannelData![c]
                for i in 0..<n {
                    peak = max(peak, abs(data[i]))
                    let at = total + Int64(i)
                    if at >= target, at < target + Int64(window) { check[c].append(data[i]) }
                }
            }
            total += Int64(n)
        }
        #expect(total == pcm.length)
        #expect(peak > 0 && peak.isFinite)
        try #require(check.allSatisfy { $0.count == window })
        try pcm.seek(to: target)
        var after = [[Float]](repeating: [], count: channels)
        while after[0].count < window {
            try pcm.decode(into: buffer, length: AVAudioFrameCount(window - after[0].count))
            try #require(buffer.frameLength > 0)
            for c in 0..<channels {
                after[c].append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength)))
            }
        }
        // A-SPX regenerates the band above its crossover with a noise table and tone phases that carry on from frame to
        // frame and reset only on a configuration change (ETSI TS 103 190-1 5.7.6.4.3), not at an I-frame. A decode
        // started at another sync frame therefore has other noise samples there, at the same energy, however long the
        // preroll. Below the crossover the output is deterministic: compare samples there and energy above it.
        var low: Float = 0
        var energy: Double = 0
        for c in 0..<channels {
            let (straight, seeked) = (Self.lowPass(check[c]), Self.lowPass(after[c]))
            let edge = Self.taps
            for i in edge..<(window - edge) { low = max(low, abs(straight[i] - seeked[i])) }
            func high(_ x: [Float], _ l: [Float]) -> Double { zip(x, l).reduce(0) { $0 + Double(($1.0 - $1.1) * ($1.0 - $1.1)) } / Double(window) }
            let (a, b) = (high(check[c], straight), high(after[c], seeked))
            if a > 1e-10 || b > 1e-10 { energy = max(energy, abs(10 * log10(max(b, 1e-20) / max(a, 1e-20)))) }
        }
        print("AC4 \(url.lastPathComponent): \(total) frames, peak \(peak), seek: below 4 kHz \(low), above it \(energy) dB")
        #expect(low < 1e-5)
        #expect(energy < 0.5)
    }

    static let taps = 191

    /// 4 kHz low-pass at 48 kHz: a Blackman-windowed sinc, about 75 dB down by 6 kHz.
    static func lowPass(_ x: [Float]) -> [Float] {
        let half = taps / 2
        var h = (0..<taps).map { i -> Double in
            let n = Double(i - half), w = 0.42 - 0.5 * cos(2 * .pi * Double(i) / Double(taps - 1)) + 0.08 * cos(4 * .pi * Double(i) / Double(taps - 1))
            return (n == 0 ? 1 : sin(2 * .pi * 4000 / 48000 * n) / (2 * .pi * 4000 / 48000 * n)) * w
        }
        let sum = h.reduce(0, +)
        h = h.map { $0 / sum }
        return x.indices.map { i in
            var acc = 0.0
            for k in 0..<taps where i + k - half >= 0 && i + k - half < x.count { acc += h[k] * Double(x[i + k - half]) }
            return Float(acc)
        }
    }
}
