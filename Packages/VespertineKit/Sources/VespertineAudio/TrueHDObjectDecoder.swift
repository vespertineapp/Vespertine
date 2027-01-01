// SPDX-License-Identifier: GPL-3.0-or-later
// TrueHD presentation 3. The local renderer and the receiver path use separate
// packet readers, so the latter still carries the original access units.
import AVFAudio
import CVespertineDTS
import Foundation
import SFBAudioEngine

/// The object render of a TrueHD stream. The renderer can only start at the start of the stream (trims and the programme
/// can come once, before any later point), so a seek away from where it is plays the stream's own channel mix from the new
/// place at once (`TrueHDChannelLead`), while a render from the start catches up on a background thread
/// (`TrueHDCatchUp`). Where it gets there the objects come back with a five-millisecond fade, and from there on the samples
/// are those of playing through.
final class TrueHDObjectDecoder: NSObject, SceneMixDecoding, SceneRecoveryReporting, ConcealingDecoder {
    let url: URL
    let stream: Int?
    private let revision: Revision?
    fileprivate static let layout = ImmersiveLayout.surround714
    fileprivate static let channels = layout.roles.count
    let comparison = SceneComparison(layout: .surround714)
    /// The render from the start of the stream that is heard; nil while a seek's channel lead plays.
    private var timeline: TrueHDTimeline?
    private var lead: TrueHDChannelLead?
    private var catchUp: TrueHDCatchUp?
    /// The lead the objects fade in over, and how many of the fade's frames are done.
    private var fading: (lead: TrueHDChannelLead, done: Int)?
    private let fadeScratch = PlanarScratch(channels: TrueHDObjectDecoder.channels, frames: 240)
    /// Where the last lead started, and where the objects came back (nil: not yet).
    private var catchUpRange: (start: Int64, end: Int64?)?
    /// The reader the leads are placed with: the first render's, whose demuxer indexed the whole stream when it opened.
    private var leadSource: FFmpegTrueHDSource?
    /// The stream's length in samples as its reader counted it on opening, so a render catching up needn't count it again.
    private let sourceSamples: Int64
    private var lastLength: Int64
    /// What the render said before the lead, reported while it plays.
    private var couldCompare = false
    private var concealedBefore = 0
    var canCompare: Bool { timeline.map { $0.recovery?.canCompare == true } ?? couldCompare }
    var handoffs: SceneHandoffs {
        var handoffs = timeline?.recovery?.handoffs ?? SceneHandoffs()
        if let catchUpRange {
            handoffs.catchUpStart = catchUpRange.start
            handoffs.catchUpEnd = timeline == nil ? nil : catchUpRange.end
        }
        return handoffs
    }
    var concealedFrames: Int { timeline.map { $0.recovery?.concealedFrames ?? 0 } ?? concealedBefore }
    let processingFormat = TrueHDObjectDecoder.layout.format
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { (try? InputSource(for: url)) ?? InputSource(data: Data()) }
    var isOpen: Bool { timeline?.isOpen == true || lead != nil }
    var decodingIsLossless: Bool { false }  // The speaker mix is processed.
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }
    var length: AVAudioFramePosition { timeline?.length ?? lastLength }
    private(set) var position: AVAudioFramePosition = 0
    /// Seeks far from the render's place with the channel lead and a render catching up (the engine's playback). Off, a
    /// seek decodes the render up to the frame before it returns (exports, analysis, tests of the render itself).
    var seeksQuickly = false
    /// Whether the objects are heard (no seek's channel lead is playing).
    var objectsHeard: Bool { timeline != nil }
    var catchingUp: Bool { lead != nil }
    /// For tests: the render catching up, while there is one.
    var catchUpForTesting: TrueHDCatchUp? { catchUp }

    /// A seek up to this far ahead decodes on to it in the render that plays (about 15 ms a second of song here).
    static let continueLimit: Int64 = 4 * 48_000

    init(url: URL, stream: Int?) throws {
        self.url = url
        self.stream = stream
        revision = Revision(url, stream: stream)
        let timeline = try TrueHDTimeline(url: url, stream: stream, knownSamples: 0)
        self.timeline = timeline
        sourceSamples = timeline.source.totalSamples
        lastLength = timeline.length
    }

    deinit { try? close() }

    func open() throws {
        guard !isOpen else { return }
        let timeline = try restartable()
        guard timeline.source.sampleRate == 48_000, timeline.length > 0 else { throw DTSError.decoding }
        comparison.reset()
        try timeline.restart()
        position = 0
    }

    func close() throws {
        if let timeline { Self.remember(timeline, of: self) }
        catchUp?.cancel()
        catchUp = nil
        lead = nil
        fading = nil
        timeline?.close()
        comparison.reset()
    }

    func seek(to frame: AVAudioFramePosition) throws {
        // A raw duration scan counts only the packets that survived. The
        // restart clock can put missing samples back during this very seek.
        guard isOpen, frame >= 0, timeline?.measuredLength.map({ frame <= $0 }) ?? true else { throw DTSError.decoding }
        if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
        fading = nil
        if let timeline {
            lastLength = timeline.length
            if frame == timeline.measuredLength {
                timeline.end()
                position = frame
                return
            }
            // A little way ahead in the render that plays: decode on to it.
            if !timeline.needsRestart, !timeline.atEnd, frame >= timeline.position, frame - timeline.position <= Self.continueLimit {
                try timeline.advance(to: frame, comparison: comparison)
                position = frame
                return
            }
        }
        // Near the start, the render from there costs no more than the channel mix would.
        if seeksQuickly, frame > Self.continueLimit, try startLead(at: frame) { return }
        // Near the start, or no time in the packets to place the channel mix with: the render from the start, up to the
        // frame, here and now.
        let timeline = try restartable()
        lead = nil
        catchUp?.cancel()
        catchUp = nil
        catchUpRange = nil
        comparison.reset()
        try timeline.restart()
        try timeline.advance(to: frame, comparison: comparison)
        position = frame
    }

    /// The render to start again from the start of the stream, made the one heard: the one there is, unless its reader is the
    /// one the leads are placed with (starting again would open that reader afresh, without its index).
    private func restartable() throws -> TrueHDTimeline {
        if let timeline {
            let source = timeline.source
            // The first render's reader, once read: its index is kept for the leads, and nothing else reads it from now on.
            guard source === leadSource || (leadSource == nil && source.indexed && source.started) else { return timeline }
            if leadSource == nil { leadSource = source }
        }
        let fresh = try TrueHDTimeline(url: url, stream: stream, knownSamples: sourceSamples)
        timeline?.close()
        timeline = fresh
        return fresh
    }

    /// Plays the channel mix from `frame` and has the render catch up behind it: the one already catching up if it hasn't
    /// passed the frame, otherwise one from the start. False, with nothing changed, where the mix can't be placed there.
    private func startLead(at frame: Int64) throws -> Bool {
        if leadSource == nil { leadSource = timeline?.source }
        if let timeline { Self.remember(timeline, of: self) }
        guard let source = leadSource,
              let newLead = try TrueHDChannelLead(source: source, at: frame, gain: leadGain) else { return false }
        if let timeline {
            couldCompare = timeline.recovery?.canCompare == true
            concealedBefore = timeline.recovery?.concealedFrames ?? 0
            lastLength = timeline.length
            timeline.close()
            self.timeline = nil
        }
        lead = newLead
        catchUpRange = (frame, nil)
        position = frame
        if let catchUp, !catchUp.failed, catchUp.reached <= frame {
            catchUp.aim(at: frame)
        } else {
            catchUp?.cancel()
            let fresh = TrueHDCatchUp(url: url, stream: stream, sourceSamples: sourceSamples, mix: comparison.mode, aim: frame)
            catchUp = fresh
            fresh.start()
        }
        return true
    }

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DTSError.decoding }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        guard isOpen, buffer.format == processingFormat, let planes = buffer.floatChannelData else { throw DTSError.decoding }
        // Continue through the final access unit even when a coarse container clock
        // rounds its end down. The demuxer records the actual duration at EOF.
        let want = min(Int(length), Int(buffer.frameCapacity))
        var done = 0
        while done < want {
            let out = (0..<Self.channels).map { planes[$0] + done }
            if let lead {
                let ready = catchUp?.follow(position, mix: comparison.mode)
                if ready == position, let caught = catchUp?.take() {
                    handOver(caught, from: lead)
                    continue
                }
                lead.requestGain(leadGain)
                var n = want - done
                if let ready, ready > position { n = min(n, Int(ready - position)) }
                let got = try lead.read(into: out, frames: n)
                if got == 0 { break }
                done += got
                position += Int64(got)
                continue
            }
            guard let timeline else { break }
            let got = try timeline.read(into: out, frames: want - done, comparison: comparison)
            if got > 0, let fading { try fade(out, frames: got, over: fading) }
            if got == 0 { break }
            done += got
            position = timeline.position
        }
        buffer.frameLength = AVAudioFrameCount(done)
    }

    /// The render caught up at the playhead: it plays from here, faded in over the channel mix.
    private func handOver(_ caught: (timeline: TrueHDTimeline, comparison: SceneComparison), from lead: TrueHDChannelLead) {
        comparison.take(caught.comparison)
        timeline = caught.timeline
        self.lead = nil
        catchUp = nil
        fading = (lead, 0)
        if let start = catchUpRange?.start { catchUpRange = (start, position) }
    }

    private static let fadeFrames = 240

    private func fade(_ out: [UnsafeMutablePointer<Float>], frames: Int, over fading: (lead: TrueHDChannelLead, done: Int)) throws {
        let n = min(frames, Self.fadeFrames - fading.done)
        let got = try fading.lead.read(into: fadeScratch.planes, frames: n)
        for f in 0..<n {
            let t = Float(fading.done + f + 1) / Float(Self.fadeFrames)
            for c in 0..<Self.channels {
                let mix = f < got ? fadeScratch.planes[c][f] : 0
                out[c][f] = mix * (1 - t) + out[c][f] * t
            }
        }
        let done = fading.done + n
        self.fading = done < Self.fadeFrames ? (fading.lead, done) : nil
    }

    // MARK: The level the channel mix plays at

    /// Use the current render's measurement as soon as it has enough audio.
    private var leadGain: Float {
        if let gain = catchUp?.gain { return gain }
        guard let revision else { return 1 }
        return Self.levels.withLock { $0[revision] ?? 1 }
    }

    /// Capture at open. Closing a decoder after a file replacement must not
    /// associate the old recording's gain with the new file.
    struct Revision: Hashable {
        let path: String
        let stream: Int?
        let bytes: Int
        let modified: Date

        init?(_ url: URL, stream: Int?) {
            guard url.isFileURL, let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let bytes = attributes[.size] as? Int, let modified = attributes[.modificationDate] as? Date else { return nil }
            path = url.path
            self.stream = stream
            self.bytes = bytes
            self.modified = modified
        }
    }

    private static let levels = Locked<[Revision: Float]>([:])

    /// Keeps what `timeline` has measured, for this song's next seek (a few songs at most).
    private static func remember(_ timeline: TrueHDTimeline, of decoder: TrueHDObjectDecoder) {
        guard let gain = timeline.recovery?.measuredGain, let key = decoder.revision else { return }
        levels.withLock { all in
            if all[key] == nil, all.count >= 16 { all.removeAll() }
            all[key] = gain
        }
    }
}

/// Planar float buffers of a fixed size, one per speaker, for a decoder's own use (not the output's).
private final class PlanarScratch {
    let planes: [UnsafeMutablePointer<Float>]
    let frames: Int

    init(channels: Int, frames: Int) {
        self.frames = frames
        planes = (0..<channels).map { _ in
            let plane = UnsafeMutablePointer<Float>.allocate(capacity: frames)
            plane.initialize(repeating: 0, count: frames)
            return plane
        }
    }

    deinit { for plane in planes { plane.deallocate() } }
}

/// The object render of the whole stream from its start, with the stream's channel mix beside it for damage
/// (`SceneRecovery`). It plays (in `TrueHDObjectDecoder`) or catches up (in `TrueHDCatchUp`), on one thread at a time.
final class TrueHDTimeline {
    let source: FFmpegTrueHDSource
    private static let channels = TrueHDObjectDecoder.channels
    private var handle: OpaquePointer?
    private(set) var recovery: SceneRecovery?
    private var clock = TrueHDClock()
    private var lastExtraBytes = 0
    private(set) var measuredLength: Int64?
    private var samples: [Float] = []
    private var count = 0
    private var objects = [Float](repeating: 0, count: 40 * TrueHDTimeline.channels)
    private var cursor = 0
    private(set) var needsRestart = false
    private(set) var atEnd = false
    private(set) var position: Int64 = 0
    var isOpen: Bool { handle != nil }
    var length: Int64 { measuredLength ?? source.totalSamples + clock.missing }

    init(url: URL, stream: Int?, knownSamples: Int64) throws {
        source = try FFmpegTrueHDSource(url: url, stream: stream, knownSamples: knownSamples)
    }

    deinit { close() }

    func close() {
        if let handle { vthd_close(handle) }
        handle = nil
        recovery = nil
    }

    func restart() throws {
        close()
        atEnd = false
        clock = TrueHDClock()
        lastExtraBytes = 0
        recovery = try SceneRecovery(trueHD: true, layout: TrueHDObjectDecoder.layout)
        let actual = try source.seek(toSample: 0)
        guard actual == 0, let session = vthd_open() else { throw DTSError.decoding }
        handle = session
        position = actual
        // A profile flag alone does not establish a playable presentation.
        // Require decoded objects with metadata at the first major sync.
        do {
            guard try refill() else { throw DTSError.decoding }
        } catch {
            close()
            throw error
        }
    }

    func end() {
        guard let measuredLength else { return }
        position = measuredLength
        cursor = count
        atEnd = true
    }

    private func refill() throws -> Bool {
        guard handle != nil, let recovery else { throw DTSError.decoding }
        needsRestart = true
        repeat {
            if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            if let unit = try source.next() {
                let gap = clock.advance(unit)
                try recovery.enqueue(unit, frames: 40, gap: gap)
                let sync = TrueHDUnits.hasMajorSync(unit)
                // Track evolution field lengths even while the object renderer rests.
                let intact = gap == 0 && source.damagedPackets == 0 && (10...8190).contains(unit.count)
                    && validObjectSubstream(unit, requireCheck: recovery.onBed)
                let start = intact && sync && recovery.canTry
                if start, let candidate = vthd_open() {
                    if let handle { vthd_close(handle) }
                    handle = candidate
                    recovery.beginVerification(frames: 40)
                }
                var frames: Int?
                if intact, !recovery.onBed || recovery.verifying, let handle {
                    let n = vthd_push(handle, unit, Int32(unit.count), &objects, 40)
                    if n == 40, !recovery.waitingForAudio || sync {
                        frames = 40
                    } else if n < 0, recovery.waitingForAudio {
                        samples = recovery.waiting()
                        continue
                    }
                }
                samples = try recovery.output(objects, frames: frames, restart: sync)
            } else {
                samples = try recovery.output([], frames: 0, end: true)
                measuredLength = clock.samples
                if samples.isEmpty { return false }
            }
        } while samples.isEmpty
        count = samples.count / Self.channels
        cursor = 0
        needsRestart = false
        return true
    }

    // Some object errors are only logged by the underlying decoders.
    // Check the fourth substream independently of its optional evolution data.
    private func validObjectSubstream(_ unit: [UInt8], requireCheck: Bool) -> Bool {
        var header = 4
        if TrueHDUnits.hasMajorSync(unit) {
            guard unit.count >= 32, unit[20] >> 4 == 4 else { return false }
            header = 32 + (unit[29] & 1 == 0 ? 0 : 2 + 2 * Int(unit[30] >> 4))
        }
        var start = 0, end = 0, checked = false
        for _ in 0..<4 {
            guard header + 2 <= unit.count else { return false }
            start = end
            end = 2 * (Int(unit[header] & 15) * 256 + Int(unit[header + 1]))
            checked = unit[header] & 32 != 0
            header += unit[header] & 128 == 0 ? 2 : 4
            guard start <= end, header + end <= unit.count else { return false }
        }
        // An erased evolution field can look like an absent update to the
        // renderer, leaving the old positions in use. Require the extent of
        // a previously seen field so ordinary empty units remain valid.
        let extra = unit[(header + end)...]
        if extra.count >= 4 {
            if extra.allSatisfy({ $0 == 0 }) {
                if lastExtraBytes == extra.count { return false }
            } else {
                lastExtraBytes = extra.count
            }
        }
        guard checked else { return !requireCheck }
        let bytes = unit[(header + start)..<(header + end)]
        guard bytes.count >= 3 else { return false }
        var parity: UInt8 = 0, crc: UInt8 = 0x3c
        for b in bytes.dropLast(3) {
            parity ^= b
            crc = Self.crcTable[Int(crc ^ b)]
        }
        let last = bytes.endIndex - 1
        return parity ^ unit[last - 2] ^ unit[last - 1] == 0xa9 && crc ^ unit[last - 2] == unit[last]
    }

    private static let crcTable: [UInt8] = (0...255).map {
        var value = UInt8($0)
        for _ in 0..<8 { value = (value << 1) ^ (value & 128 == 0 ? 0 : 0x63) }
        return value
    }

    /// Decodes on to `frame` (forwards only), as playing through to it would: through the comparison while it is on.
    func advance(to frame: Int64, comparison: SceneComparison) throws {
        guard frame >= position else { throw DTSError.decoding }
        if comparison.active {
            // Rebuild filter, level and packet history together.
            let scratch = PlanarScratch(channels: Self.channels, frames: 4096)
            while position < frame {
                if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
                let n = Int(min(4096, frame - position))
                let got = try read(into: scratch.planes, frames: n, comparison: comparison)
                guard got == n else { throw DTSError.decoding }
            }
            return
        }
        while position < frame {
            if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            if cursor == count, try !refill() { throw DTSError.decoding }
            let n = min(Int(frame - position), count - cursor)
            cursor += n
            position += Int64(n)
        }
    }

    /// Up to `want` frames into `out` (one buffer per speaker); fewer only at the end of the stream.
    func read(into out: [UnsafeMutablePointer<Float>], frames want: Int, comparison: SceneComparison) throws -> Int {
        guard !atEnd else { return 0 }
        if comparison.active, let recovery {
            let done = try out.withUnsafeBufferPointer { planes in
                try comparison.read(into: planes.baseAddress!, frames: want, position: position) { limit in
                    if cursor == count, try !refill() { return false }
                    let n = min(limit, count - cursor)
                    guard try recovery.supply(comparison, primary: samples, cursor: cursor, frames: n) else { return false }
                    cursor += n
                    return true
                }
            }
            position += Int64(done)
            return done
        }
        var done = 0
        while done < want {
            if cursor == count, try !refill() { atEnd = true; break }
            let n = min(want - done, count - cursor)
            for c in 0..<Self.channels {
                for i in 0..<n { out[c][done + i] = samples[Self.channels * (cursor + i) + c] }
            }
            done += n
            cursor += n
        }
        position += Int64(done)
        return done
    }
}

/// The stream's own channel mix from a seek's new place, on the render's speakers and at the level the objects play at,
/// while the render catches up: the channel decoder and routing of the channel mix after damage (`SceneRecovery`), started
/// at the major sync before the place. A level that changes is eased in over five milliseconds at the comparison's blocks.
final class TrueHDChannelLead {
    private static let channels = TrueHDObjectDecoder.channels
    private let source: FFmpegTrueHDSource
    private let bed: OpaquePointer
    private var router: BedRouter?
    private var mask: UInt64 = 0
    private var decoded = [Float](repeating: 0, count: 16 * 40)
    private var routed = [Float](repeating: 0, count: 40 * TrueHDChannelLead.channels)
    private var clock = TrueHDClock()
    // Negative while playing missing time before this unit.
    private var cursor = 40
    private(set) var position: Int64
    private var gainFrom: Float
    private var gainTo: Float
    private var rampDone = TrueHDChannelLead.ramp
    private var requested: Float
    private static let ramp = 240, block: Int64 = 2400

    /// nil where `source` can't be placed at `frame`.
    init?(source: FFmpegTrueHDSource, at frame: Int64, gain: Float) throws {
        guard let anchor = try source.start(near: frame), anchor <= frame, let bed = nff_bed_open(true) else { return nil }
        self.source = source
        self.bed = bed
        position = anchor
        gainFrom = gain
        gainTo = gain
        requested = gain
        // Up to the frame: at most the stretch between two major syncs.
        while position < frame {
            if cursor == 40 { guard try nextUnit() else { return nil } }
            let n = min(Int(frame - position), 40 - cursor)
            cursor += n
            position += Int64(n)
        }
    }

    deinit { nff_bed_close(bed) }

    /// The level to play at from the next block.
    func requestGain(_ gain: Float) { requested = gain }

    private func nextUnit() throws -> Bool {
        if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
        guard let unit = try source.next() else { return false }
        var newMask: UInt64 = 0
        let valid = unit.count <= 65_536 && nff_bed_push(bed, unit, Int32(unit.count), 40, &decoded, Int32(decoded.count), &newMask)
        if valid, newMask != 0, newMask < (1 << 18), newMask != mask {
            let format = DTSDecoder.format(rate: 48_000, channels: newMask.nonzeroBitCount, mask: newMask)
            if let labels = format.channelLayout?.channelLabels, labels.count == newMask.nonzeroBitCount {
                router = BedRouter(source: labels, bed: TrueHDObjectDecoder.layout.roles.map(\.channelLabel))
                mask = newMask
            }
        }
        if valid, newMask == mask, let router {
            decoded.withUnsafeBufferPointer { input in
                routed.withUnsafeMutableBufferPointer { router.route(input.baseAddress!, into: $0.baseAddress!, frames: 40) }
            }
        } else {
            // As the channel mix after damage: a unit that can't be decoded is silence, in its time.
            for i in routed.indices { routed[i] = 0 }
        }
        cursor = -clock.advance(unit)
        return true
    }

    /// Up to `frames` frames into `out`; fewer only at the end of the stream.
    func read(into out: [UnsafeMutablePointer<Float>], frames: Int) throws -> Int {
        var done = 0
        while done < frames {
            if cursor == 40 { guard try nextUnit() else { break } }
            let n = min(frames - done, 40 - cursor)
            for f in 0..<n {
                if (position + Int64(f)) % Self.block == 0, requested != gainTo {
                    gainFrom = gain
                    gainTo = requested
                    rampDone = 0
                }
                let g = gain
                if rampDone < Self.ramp { rampDone += 1 }
                let source = cursor + f
                for c in 0..<Self.channels {
                    out[c][done + f] = source < 0 ? 0 : routed[source * Self.channels + c] * g
                }
            }
            cursor += n
            done += n
            position += Int64(n)
        }
        return done
    }

    private var gain: Float { gainFrom + (gainTo - gainFrom) * Float(rampDone) / Float(Self.ramp) }
}

/// A render of the stream from its start, decoded on a background thread up to a little past where the channel lead plays,
/// then held there for the decode worker to take. One runs at a time in the whole app, on one thread (a serial queue; the
/// listener waits for the objects, so not at background priority, which runs it at a fraction of the speed on a busy Mac);
/// a cancelled one stops within one step (a quarter second of song), lets go of its reads, and is gone.
final class TrueHDCatchUp: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "org.szeremeta.vespertine.truehd-catch-up", qos: .userInitiated)
    /// How far past the lead it stops: the decode worker reads ahead of the output in bursts.
    static let headroom: Int64 = 48_000
    private static let step: Int64 = 12_000
    private let url: URL
    private let stream: Int?
    private let sourceSamples: Int64
    private let condition = NSCondition()
    private var want: Int64
    private var mix: SceneMix
    private var reachedFrame: Int64 = 0
    private var measured: Float?
    private var held: (timeline: TrueHDTimeline, comparison: SceneComparison)?
    private weak var render: TrueHDTimeline?
    /// For tests: the render while it is alive.
    var renderForTesting: TrueHDTimeline? { condition.withLock { render } }
    private var taken = false
    private var cancelled = false
    private var broke = false
    /// Renders catching up in this process now (for tests).
    static let running = Locked(0)

    init(url: URL, stream: Int?, sourceSamples: Int64, mix: SceneMix, aim frame: Int64) {
        self.url = url
        self.stream = stream
        self.sourceSamples = sourceSamples
        self.mix = mix
        want = frame + Self.headroom
    }

    func start() {
        Self.running.withLock { (n: inout Int) in n += 1 }
        Self.queue.async { [self] in
            NetworkPlaybackCache.cancellingReads(when: { [self] in isCancelled }) { run() }
            Self.running.withLock { (n: inout Int) in n -= 1 }
        }
    }

    var isCancelled: Bool { condition.withLock { cancelled } }
    var failed: Bool { condition.withLock { broke } }
    var reached: Int64 { condition.withLock { reachedFrame } }
    var gain: Float? { condition.withLock { measured } }

    func cancel() {
        condition.withLock {
            cancelled = true
            condition.broadcast()
        }
    }

    /// Reach `frame` (and the headroom past it) next: a new seek ahead of where this render is.
    func aim(at frame: Int64) {
        condition.withLock {
            want = frame + Self.headroom
            condition.broadcast()
        }
    }

    /// Decode worker: the lead is at `position`. Where the render holds at or after it, that frame; otherwise nil, and the
    /// render is asked on to a little past it.
    func follow(_ position: Int64, mix: SceneMix) -> Int64? {
        condition.withLock { () -> Int64? in
            self.mix = mix
            if let held, held.timeline.position >= position { return held.timeline.position }
            if position + Self.headroom > want {
                want = position + Self.headroom
                condition.broadcast()
            }
            return nil
        }
    }

    /// The render that holds, now the decode worker's.
    func take() -> (timeline: TrueHDTimeline, comparison: SceneComparison)? {
        condition.withLock { () -> (timeline: TrueHDTimeline, comparison: SceneComparison)? in
            guard let held, !taken, !cancelled else { return nil }
            taken = true
            self.held = nil
            condition.broadcast()
            return held
        }
    }

    private func run() {
        let comparison = SceneComparison(layout: TrueHDObjectDecoder.layout)
        var timeline: TrueHDTimeline?
        var handed = false
        // Closed here unless the decode worker took it.
        defer { if !handed { timeline?.close() } }
        do {
            try autoreleasepool {
                guard !isCancelled else { return }
                let fresh = try TrueHDTimeline(url: url, stream: stream, knownSamples: sourceSamples)
                timeline = fresh
                condition.withLock { render = fresh }
                comparison.mode = condition.withLock { mix }
                try fresh.restart()
            }
            guard let timeline else { return }
            while true {
                let (target, mode, stop) = condition.withLock { (want, mix, cancelled) }
                if stop { return }
                if comparison.mode != mode { comparison.mode = mode }
                let goal = min(target, timeline.length)
                if timeline.position >= goal || timeline.atEnd {
                    // Hold for the decode worker; carry on if it has gone past, give up if cancelled.
                    handed = condition.withLock { () -> Bool in
                        held = (timeline, comparison)
                        while !cancelled, !taken, min(want, timeline.length) <= timeline.position || timeline.atEnd {
                            condition.wait()
                        }
                        if !taken { held = nil }
                        return taken
                    }
                    if handed { return }
                    continue
                }
                try autoreleasepool {
                    try timeline.advance(to: min(goal, timeline.position + Self.step), comparison: comparison)
                }
                let gain = timeline.recovery?.measuredGain
                condition.withLock {
                    reachedFrame = timeline.position
                    measured = gain
                }
            }
        } catch {
            condition.withLock { broke = true }
        }
    }

}

/// The input timing word describes delivery to a receiver and varies even on
/// intact tracks. The restart header carries the output sample modulo 65536.
/// Only bridge short, whole-unit forward jumps. A splice can reset the clock.
struct TrueHDClock {
    private var next: UInt16?
    private(set) var missing: Int64 = 0
    private(set) var samples: Int64 = 0

    mutating func advance(_ unit: [UInt8]) -> Int {
        var gap = 0
        if let stamp = Self.restart(unit) {
            if let next {
                let delta = Int(stamp &- next)
                if delta <= 12_000, delta.isMultiple(of: 40) { gap = delta }
            }
            next = stamp
        }
        if let value = next { next = value &+ 40 }
        missing += Int64(gap)
        samples += Int64(gap + 40)
        return gap
    }

    static func restart(_ unit: [UInt8]) -> UInt16? {
        guard TrueHDUnits.hasMajorSync(unit), unit.count >= 32 else { return nil }
        let count = Int(unit[20] >> 4)
        guard (1...4).contains(count) else { return nil }
        var start = 32
        if unit[29] & 1 != 0 { start += 2 + 2 * Int(unit[30] >> 4) }
        for _ in 0..<count {
            guard start < unit.count else { return nil }
            start += unit[start] & 128 == 0 ? 2 : 4
        }
        guard start + 4 <= unit.count, unit[start] == 0xf1, unit[start + 1] == 0xea else { return nil }
        return UInt16(unit[start + 2]) << 8 | UInt16(unit[start + 3])
    }
}
