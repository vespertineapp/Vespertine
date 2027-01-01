//
// Vespertine: Dolby's lossy decoders give samples past full scale where a master is that loud (no dialnorm, no DRC: full range,
// as mastered). These hold that such a peak never reaches the DAC above full scale, that every sample within full scale comes
// out exactly as decoded, that seeking gives what a straight decode gives, and that the guard distinguishes a rendered scene from a lossless bed.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import Foundation
import SFBAudioEngine
import Testing
@testable import VespertineAudio

/// Planar float frames held in memory, handed out in chunks of at most `chunk`.
private final class MemoryDecoder: NSObject, PCMDecoding {
    let planes: [[Float]]
    let chunk: Int
    let processingFormat: AVAudioFormat
    private(set) var position: AVAudioFramePosition = 0
    var length: AVAudioFramePosition { AVAudioFramePosition(planes[0].count) }
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { InputSource(data: Data()) }
    var isOpen: Bool { true }
    var decodingIsLossless: Bool { false }
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }

    init(_ planes: [[Float]], chunk: Int = 1536) {
        self.planes = planes
        self.chunk = chunk
        processingFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: AVAudioChannelCount(planes.count))!
    }
    func open() throws {}
    func close() throws {}
    func seek(to frame: AVAudioFramePosition) throws { position = min(max(frame, 0), length) }
    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        try decode(into: pcm, length: pcm.frameCapacity)
    }
    func decode(into buffer: AVAudioPCMBuffer, length want: AVAudioFrameCount) throws {
        let n = Int(min(AVAudioFramePosition(min(want, buffer.frameCapacity)), length - position, AVAudioFramePosition(chunk)))
        for c in planes.indices { for i in 0..<n { buffer.floatChannelData![c][i] = planes[c][Int(position) + i] } }
        buffer.frameLength = AVAudioFrameCount(n)
        position += AVAudioFramePosition(n)
    }
}

@Suite("Dolby peaks above full scale")
struct PeakGuardTests {
    /// Two channels of a quiet noise; `overs` puts a burst of a 1 kHz tone peaking at `peak` into channel 0 at each start frame.
    static func signal(frames: Int = 96_000, overs: [Int] = [], peak: Float = 1.37) -> [[Float]] {
        var g = SystemRandomNumberGenerator()
        var planes = (0..<2).map { _ in (0..<frames).map { _ in Float.random(in: -0.6...0.6, using: &g) } }
        for start in overs {
            for i in 0..<min(2_400, frames - start) { planes[0][start + i] = peak * Float(sin(2 * Double.pi * 1_000 * Double(i) / 48_000)) }
        }
        return planes
    }

    static func readAll(_ decoder: PCMDecoding, chunk: AVAudioFrameCount = 1000) throws -> [[Float]] {
        let channels = Int(decoder.processingFormat.channelCount)
        var out = [[Float]](repeating: [], count: channels)
        let buffer = AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: chunk)!
        while true {
            try decoder.decode(into: buffer, length: chunk)
            if buffer.frameLength == 0 { break }
            for c in 0..<channels { out[c] += UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength)) }
        }
        return out
    }

    @Test("Samples within full scale come out bit for bit, every frame and no more")
    func untouched() throws {
        let input = Self.signal()
        let guarded = PeakGuardDecoder(MemoryDecoder(input), gain: 1)
        let output = try Self.readAll(guarded)
        #expect(output == input)
        #expect(guarded.limitedFrames == 0)
        #expect(guarded.position == guarded.length)
    }

    @Test("A peak of 1.37 never passes full scale, and the music away from it is untouched")
    func overs() throws {
        let overs = [10_000, 50_000]
        let input = Self.signal(overs: overs)
        let guarded = PeakGuardDecoder(MemoryDecoder(input), gain: 1)
        let output = try Self.readAll(guarded)
        #expect(output[0].count == input[0].count)
        #expect(output.flatMap { $0 }.map(abs).max()! <= 1)
        #expect(guarded.limitedFrames > 0)
        // Before the look-ahead of the first burst, and after the release of the last, every sample is the decoder's.
        #expect(Array(output[0][0..<(10_000 - 100)]) == Array(input[0][0..<(10_000 - 100)]))
        let calm = (50_000 + 2_400 + 48_000 / 4)..<input[0].count
        #expect(Array(output[0][calm]) == Array(input[0][calm]))
        // The other channel never passed full scale: untouched throughout.
        #expect(output[1] == input[1])
    }

    @Test("ReplayGain that turns a song down leaves room: a 1.37 peak turned down by 6 dB is not limited")
    func gainAware() throws {
        let input = Self.signal(overs: [10_000])
        let cut = Float(pow(10, -6.0 / 20))
        let guarded = PeakGuardDecoder(MemoryDecoder(input), gain: cut)
        #expect(try Self.readAll(guarded) == input)
        #expect(guarded.limitedFrames == 0)
    }

    @Test("A seek gives what a straight decode gives from there")
    func seek() throws {
        let input = Self.signal(overs: [10_000, 50_000])
        let straight = try Self.readAll(PeakGuardDecoder(MemoryDecoder(input), gain: 1))
        for at in [0, 30_000, 70_000, 95_999] {
            let guarded = PeakGuardDecoder(MemoryDecoder(input), gain: 1)
            try guarded.seek(to: AVAudioFramePosition(at))
            #expect(guarded.position == AVAudioFramePosition(at))
            let rest = try Self.readAll(guarded, chunk: 777)
            // Bit for bit where nothing is limited; while a peak is turned down the limiter's gain is a sum over a ring that a
            // seek starts at another phase, so it may differ in the last bit of a float.
            for c in 0..<2 {
                let other = Array(straight[c][at...])
                #expect(rest[c].count == other.count)
                let differ = zip(rest[c], other).filter { $0 != $1 }.map { abs($0 - $1) }
                #expect(differ.allSatisfy { $0 <= 1e-6 }, "seek to \(at), channel \(c)")
                #expect(c == 1 ? differ.isEmpty : differ.count < 2 * 2_400, "seek to \(at), channel \(c)")
            }
        }
        // Into a burst: still within full scale.
        let guarded = PeakGuardDecoder(MemoryDecoder(input), gain: 1)
        try guarded.seek(to: 10_500)
        #expect(try Self.readAll(guarded).flatMap { $0 }.map(abs).max()! <= 1)
    }

    @Test("Guard local lossy Dolby and rendered TrueHD, never the carrier or lossless bed")
    func which() {
        let atmos = "Dolby Atmos (TrueHD)"
        #expect(PeakGuardDecoder.guards(codec: atmos, encoding: .pcm, mode: .pcm, rendersTrueHD: true))
        #expect(!PeakGuardDecoder.guards(codec: atmos, encoding: .pcm, mode: .pcm))
        #expect(!PeakGuardDecoder.guards(codec: atmos, encoding: .pcm, mode: .bitstream, rendersTrueHD: true))
        for codec in ["Dolby Digital", "Dolby Digital Plus", DolbyAtmos.codecName, DolbyAC4.channelCodec, DolbyAC4.objectCodec] {
            #expect(PeakGuardDecoder.guards(codec: codec, encoding: .lossy, mode: .pcm), "\(codec)")
            #expect(!PeakGuardDecoder.guards(codec: codec, encoding: .lossy, mode: .bitstream), "\(codec)")
        }
        for codec in ["Dolby TrueHD", "Dolby Atmos (TrueHD)", "Eclipsa Audio (IAMF) · Opus", "Eclipsa Audio (IAMF) · FLAC", "AAC", "MP3", "FLAC", "DTS"] {
            #expect(!PeakGuardDecoder.guards(codec: codec, encoding: codec.hasSuffix("FLAC") ? .pcm : .lossy, mode: .pcm), "\(codec)")
        }
    }

    @Test("The signal path says when peaks were turned down, and how long for")
    func signalPath() {
        let source = SourceFormat(encoding: .lossy, codec: DolbyAC4.channelCodec, sampleRate: 48_000, bitDepth: nil, channels: 2)
        let plan = FormatPlanner.plan(source: source, device: DeviceCapabilities(sampleRates: [48_000], physicalFormats: [],
                                                                                 outputChannels: 2, supportsDoP: false))
        let applied = AppliedFormat(sampleRate: 48_000, physicalBitDepth: 32, physicalIsInteger: false, virtualChannels: 2,
                                    exclusive: false, bufferFrames: 512)
        var path = SignalPath(source: source, decoderName: "test", plan: plan, applied: applied, deviceName: "Test", deviceUID: "Test",
                              deviceProfile: DeviceProfile(kind: .usbDAC, tag: "USB", canBeBitPerfect: true, symbol: "x"), volume: .fixed)
        #expect(path.limitedPeaks == nil)
        path.limitedFrames = 4_800
        #expect(path.limitedPeaks == "100 ms")
    }
}
