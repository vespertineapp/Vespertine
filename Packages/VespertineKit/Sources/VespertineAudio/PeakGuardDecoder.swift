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

import AVFAudio
import Foundation
import SFBAudioEngine

/// A decoder that can turn down peaks that would pass full scale, and counts the frames it turned down.
protocol PeakLimitReporting: AnyObject {
    var limitedFrames: Int { get }
}

final class PeakGuardDecoder: NSObject, PCMDecoding, PeakLimitReporting, ConcealingDecoder, SceneRecoveryReporting {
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

    /// Codecs whose decode here can pass full scale: Dolby's lossy ones. TrueHD is lossless integer PCM and can't; other
    /// lossy codecs are left as they have always played.
    static let codecs: Set<String> = ["Dolby Digital", "Dolby Digital Plus", DolbyAtmos.codecName, DolbyAC4.channelCodec, DolbyAC4.objectCodec]

    static func guards(codec: String, encoding: SourceFormat.Encoding, mode: OutputPlan.Mode) -> Bool {
        mode == .pcm && encoding == .lossy && codecs.contains(codec)
    }

    /// `decoder` guarded, when its output is planar float (every Dolby decoder here); otherwise as it is.
    static func wrap(_ decoder: PCMDecoding, gain: Float) -> PCMDecoding {
        let format = decoder.processingFormat
        guard format.commonFormat == .pcmFormatFloat32, !format.isInterleaved, format.channelCount > 0 else { return decoder }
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
    }

    private static func limiter(_ format: AVAudioFormat, gain: Float) -> RenderLimiter {
        let channels = Int(format.channelCount)
        return RenderLimiter(channels: channels, sampleRate: format.sampleRate, thresholds: [Float](repeating: 1 / gain, count: channels))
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
        // Decode until the limiter has handed out enough, or the decoder has ended and the limiter is emptied.
        while ready.count / channels - readyAt < wanted, !ended {
            try inner.decode(into: chunk, length: chunk.frameCapacity)
            let n = Int(chunk.frameLength)
            if n == 0 {
                ended = true
                limiter.finish(into: &ready)
                break
            }
            if interleaved.count < n * channels { interleaved = [Float](repeating: 0, count: n * channels) }
            let source = chunk.floatChannelData!
            for c in 0..<channels {
                let plane = source[c]
                for i in 0..<n { interleaved[i * channels + c] = plane[i] }
            }
            interleaved.withUnsafeMutableBufferPointer { limiter.process($0.baseAddress!, frames: n, into: &ready) }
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
