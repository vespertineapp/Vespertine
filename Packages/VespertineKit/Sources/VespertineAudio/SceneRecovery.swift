// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import CVespertineDTS
import Foundation

/// Absolute source frame. A decoder can read far ahead of the audible playhead.
struct SceneHandoffs: Sendable {
    // At most four losses and three returns. Keep each interval because
    // the reader can be several switches ahead of the audible frame.
    fileprivate(set) var losses: [Int64] = []
    fileprivate(set) var returns: [Int64] = []
    var bedStart: Int64? { losses.first }
    var objectStart: Int64? { returns.last }
    var finalBed: Int64? { losses.count > 1 ? losses.last : nil }
    /// After a seek in TrueHD whose objects are rendered here: the stream's own channel mix plays from `catchUpStart` while
    /// the objects are decoded up to it in the background, until `catchUpEnd` (nil: not back yet). Not damage.
    var catchUpStart: Int64?
    var catchUpEnd: Int64?

    /// The channel mix plays while the objects catch up after a seek.
    func catchingUp(at seconds: Double) -> Bool {
        guard let catchUpStart, seconds >= Double(catchUpStart) / 48_000 else { return false }
        return catchUpEnd.map { seconds < Double($0 + 240) / 48_000 } ?? true
    }

    func onBed(at seconds: Double) -> Bool {
        for (index, loss) in losses.enumerated() {
            if seconds < Double(loss) / 48_000 { return false }
            if index >= returns.count || seconds < Double(returns[index] + 240) / 48_000 { return true }
        }
        return false
    }

    func trimmed(by frames: Int64) -> Self {
        guard frames > 0 else { return self }
        return Self(losses: losses.map { max(0, $0 - frames) },
                    returns: returns.map { $0 - frames },
                    catchUpStart: catchUpStart.map { max(0, $0 - frames) },
                    catchUpEnd: catchUpEnd.map { max(0, $0 - frames) })
    }
}

protocol SceneRecoveryReporting {
    var handoffs: SceneHandoffs { get }
}

extension SceneRecoveryReporting {
    var bedStart: Int64? { handoffs.bedStart }
    var objectStart: Int64? { handoffs.objectStart }
}

/// The channel decoder consumes the very same packets as the object renderer.
/// Hold five milliseconds of their common timeline for a crossfade. Keep the
/// extra bed samples too while a renderer (JOC) is waiting for its next packet.
/// All calls are on a decode worker, including the replay performed on seek.
final class SceneRecovery: SceneRecoveryReporting {
    private let decoder: OpaquePointer
    private let layout: ImmersiveLayout
    private let channels: Int
    private var router: BedRouter?
    private var currentMask: UInt64 = 0
    private var source = [Float](repeating: 0, count: 16 * 1536)
    private var bed: [Float] = []
    private var scene: [Float] = []
    private var released: Int64 = 0
    private var sceneEnergy = 0.0
    private var bedEnergy = 0.0
    private var gain: Float = 1
    private var aligned: [Float] = []
    var canCompare: Bool { rendered && currentMask != 0 && concealedFrames == 0 && !onBed }
    /// Channels of the channel mix decoded so far, nil before any.
    var bedChannels: Int? { currentMask == 0 ? nil : currentMask.nonzeroBitCount }
    private(set) var handoffs = SceneHandoffs()
    var onBed: Bool { handoffs.losses.count > handoffs.returns.count }

    // Require 128 ms of complete output before the return point, then
    // verify another 128 ms beyond the reverse fade.
    // Retain a further 240 frames for a possible subsequent failure.
    private static let dwell = 6144
    private static let fade = 240
    private static let window = dwell + 2 * fade
    private static let cooldown: Int64 = 48_000
    private var attempts = 0
    private var confirmed = false
    private var warmFrames = 0
    private var checkedFrames = 0
    private(set) var verifying = false
    /// The latest complete window was too quiet to judge.
    private var metSilence = false
    var waitingForAudio: Bool { verifying && checkedFrames == 0 }
    private var channelFrames: Int64 { released - (handoffs.losses.last ?? released) }

    // The next packet is already enqueued. Use the release cursor so
    // unmatched bed never counts toward a restart. Leave time to warm up.
    var canTry: Bool {
        onBed && !verifying && attempts < 3 && concealedFrames == 0
            && scene.isEmpty && bed.count <= 1536 * channels
            && (attempts == 0 || channelFrames >= Self.cooldown - Int64(Self.dwell))
    }

    /// A fresh recovery that starts at `frame` of the timeline instead of its start (nothing released yet).
    func begin(at frame: Int64) {
        guard released == 0, scene.isEmpty, bed.isEmpty, frame >= 0 else { return }
        released = frame
    }

    func beginVerification(frames: Int) {
        guard canTry, (1...1536).contains(frames) else { return }
        // Charge up front. Only a timeout following a quiet window refunds it.
        attempts += 1
        confirmed = false
        metSilence = false
        verifying = true
        warmFrames = frames
        checkedFrames = 0
    }

    /// Keep the packet pair together through partial reads and container trim.
    func supply(_ comparison: SceneComparison, primary: [Float], cursor: Int, frames: Int) throws -> Bool {
        guard frames > 0, cursor >= 0, cursor <= primary.count / channels - frames else { throw DTSError.decoding }
        let span = (cursor * channels)..<((cursor + frames) * channels)
        // Finish the level block before resuming two separate presentations.
        if canCompare && comparison.finishingFallback { return false }
        if aligned.count == primary.count {
            try comparison.append(primary[span], mix: aligned[span], fallback: onBed ? gain : nil)
        } else {
            try comparison.append(primary[span], mix: primary[span], fallback: onBed ? gain : 1)
        }
        return true
    }

    private(set) var rendered = false
    private(set) var concealedFrames = 0

    /// The level of the objects over the channel mix measured so far, as the channel mix after damage would play at it now
    /// (within half and twice). nil until a tenth of a second has been measured.
    var measuredGain: Float? {
        guard released + Int64(scene.count / channels) >= 4800, sceneEnergy > 1e-7, bedEnergy > 1e-7 else { return nil }
        return Float(max(0.5, min(2, sqrt(sceneEnergy / bedEnergy))))
    }

    init(trueHD: Bool, layout: ImmersiveLayout) throws {
        guard let decoder = nff_bed_open(trueHD) else { throw DTSError.decoding }
        self.decoder = decoder
        self.layout = layout
        channels = layout.roles.count
    }

    deinit { nff_bed_close(decoder) }

    /// Never ask a file decoder to seek past bad packets. That can close the
    /// hole by a packet and play all subsequent samples at the wrong time.
    func enqueue(_ packet: [UInt8], frames: Int, gap: Int = 0) throws {
        guard (0...12_000).contains(gap), (1...1536).contains(frames), packet.count <= 65_536,
              bed.count <= 20_480 * channels else { throw DTSError.decoding }
        if verifying {
            warmFrames += frames
            if warmFrames > 96_000 {
                verifying = false
                // A candidate whose windows were too quiet to judge does not use up an attempt.
                if metSilence { attempts -= 1 }
            }
        }
        var mask: UInt64 = 0
        let valid = !packet.isEmpty && nff_bed_push(decoder, packet, Int32(packet.count), Int32(frames),
                                                    &source, Int32(source.count), &mask)
        let start = bed.count + gap * channels
        bed += repeatElement(0, count: (frames + gap) * channels)
        concealedFrames += gap
        guard valid, mask != 0, mask < (1 << 18) else {
            concealedFrames += frames
            return
        }
        if currentMask != mask {
            let format = DTSDecoder.format(rate: 48_000, channels: mask.nonzeroBitCount, mask: mask)
            guard let labels = format.channelLayout?.channelLabels, labels.count == mask.nonzeroBitCount,
                  let route = BedRouter(source: labels, bed: layout.roles.map(\.channelLabel)), route.dropped == 0
            else { throw DTSError.decoding }
            currentMask = mask
            router = route
        }
        bed.withUnsafeMutableBufferPointer { out in
            router?.route(source, into: out.baseAddress! + start, frames: frames)
        }
        // An absent packet has neither presentation. Interpolate an isolated
        // loss between known neighbours without moving any subsequent sample.
        if gap > 0, gap <= 120, start >= (gap + 1) * channels {
            let before = start - (gap + 1) * channels
            for i in 1...gap {
                let t = Float(i) / Float(gap + 1)
                for c in 0..<channels {
                    bed[before + i * channels + c] = (1 - t) * bed[before + c] + t * bed[start + c]
                }
            }
        }
    }

    /// A lossless renderer can learn the programme before its audio
    /// decoder has reached a usable restart. Release only channel samples.
    func waiting() -> [Float] {
        releaseBed(bed.count)
    }

    private func releaseBed(_ count: Int) -> [Float] {
        aligned.removeAll(keepingCapacity: true)
        var result = Array(bed.prefix(count))
        for i in result.indices { result[i] *= gain }
        bed.removeFirst(count)
        released += Int64(count / channels)
        return result
    }

    private func verify(_ samples: [Float], frames: Int?, restart: Bool, end: Bool) -> [Float] {
        guard verifying, concealedFrames == 0, let frames, (0...4096).contains(frames),
              frames * channels <= samples.count, scene.count + frames * channels <= bed.count,
              // A stalled candidate must yield its queued bed before it can
              // exhaust the packet reader's refill or allocation budget.
              bed.count - scene.count - frames * channels <= 4096 * channels,
              samples.prefix(frames * channels).allSatisfy({ abs($0) <= 64 }),
              !end || scene.count + frames * channels == bed.count else {
            return abandon()
        }
        let retry = attempts > 1
        if scene.isEmpty && (checkedFrames < Self.dwell || !restart || (retry && channelFrames < Self.cooldown)) {
            if end { return abandon() }
            checkedFrames += frames
            return releaseBed(frames * channels)
        }
        scene += samples.prefix(frames * channels)
        guard scene.count >= Self.window * channels else {
            return end ? abandon() : []
        }
        switch level(retry: retry) {
        case .differs: return abandon()
        case .wait(let quiet, let passed):
            let held = scene.count
            metSilence = quiet
            confirmed = passed
            scene.removeAll(keepingCapacity: true)
            return releaseBed(held)
        case .agrees: break
        }
        verifying = false
        handoffs.returns.append(released)
        // Resume measuring on the next ordinary packet. A candidate
        // (including the held tail) never trains its own fallback.
        // Only the object alternative fades back. A listener who selected
        // the channel mix continues to get those channels, without a detour.
        for f in 0..<Self.fade {
            let t = Float(f + 1) / Float(Self.fade)
            for c in 0..<channels {
                let i = f * channels + c
                scene[i] = bed[i] * gain * (1 - t) + scene[i] * t
            }
        }
        return releaseScene(end: end)
    }

    private enum Level {
        case agrees, differs
        case wait(quiet: Bool, passed: Bool)
    }

    // Exclude LFE from the sums but include every slot in the quiet floor.
    // A marginal retry needs two consecutive passes from the same renderer.
    private func level(retry: Bool) -> Level {
        var candidate = 0.0, reference = 0.0
        var cross = 0.0, dx = 0.0, dy = 0.0
        let frames = scene.count / channels
        if retry && !Self.consistent(scene, with: bed, gain: gain, layout: layout) { return .differs }
        for c in 0..<channels where layout.roles[c] != .lfe {
            var lastX = 0.0, lastY = 0.0
            for f in 0..<frames {
                let x = Double(scene[f * channels + c]), y = Double(bed[f * channels + c] * gain)
                candidate += x * x
                reference += y * y
                if retry {
                    cross += x * y
                    if f > 0 {
                        dx += (x - lastX) * (x - lastX)
                        dy += (y - lastY) * (y - lastY)
                    }
                    lastX = x
                    lastY = y
                }
            }
        }
        let floor = 1e-7 * Double(frames * channels)
        if reference <= floor { return candidate <= 10 * floor ? .wait(quiet: true, passed: false) : .differs }
        guard candidate > 0 else { return .differs }
        let gap = abs(10 * log10(candidate / reference))
        guard retry else { return gap <= 1.5 ? .agrees : .differs }
        let correlation = cross / sqrt(candidate * reference)
        let distance = 0.5 * abs(sqrt(dx / candidate) - sqrt(dy / reference))
        if gap > 3 || correlation < -0.5 || distance > 0.25 { return .differs }
        if gap > 1.5 || candidate <= floor { return .wait(quiet: false, passed: false) }
        let weak = min(candidate, reference) <= 10 * floor || gap > 1 || correlation < 0.5 || distance > 0.1
        return weak && !confirmed ? .wait(quiet: false, passed: true) : .agrees
    }

    /// Compare one millisecond at a time so a short burst or reversal
    /// cannot hide in a whole packet's average. Objects can move between
    /// speakers, so compare their combined energy, keeping LFE separate.
    static func consistent(_ scene: [Float], with bed: [Float], gain: Float, layout: ImmersiveLayout) -> Bool {
        let channels = layout.roles.count
        let frames = scene.count / channels
        for start in stride(from: 0, to: frames, by: 48) {
            let end = min(start + 48, frames)
            var x = 0.0, y = 0.0, xy = 0.0, bassX = 0.0, bassY = 0.0
            for c in 0..<channels {
                let bass = layout.roles[c] == .lfe
                for f in start..<end {
                    let i = f * channels + c
                    let a = Double(scene[i]), b = Double(bed[i] * gain)
                    if bass {
                        bassX += a * a
                        bassY += b * b
                    } else {
                        x += a * a
                        y += b * b
                        xy += a * b
                    }
                }
            }
            // Allow 12 dB of local variation above the noise floor.
            let floor = 1e-7 * Double(end - start)
            if max(x, y) > 16 * max(min(x, y), floor * Double(channels))
                || max(bassX, bassY) > 16 * max(min(bassX, bassY), floor) { return false }
            if min(x, y) > floor * Double(channels), xy < -0.9 * sqrt(x * y) { return false }
        }
        return true
    }

    private func measure(from start: Int) {
        for i in start..<scene.count {
            let x = Double(scene[i]), y = Double(bed[i])
            sceneEnergy += x * x
            bedEnergy += y * y
        }
    }

    private func abandon() -> [Float] {
        verifying = false
        scene.removeAll(keepingCapacity: true)
        return releaseBed(bed.count)
    }

    /// A nil block marks a failed update. A zero-length block is normal
    /// renderer latency. Finishing a clean stream releases the overlap unchanged.
    func output(_ samples: [Float], frames: Int?, end: Bool = false, restart: Bool = true) throws -> [Float] {
        if onBed { return verify(samples, frames: frames, restart: restart, end: end) }
        if let frames {
            guard (0...4096).contains(frames), frames * channels <= samples.count,
                  scene.count + frames * channels <= bed.count else { throw DTSError.decoding }
            if frames > 0 { rendered = true }
            let start = scene.count
            scene += samples.prefix(frames * channels)
            // Match summed power on aligned, known-good frames. A short
            // dropout, silence or a quiet lead-in must not create a gain spike.
            measure(from: start)
        }
        if frames == nil || (end && scene.count != bed.count) {
            guard rendered else { throw DTSError.decoding }
            let at = released + Int64(scene.count / channels)
            handoffs.losses.append(at)
            // The initial object ramp can be much quieter than the bed.
            // Use unity until a tenth of a second has been measured.
            if released + Int64(scene.count / channels) >= 4800, sceneEnergy > 1e-7, bedEnergy > 1e-7 {
                gain = Float(max(0.5, min(2, sqrt(sceneEnergy / bedEnergy))))
            }
            for i in bed.indices { bed[i] *= gain }
            // The channel alternative already carries the frozen gain.
            // Past the overlap the ordinary output is that same alternative.
            aligned = scene.isEmpty ? [] : bed
            let overlap = scene.count / channels
            for frame in 0..<overlap {
                let t = Float(frame + 1) / Float(overlap)
                for c in 0..<channels {
                    let i = frame * channels + c
                    bed[i] = scene[i] * (1 - t) + bed[i] * t
                }
            }
            let result = bed
            released += Int64(result.count / channels)
            bed = []
            scene = []
            return result
        }
        return releaseScene(end: end)
    }

    private func releaseScene(end: Bool) -> [Float] {
        let count = end ? scene.count : max(0, scene.count - Self.fade * channels)
        aligned.removeAll(keepingCapacity: true)
        if canCompare { aligned.append(contentsOf: bed.prefix(count)) }
        let result = Array(scene.prefix(count))
        scene.removeFirst(count)
        bed.removeFirst(count)
        released += Int64(count / channels)
        return result
    }
}
