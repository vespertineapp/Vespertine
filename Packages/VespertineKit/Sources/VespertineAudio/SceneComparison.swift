// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import SFBAudioEngine

/// Selection for a local file with two decoded presentations. Off leaves
/// ordinary playback and its damage handling in charge.
public enum SceneMix: Sendable, Hashable {
    case off, objects, channels
}

protocol SceneMixDecoding: PCMDecoding {
    var canCompare: Bool { get }
    var comparison: SceneComparison { get }
    /// A second decoder of the same file that has decoded up to `frame` with the comparison on, showing objects, and
    /// whose objects from there are this one's samples. nil where that can't be done; this decoder is left as it was.
    func continuation(at frame: Int64) throws -> SceneMixDecoding?
    /// The channel mix plays while the objects catch up after a seek: the queue is kept short, so they are heard soon
    /// after they are back.
    var catchingUp: Bool { get }
}

extension SceneMixDecoding {
    func continuation(at frame: Int64) throws -> SceneMixDecoding? { nil }
    var catchingUp: Bool { false }
}

extension SceneMixDecoding {
    /// Rebuild filter, level and packet history together on a seek.
    func replayMix(to frame: Int64) throws {
        guard let pcm = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: 4096) else { throw DTSError.decoding }
        while position < frame {
            if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            let n = UInt32(min(4096, frame - position))
            try decode(into: pcm, length: n)
            guard pcm.frameLength == n else { throw DTSError.decoding }
        }
    }
}

/// Decode worker only. Queue a single 50 ms pair after latency compensation,
/// so a switch can start at any requested frame, even inside a packet.
final class SceneComparison {
    var mode: SceneMix = .off {
        didSet {
            if mode == .off, oldValue != .off, !active { reset() }
        }
    }
    private let channels: Int
    private let weights: [Double]
    private var objectFilters: [KFilter] = []
    private var mixFilters: [KFilter] = []
    private var scene: [Float] = []
    private var bed: [Float] = []
    private var cursor = 0
    private var phase = 0
    private var gain: Float?
    private var fallbackRamp: (from: Float, elapsed: Int)?
    private var handoff: (frame: Int, gain: Float)?
    var finishingFallback: Bool { handoff != nil && !scene.isEmpty }
    private static let block = 2400
    private static let fade = 240

    init(layout: ImmersiveLayout) {
        channels = layout.roles.count
        weights = layout.roles.map {
            switch $0 {
            case .lfe: 0
            case .sideLeft, .sideRight, .wideLeft, .wideRight: 1.41
            default: 1
            }
        }
    }

    var active: Bool { mode != .off || cursor < scene.count || phase != 0 }

    func reset() {
        scene.removeAll(keepingCapacity: true)
        bed.removeAll(keepingCapacity: true)
        cursor = 0
        phase = 0
        gain = nil
        fallbackRamp = nil
        handoff = nil
    }

    /// Takes on everything `other` has measured and queued (its filters, level, block and fade), keeping this one's choice:
    /// the comparison of a TrueHD render that caught up in the background, handed to the decoder the engine holds.
    func take(_ other: SceneComparison) {
        guard other !== self, other.channels == channels else { return }
        objectFilters = other.objectFilters
        mixFilters = other.mixFilters
        scene = other.scene
        bed = other.bed
        cursor = other.cursor
        phase = other.phase
        gain = other.gain
        fallbackRamp = other.fallbackRamp
        handoff = other.handoff
    }

    func append(_ samples: ArraySlice<Float>, mix: ArraySlice<Float>, fallback: Float? = nil) throws {
        guard !samples.isEmpty, samples.count == mix.count, samples.count.isMultiple(of: channels),
              samples.count <= Self.block * channels - scene.count,
              samples.allSatisfy({ abs($0) <= 64 }), mix.allSatisfy({ abs($0) <= 64 }) else {
            throw DTSError.decoding
        }
        if let fallback {
            guard (0.5...2).contains(fallback) else { throw DTSError.decoding }
            if handoff == nil { handoff = (scene.count / channels, fallback) }
        }
        scene += samples
        bed += mix
    }

    private func prepare() {
        let frames = scene.count / channels
        let clean = handoff?.frame ?? frames
        let prior = gain ?? 1
        var level = prior
        if clean > 0 {
            fallbackRamp = nil
            let x = Self.power(scene, frames: clean, weights: weights, filters: &objectFilters)
            let y = Self.power(bed, frames: clean, weights: weights, filters: &mixFilters)
            // Hold the last match during silence. Ignore LFE for measurement
            // but preserve the balance of all speakers when applying gain.
            if min(x, y) > 1.1725e-7 { level = Float(min(2, max(0.5, sqrt(x / y)))) }
        }
        let start = gain ?? level
        for f in 0..<frames {
            let value: Float
            if let handoff, f >= clean {
                // Recovery already applied its frozen gain. Ease only the
                // difference, even when the overlap straddles two blocks.
                var ramp = fallbackRamp ?? (from: level / handoff.gain, elapsed: 0)
                ramp.elapsed = min(Self.fade, ramp.elapsed + 1)
                value = 1 + (ramp.from - 1) * (1 - Float(ramp.elapsed) / Float(Self.fade))
                fallbackRamp = ramp
            } else {
                let t = min(1, Float(f + 1) / Float(min(Self.fade, clean)))
                value = start + (level - start) * t
            }
            for c in 0..<channels { bed[f * channels + c] *= value }
        }
        gain = handoff?.gain ?? level
    }

    func read(into planes: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int, position: Int64,
              supply: (Int) throws -> Bool) throws -> Int {
        if gain == nil {
            objectFilters = Array(repeating: KFilter(), count: channels)
            mixFilters = objectFilters
            if position == 0 { phase = mode == .channels ? Self.fade : 0 }
        }
        var done = 0
        while done < frames {
            if cursor == scene.count {
                scene.removeAll(keepingCapacity: true)
                bed.removeAll(keepingCapacity: true)
                cursor = 0
                handoff = nil
                let limit = mode == .off ? min(Self.block, frames - done) : Self.block
                while scene.count < limit * channels {
                    let before = scene.count
                    guard try supply(limit - before / channels) else { break }
                    guard scene.count > before else { throw DTSError.decoding }
                }
                if scene.isEmpty { break }
                prepare()
            }
            let target = mode == .channels ? Self.fade : 0
            let n = min(frames - done, (scene.count - cursor) / channels)
            for f in 0..<n {
                if phase != target { phase += phase < target ? 1 : -1 }
                let t = Float(phase) / Float(Self.fade)
                for c in 0..<channels {
                    let i = cursor + c
                    planes[c][done + f] = phase == 0 ? scene[i] : scene[i] * (1 - t) + bed[i] * t
                }
                cursor += channels
            }
            done += n
        }
        if mode == .off, cursor == scene.count, phase == 0 { reset() }
        return done
    }

    // BS.1770 K weighting at the fixed scene clock of 48 kHz. State is
    // continuous across gain blocks, including while the other mix plays.
    private struct KFilter {
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0, z1 = 0.0, z2 = 0.0

        mutating func apply(_ x: Double) -> Double {
            let y = 1.53512485958697 * x - 2.69169618940638 * x1 + 1.19839281085285 * x2
                + 1.69065929318241 * y1 - 0.73248077421585 * y2
            let z = y - 2 * y1 + y2 + 1.99004745483398 * z1 - 0.99007225036621 * z2
            x2 = x1
            x1 = x
            y2 = y1
            y1 = y
            z2 = z1
            z1 = z
            return z
        }
    }

    private static func power(_ samples: [Float], frames: Int, weights: [Double], filters: inout [KFilter]) -> Double {
        var total = 0.0
        for c in weights.indices where weights[c] > 0 {
            var filter = filters[c], sum = 0.0
            for f in 0..<frames {
                let y = filter.apply(Double(samples[f * weights.count + c]))
                sum += y * y
            }
            filters[c] = filter
            total += sum * weights[c]
        }
        return total / Double(frames)
    }
}
