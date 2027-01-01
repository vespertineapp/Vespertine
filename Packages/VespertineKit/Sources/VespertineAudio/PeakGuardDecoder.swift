//
// Vespertine: decoded Dolby peaks above full scale. Dolby Digital, Dolby Digital Plus and AC-4 are played at full range, as
// mastered: no dialogue normalization and no dynamic range compression (FFmpeg's `target_level` stays 0 and `drc_scale` 0, and
// macOS's decoder applies neither). Their float output can pass full scale where a master is that loud (an AC-4 5.1.4 programme
// with a dialnorm of -19 reaches 1.37), and a DAC, or the conversion to its integer format, clips there.
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Every sample within full scale comes out exactly as decoded. A channel that would pass it is turned down just before, over
// 1.5 ms of look-ahead, so the peak arrives at full scale, and let back up over 200 ms (`RenderLimiter`, as Fill the room and
// the speaker-group fold use). `limitedFrames` counts the frames changed, for the signal path. ReplayGain is applied later:
// a song it turns down has that much more room, one it turns up that much less.
//
// A decoder that can compare its two mixes (JOC or TrueHD) gets `SceneGuardDecoder`, which compares as it does: the level matching
// compares the mixes as decoded, before the guard, and the guard acts on what is heard. A mix chosen during ordinary playback
// continues from a second decoder started near the playhead (`SceneMixDecoding.continuation`). Through the guard, that one
// starts a little earlier and runs a limiter of its own up to the frame, so from there it hands out this guard's samples bit
// for bit and counts the frames turned down once.
//

import AVFAudio
import Foundation
import SFBAudioEngine

/// A decoder that can turn down peaks that would pass full scale, and counts the frames it turned down.
protocol PeakLimitReporting: AnyObject {
    var limitedFrames: Int { get }
}

class PeakGuardDecoder: NSObject, PCMDecoding, PeakLimitReporting, ConcealingDecoder, SceneRecoveryReporting {
    let inner: PCMDecoding
    private let gain: Float
    private var limiter: RenderLimiter
    /// Interleaved frames out of the limiter that weren't handed out yet, from `readyAt` (in frames).
    private var ready: [Float] = []
    private var readyAt = 0
    private var interleaved: [Float] = []
    private var ended = false
    private let chunk: AVAudioPCMBuffer
    private(set) var position: AVAudioFramePosition = 0
    /// Frames turned down before this song's last seek, plus the limiter's since.
    private var limitedBefore = 0
    var limitedFrames: Int { limitedBefore + limiter.limitedFrames }
    /// The inner decoder's frame the limiter started at (0 or the last seek). Its gain is a sum over a ring in an order set
    /// from there, so a limiter started elsewhere can differ in the last bit of a float.
    private var limiterStart: Int64
    /// The frames out turned down since `limiterStart`, as runs, for the last minute decoded (from `runsFrom` on).
    private var runs: [Range<Int64>] = []
    private var runsFrom: Int64

    var processingFormat: AVAudioFormat { inner.processingFormat }
    var sourceFormat: AVAudioFormat { inner.sourceFormat }
    var inputSource: InputSource { inner.inputSource }
    var isOpen: Bool { inner.isOpen }
    var length: AVAudioFramePosition { inner.length }
    var decodingIsLossless: Bool { inner.decodingIsLossless }
    var supportsSeeking: Bool { inner.supportsSeeking }
    var properties: [AudioDecodingPropertiesKey: Any] { inner.properties }
    var concealedFrames: Int { (inner as? ConcealingDecoder)?.concealedFrames ?? 0 }
    var handoffs: SceneHandoffs { (inner as? SceneRecoveryReporting)?.handoffs ?? SceneHandoffs() }

    /// Guard lossy Dolby PCM by codec. A TrueHD bed is lossless, but its
    /// object renderer can scale that bed for comparison, recovery and seeks.
    static let codecs: Set<String> = ["Dolby Digital", "Dolby Digital Plus", DolbyAtmos.codecName, DolbyAC4.channelCodec, DolbyAC4.objectCodec, DolbyAC4.directCodec]

    static func guards(codec: String, encoding: SourceFormat.Encoding, mode: OutputPlan.Mode, rendersTrueHD: Bool = false) -> Bool {
        mode == .pcm && (rendersTrueHD || (encoding == .lossy && codecs.contains(codec)))
    }

    /// `decoder` guarded, when its output is planar float (every Dolby decoder here); otherwise as it is. One that can compare
    /// its mixes stays one that can (`SceneGuardDecoder`); any other is never made to look as if it could.
    static func wrap(_ decoder: PCMDecoding, gain: Float) -> PCMDecoding {
        let format = decoder.processingFormat
        guard format.commonFormat == .pcmFormatFloat32, !format.isInterleaved, format.channelCount > 0 else { return decoder }
        if let scene = decoder as? SceneMixDecoding { return SceneGuardDecoder(scene: scene, gain: gain) }
        return PeakGuardDecoder(decoder, gain: gain)
    }

    /// `gain`: what is applied to every channel after this (ReplayGain), 1 for none.
    init(_ inner: PCMDecoding, gain: Float) {
        self.inner = inner
        self.gain = gain.isFinite && gain > 0 ? gain : 1
        let format = inner.processingFormat
        limiter = Self.limiter(format, gain: self.gain)
        chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        position = inner.position
        limiterStart = inner.position
        runsFrom = inner.position
    }

    private static func limiter(_ format: AVAudioFormat, gain: Float) -> RenderLimiter {
        let channels = Int(format.channelCount)
        var limiter = RenderLimiter(channels: channels, sampleRate: format.sampleRate, thresholds: [Float](repeating: 1 / gain, count: channels))
        limiter.recordsRuns = true
        return limiter
    }

    private func keepRuns() {
        for run in limiter.takeRuns() {
            let at = limiterStart + Int64(run.lowerBound)
            let end = limiterStart + Int64(run.upperBound)
            if let last = runs.last, last.upperBound == at { runs[runs.count - 1] = last.lowerBound..<end } else { runs.append(at..<end) }
        }
        // Only the last minute is ever asked about: a continuation starts at most a ring ahead of the playhead.
        let keep = position - Int64(processingFormat.sampleRate * 60)
        if runs.count > 256, let drop = runs.firstIndex(where: { $0.upperBound > keep }), drop > 0 {
            runsFrom = max(runsFrom, runs[drop - 1].upperBound)
            runs.removeFirst(drop)
        }
    }

    /// Frames turned down before `frame`, nil where that is no longer known.
    private func limited(before frame: Int64) -> Int? {
        guard frame >= runsFrom else { return nil }
        var after = 0
        for run in runs.reversed() {
            if run.upperBound <= frame { break }
            after += Int(run.upperBound - max(run.lowerBound, frame))
        }
        return limitedFrames - after
    }

    /// Where a limiter must start for its samples from `frame` on to be this one's bit for bit: at the same ring phase as this
    /// one, before `frame` by its look-ahead where this one was idle just before (nothing turned down), otherwise from the
    /// last such frame or by the whole release (200 ms) and the look-ahead, whichever is later; never before `limiterStart`.
    private func warmStart(for frame: Int64) -> Int64 {
        let look = Int64(limiter.look), from = limiterStart
        func phase(_ x: Int64) -> Int64 { from + (x - from) / look * look }
        let whole = Int64((0.202 * processingFormat.sampleRate).rounded(.up)) + 4 * look + 16
        if frame - whole <= from { return from }
        // A frame turned down at input i shows as frame i - look out: no run in [q - 3·look - 2, q - look) means that
        // nothing was asked to turn down in the 2·look + 2 frames before q, so this limiter is at rest there, as a fresh one is.
        var q = frame
        while q - 3 * look - 2 >= max(from + look, runsFrom), frame - q < whole, q <= position {
            let window = (q - 3 * look - 2)..<(q - look)
            guard let hit = runs.last(where: { $0.overlaps(window) }) else { return phase(q - look) }
            q = hit.lowerBound + look
        }
        return phase(frame - whole)
    }

    /// A continuation of `scene` (this guard's inner decoder) at `frame`, guarded as this one: from `frame` on its samples are
    /// this guard's, and it counts the frames turned down before `frame` as this one did. nil where there is none.
    fileprivate func continued(_ scene: SceneMixDecoding, at frame: Int64) throws -> SceneMixDecoding? {
        guard frame >= position - Int64(processingFormat.sampleRate * 50), let before = limited(before: frame) else { return nil }
        let start = warmStart(for: frame)
        guard let inner = try scene.continuation(at: start) else { return nil }
        guard inner.position == start else { try? inner.close(); return nil }
        let fresh = SceneGuardDecoder(scene: inner, gain: gain)
        let scratch = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: 4096)!
        while fresh.position < frame {
            try fresh.decode(into: scratch, length: AVAudioFrameCount(min(4096, frame - fresh.position)))
            guard scratch.frameLength > 0 else { try? fresh.close(); return nil }
        }
        guard let counted = fresh.limited(before: frame) else { try? fresh.close(); return nil }
        fresh.limitedBefore += before - counted
        return fresh
    }

    func open() throws { try inner.open() }
    func close() throws { try inner.close() }

    func seek(to frame: AVAudioFramePosition) throws {
        try inner.seek(to: frame)
        limitedBefore = limitedFrames
        limiter = Self.limiter(inner.processingFormat, gain: gain)
        ready.removeAll(keepingCapacity: true)
        readyAt = 0
        ended = false
        position = inner.position
        limiterStart = inner.position
        runs.removeAll()
        runsFrom = inner.position
    }

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DTSError.decoding }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length want: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        let channels = Int(processingFormat.channelCount)
        guard let planes = buffer.floatChannelData, Int(buffer.format.channelCount) == channels, !buffer.format.isInterleaved else {
            throw DTSError.decoding
        }
        let wanted = Int(min(want, buffer.frameCapacity))
        guard wanted > 0 else { return }
        // Decode until the limiter has handed out enough, or the decoder has ended and the limiter is emptied. Only as much as is
        // asked for: the inner decoder stays the look-ahead ahead, so a mix chosen on it is heard as soon as without the guard.
        while ready.count / channels - readyAt < wanted, !ended {
            let short = wanted - (ready.count / channels - readyAt)
            try inner.decode(into: chunk, length: AVAudioFrameCount(min(Int(chunk.frameCapacity), short)))
            let n = Int(chunk.frameLength)
            if n == 0 {
                ended = true
                limiter.finish(into: &ready)
                keepRuns()
                break
            }
            if interleaved.count < n * channels { interleaved = [Float](repeating: 0, count: n * channels) }
            let source = chunk.floatChannelData!
            for c in 0..<channels {
                let plane = source[c]
                for i in 0..<n { interleaved[i * channels + c] = plane[i] }
            }
            interleaved.withUnsafeMutableBufferPointer { limiter.process($0.baseAddress!, frames: n, into: &ready) }
            keepRuns()
        }
        let n = min(wanted, ready.count / channels - readyAt)
        guard n > 0 else { return }
        for c in 0..<channels {
            let plane = planes[c]
            for i in 0..<n { plane[i] = ready[(readyAt + i) * channels + c] }
        }
        readyAt += n
        // Keep the backlog small: drop what was handed out once it's most of the array.
        if readyAt * channels > 65_536 {
            ready.removeFirst(readyAt * channels)
            readyAt = 0
        }
        buffer.frameLength = AVAudioFrameCount(n)
        position += AVAudioFramePosition(n)
    }
}

/// The guard around a decoder that can compare its two mixes: it compares as that decoder does (the same comparison, so the
/// same choice and level matching), and its continuation is guarded too.
final class SceneGuardDecoder: PeakGuardDecoder, SceneMixDecoding {
    private let scene: SceneMixDecoding

    init(scene: SceneMixDecoding, gain: Float) {
        self.scene = scene
        super.init(scene, gain: gain)
    }

    var canCompare: Bool { scene.canCompare }
    var catchingUp: Bool { scene.catchingUp }
    var comparison: SceneComparison { scene.comparison }
    func continuation(at frame: Int64) throws -> SceneMixDecoding? { try continued(scene, at: frame) }
}
