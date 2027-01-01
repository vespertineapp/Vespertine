//
// Vespertine: the peak guard around a decoder that can compare its two mixes. Opened for playback, a JOC song is guarded and still
// offers the comparison; a decoder that can't compare is not made to look as if it could. A mix chosen during ordinary playback
// starts a second decoder near the playhead: through the guard, its samples from there are the uninterrupted guard's own, bit for
// bit, also while peaks past full scale are being turned down, and the frames turned down are counted once.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import Foundation
import SFBAudioEngine
import Testing
@testable import VespertineAudio

/// Planar float frames held in memory that can compare (as a JOC decoder can), handed out in chunks of at most 1,536. Its
/// continuation is a second one at the frame asked for; `asked` records those frames.
private final class SceneMemoryDecoder: NSObject, SceneMixDecoding {
    let planes: [[Float]]
    let processingFormat: AVAudioFormat
    let comparison = SceneComparison(layout: .surround714)
    let asked: Locked<[Int64]>
    private(set) var position: AVAudioFramePosition = 0
    var canCompare: Bool { true }
    var catchingUp = false
    var length: AVAudioFramePosition { AVAudioFramePosition(planes[0].count) }
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { InputSource(data: Data()) }
    var isOpen: Bool { true }
    var decodingIsLossless: Bool { false }
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }

    init(_ planes: [[Float]], asked: Locked<[Int64]> = Locked([])) {
        self.planes = planes
        self.asked = asked
        processingFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: AVAudioChannelCount(planes.count))!
    }
    func open() throws {}
    func close() throws {}
    func seek(to frame: AVAudioFramePosition) throws { position = min(max(frame, 0), length) }
    func continuation(at frame: Int64) throws -> SceneMixDecoding? {
        asked.withLock { $0.append(frame) }
        let copy = SceneMemoryDecoder(planes, asked: asked)
        try copy.seek(to: frame)
        return copy
    }
    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        try decode(into: pcm, length: pcm.frameCapacity)
    }
    func decode(into buffer: AVAudioPCMBuffer, length want: AVAudioFrameCount) throws {
        let left: AVAudioFramePosition = length - position
        let n = Int(min(AVAudioFramePosition(min(want, buffer.frameCapacity)), left, 1536))
        for c in planes.indices { for i in 0..<n { buffer.floatChannelData![c][i] = planes[c][Int(position) + i] } }
        buffer.frameLength = AVAudioFrameCount(n)
        position += AVAudioFramePosition(n)
    }
}

@Suite("The peak guard keeps the comparison")
struct PeakGuardSceneTests {
    /// Two channels of a quiet noise, with bursts of a 1 kHz tone peaking at 1.37 in channel 0 every 24,000 frames from 5,000:
    /// 2,400 frames of peaks, the limiter's 200 ms release, and some quiet before the next.
    static func peaks(frames: Int = 192_000) -> [[Float]] {
        let starts: [Int] = Array(stride(from: 5_000, to: frames, by: 24_000))
        return PeakGuardTests.signal(frames: frames, overs: starts, peak: 1.37)
    }

    /// Reads `decoder` up to `frame` (or its end) in chunks of 1,000.
    static func read(_ decoder: PCMDecoding, to frame: Int) throws {
        let buffer = AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 1_000)!
        while decoder.position < AVAudioFramePosition(frame) {
            let left: AVAudioFramePosition = AVAudioFramePosition(frame) - decoder.position
            try decoder.decode(into: buffer, length: AVAudioFrameCount(min(1_000, left)))
            if buffer.frameLength == 0 { break }
        }
    }

    @Test("The guard follows seek leads and limits scaled scene peaks after a seek")
    func lead() throws {
        let inner = SceneMemoryDecoder(Self.peaks())
        let scene = try #require(PeakGuardDecoder.wrap(inner, gain: 1) as? SceneMixDecoding)
        try scene.seek(to: 4500)
        inner.catchingUp = true
        #expect(scene.catchingUp)
        let samples = try PeakGuardTests.readAll(scene)
        #expect(samples[0].count == inner.planes[0].count - 4500)
        #expect(samples[0].map(abs).max()! <= 1)
        #expect((scene as? PeakLimitReporting)?.limitedFrames ?? 0 > 0)
        inner.catchingUp = false
        #expect(!scene.catchingUp)
    }

    @Test("TrueHD guards the local render and leaves the lossless bed alone", .enabled(if: TrueHDScene.available))
    func trueHD() throws {
        let url = try #require(TrueHDScene.url)
        for render in [false, true] {
            let source = try SourceOpener.probe(url, renderTrueHDObjects: render)
            let plan = OutputPlan(mode: .pcm, deviceSampleRate: 48_000, decodedSampleRate: 48_000,
                                  physicalBitDepth: 32, channels: source.format.channels, dsdConvertedToPCM: false, reason: "")
            let decoder = try SourceOpener.decoder(for: source, plan: plan, item: PlayableItem(url: url))
            defer { try? decoder.close() }
            #expect((decoder is PeakLimitReporting) == render)
            #expect((decoder is SceneMixDecoding) == render)
        }
    }

    @Test("A JOC song opened for playback is guarded and still offers the comparison")
    func opened() throws {
        let url = try #require(Bundle.module.url(forResource: "joc-714.ec3", withExtension: nil, subdirectory: "Fixtures/Formats"))
        let probed = try SourceOpener.probe(url)
        let rate: Double = probed.format.sampleRate
        let plan = OutputPlan(mode: .pcm, deviceSampleRate: rate, decodedSampleRate: rate,
                              physicalBitDepth: 32, channels: probed.format.channels, dsdConvertedToPCM: false, reason: "")
        let decoder: PCMDecoding = try SourceOpener.decoder(for: probed, plan: plan, item: PlayableItem(url: url))
        defer { try? decoder.close() }
        #expect(decoder is PeakLimitReporting)
        let scene: SceneMixDecoding? = decoder as? SceneMixDecoding
        #expect(scene?.canCompare == true)
        // A guarded decoder that can't compare doesn't claim to.
        let plain: PCMDecoding = PeakGuardDecoder.wrap(SceneMemoryDecoder(Self.peaks()).asPlain, gain: 1)
        #expect(plain is PeakLimitReporting)
        #expect(!(plain is SceneMixDecoding))
    }

    @Test("A continuation through the guard is the uninterrupted guard's output bit for bit, peaks or none, and counts once")
    func continuation() throws {
        let planes = Self.peaks()
        let total = planes[0].count
        // ReplayGain above 1: the guard turns down below full scale, so most bursts are limited.
        for gain: Float in [1, 1.6] {
            let straight = PeakGuardDecoder.wrap(SceneMemoryDecoder(planes), gain: gain)
            let whole: [[Float]] = try PeakGuardTests.readAll(straight)
            let limited: Int = (straight as? PeakLimitReporting)?.limitedFrames ?? -1
            #expect(limited > 10_000, "gain \(gain): \(limited)")
            // Before, at and after a burst's peak, in its release, between bursts, and near the start.
            for cut in [40, 4_990, 5_000, 5_600, 8_100, 13_000, 17_050, 20_000, 28_990, 29_000, 60_001, 101_234] {
                let guarded = PeakGuardDecoder.wrap(SceneMemoryDecoder(planes), gain: gain)
                // The running guard has decoded well past the cut, as the engine's whole ring is.
                try Self.read(guarded, to: cut + 30_000)
                let scene = try #require(guarded as? SceneMixDecoding)
                let fresh = try #require(try scene.continuation(at: Int64(cut)))
                #expect(fresh.position == AVAudioFramePosition(cut))
                #expect(fresh is PeakLimitReporting)
                let rest: [[Float]] = try PeakGuardTests.readAll(fresh, chunk: 777)
                for c in 0..<2 {
                    let expected = Array(whole[c][cut...])
                    let same: Bool = rest[c] == expected
                    #expect(same, "gain \(gain), cut \(cut), channel \(c)")
                }
                let counted: Int = (fresh as? PeakLimitReporting)?.limitedFrames ?? -1
                #expect(counted == limited, "gain \(gain), cut \(cut)")
            }
        }
        #expect(total == 192_000)
    }

    @Test("After a seek the continuation matches the guard that seeked, and a quiet cut costs no decode before it")
    func afterSeek() throws {
        let planes = Self.peaks()
        let asked = Locked<[Int64]>([])
        for seekTo in [30_001, 77_777] {
            let straight = PeakGuardDecoder.wrap(SceneMemoryDecoder(planes), gain: 1.6)
            try straight.seek(to: AVAudioFramePosition(seekTo))
            let whole: [[Float]] = try PeakGuardTests.readAll(straight)
            let limited: Int = (straight as? PeakLimitReporting)?.limitedFrames ?? -1
            for offset in [10, 1_234, 20_000, 33_333] {
                let cut = seekTo + offset
                let guarded = PeakGuardDecoder.wrap(SceneMemoryDecoder(planes, asked: asked), gain: 1.6)
                try guarded.seek(to: AVAudioFramePosition(seekTo))
                try Self.read(guarded, to: cut + 20_000)
                let scene = try #require(guarded as? SceneMixDecoding)
                let fresh = try #require(try scene.continuation(at: Int64(cut)))
                let rest: [[Float]] = try PeakGuardTests.readAll(fresh, chunk: 999)
                for c in 0..<2 {
                    let same: Bool = rest[c] == Array(whole[c][offset...])
                    #expect(same, "seek \(seekTo), cut \(cut), channel \(c)")
                }
                let counted: Int = (fresh as? PeakLimitReporting)?.limitedFrames ?? -1
                #expect(counted == limited, "seek \(seekTo), cut \(cut)")
            }
        }
        // Within full scale throughout: the continuation starts only the look-ahead before the cut.
        asked.withLock { $0.removeAll() }
        let quiet: [[Float]] = PeakGuardTests.signal(frames: 96_000)
        let guarded = PeakGuardDecoder.wrap(SceneMemoryDecoder(quiet, asked: asked), gain: 1)
        try Self.read(guarded, to: 80_000)
        let scene = try #require(guarded as? SceneMixDecoding)
        let fresh = try #require(try scene.continuation(at: 50_000))
        let start: Int64 = try #require(asked.withLock { $0.last })
        #expect(start < 50_000 && start >= 50_000 - 200, "\(start)")
        let rest: [[Float]] = try PeakGuardTests.readAll(fresh)
        #expect(rest[0] == Array(quiet[0][50_000...]))
    }
}

private extension SceneMixDecoding {
    /// The same decoder seen as one that can't compare.
    var asPlain: PCMDecoding { PlainView(self) }
}

/// Hides that the decoder it wraps can compare.
private final class PlainView: NSObject, PCMDecoding {
    let inner: PCMDecoding
    init(_ inner: PCMDecoding) { self.inner = inner }
    var processingFormat: AVAudioFormat { inner.processingFormat }
    var position: AVAudioFramePosition { inner.position }
    var length: AVAudioFramePosition { inner.length }
    var sourceFormat: AVAudioFormat { inner.sourceFormat }
    var inputSource: InputSource { inner.inputSource }
    var isOpen: Bool { inner.isOpen }
    var decodingIsLossless: Bool { inner.decodingIsLossless }
    var supportsSeeking: Bool { inner.supportsSeeking }
    var properties: [AudioDecodingPropertiesKey: Any] { inner.properties }
    func open() throws { try inner.open() }
    func close() throws { try inner.close() }
    func seek(to frame: AVAudioFramePosition) throws { try inner.seek(to: frame) }
    func decode(into buffer: AVAudioBuffer) throws { try inner.decode(into: buffer) }
    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws { try inner.decode(into: buffer, length: length) }
}
