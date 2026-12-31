// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import CVespertineDTS
import Foundation

/// Absolute source frame. A decoder can read far ahead of the audible playhead.
protocol SceneRecoveryReporting {
    var bedStart: Int64? { get }
}

/// The channel decoder consumes the very same packets as the object renderer.
/// Hold five milliseconds of their common timeline for a crossfade. Keep the
/// extra bed samples too while a renderer (JOC) is waiting for its next packet.
/// All calls are on a decode worker, including the replay performed on seek.
final class SceneRecovery {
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
    var canCompare: Bool { rendered && currentMask != 0 && concealedFrames == 0 && bedStart == nil }

    /// Keep the packet pair together through partial reads and container trim.
    func supply(_ comparison: SceneComparison, primary: [Float], cursor: Int, frames: Int) throws {
        guard frames > 0, cursor >= 0, cursor <= primary.count / channels - frames else { throw DTSError.decoding }
        let span = (cursor * channels)..<((cursor + frames) * channels)
        if aligned.count == primary.count {
            try comparison.append(primary[span], mix: aligned[span], fallback: bedStart == nil ? nil : gain)
        } else {
            try comparison.append(primary[span], mix: primary[span], fallback: bedStart == nil ? 1 : gain)
        }
    }

    private(set) var bedStart: Int64?
    private(set) var rendered = false
    private(set) var concealedFrames = 0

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

    /// A nil block marks a failed update. A zero-length block is normal
    /// renderer latency. Finishing a clean stream releases the overlap unchanged.
    func output(_ samples: [Float], frames: Int?, end: Bool = false) throws -> [Float] {
        if bedStart == nil, let frames {
            guard (0...4096).contains(frames), frames * channels <= samples.count,
                  scene.count + frames * channels <= bed.count else { throw DTSError.decoding }
            if frames > 0 { rendered = true }
            let start = scene.count
            scene += samples.prefix(frames * channels)
            // Match summed power on aligned, known-good frames. A short
            // dropout, silence or a quiet lead-in must not create a gain spike.
            for i in start..<scene.count {
                let x = Double(scene[i]), y = Double(bed[i])
                sceneEnergy += x * x
                bedEnergy += y * y
            }
        }
        if bedStart == nil, frames == nil || (end && scene.count != bed.count) {
            guard rendered else { throw DTSError.decoding }
            bedStart = released + Int64(scene.count / channels)
            // The initial object ramp can be much quieter than the bed.
            // Use unity until a tenth of a second has been measured.
            if released + Int64(scene.count / channels) >= 4800, sceneEnergy > 1e-7, bedEnergy > 1e-7 {
                gain = Float(max(0.5, min(2, sqrt(sceneEnergy / bedEnergy))))
            }
        }
        if bedStart != nil {
            // One-way handoff. A TrueHD audio restart need not carry the
            // programme, trims or object history required for a fresh render.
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
            bed = []
            scene = []
            return result
        }
        let count = end ? scene.count : max(0, scene.count - 240 * channels)
        aligned.removeAll(keepingCapacity: true)
        if canCompare { aligned.append(contentsOf: bed.prefix(count)) }
        let result = Array(scene.prefix(count))
        scene.removeFirst(count)
        bed.removeFirst(count)
        released += Int64(count / channels)
        return result
    }
}
