// SPDX-License-Identifier: GPL-3.0-or-later
// Local 7.1.4 or 9.1.6 render of E-AC-3 with Joint Object Coding. The bitstream path
// opens its own packet reader. No object work runs in the output callback.
import AVFAudio
import CVespertineDTS
import Foundation
import SFBAudioEngine

final class JOCDecoder: NSObject, SceneMixDecoding, SceneRecoveryReporting, ConcealingDecoder {
    let url: URL
    let stream: Int?
    private let source: DolbyFrameSource
    private var handle: OpaquePointer?
    private var pending: DolbyFrames.Frame?
    private var drained = false
    private var lostAtEnd = 0
    private var recovery: SceneRecovery?
    var canCompare: Bool { recovery?.canCompare == true }
    let comparison: SceneComparison
    private var objects: [Float]
    private var output: [Float] = []
    var handoffs: SceneHandoffs {
        let trim = (source as? MP4DolbySource)?.leadingTrim ?? 0
        return (recovery?.handoffs ?? SceneHandoffs()).trimmed(by: trim)
    }
    var concealedFrames: Int { recovery?.concealedFrames ?? 0 }
    /// Channels of the stream's own channel mix, once a packet was decoded (`open` decodes the first).
    var bedChannels: Int? { recovery?.bedChannels }
    let sceneLayout: ImmersiveLayout
    private let channels: Int
    private var cursor = 0
    private var count = 0
    let processingFormat: AVAudioFormat
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { (try? InputSource(for: url)) ?? InputSource(data: Data()) }
    var isOpen: Bool { handle != nil }
    var decodingIsLossless: Bool { false }
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }
    var length: AVAudioFramePosition { source.totalSamples }
    private(set) var position: AVAudioFramePosition = 0

    init(url: URL, source: DolbyFrameSource, stream: Int?, sceneLayout: ImmersiveLayout = .surround714) {
        self.sceneLayout = sceneLayout
        comparison = SceneComparison(layout: sceneLayout)
        processingFormat = sceneLayout.format
        channels = sceneLayout.roles.count
        objects = [Float](repeating: 0, count: 4096 * channels)
        self.url = url
        self.source = source
        self.stream = stream
    }

    deinit { try? close() }

    func open() throws {
        guard !isOpen else { return }
        guard source.isEnhanced, source.sampleRate == 48_000, length > 0 else { throw DTSError.decoding }
        try reset()
        // Only select this path after the renderer has consumed OAMD and
        // produced an actual object block. Ordinary E-AC-3 keeps its decoder.
        do { try prime() } catch { try close(); throw error }
    }

    private func prime() throws {
        guard try refill() else { throw DTSError.decoding }
        var trim = (source as? MP4DolbySource)?.leadingTrim ?? 0
        guard (0...48_000).contains(trim) else { throw DTSError.decoding }
        while trim >= count {
            trim -= Int64(count)
            guard try refill() else { throw DTSError.decoding }
        }
        cursor = Int(trim)
    }

    private func reset() throws {
        try close()
        recovery = try SceneRecovery(trueHD: false, layout: sceneLayout)
        guard let session = vjoc_open_scene(sceneLayout.wide) else { throw DTSError.decoding }
        handle = session
        pending = nil
        drained = false
        lostAtEnd = 0
        cursor = 0
        count = 0
    }

    func close() throws {
        if let handle { vjoc_close(handle) }
        handle = nil
        recovery = nil
        comparison.reset()
    }

    private func packet() throws -> (bytes: [UInt8], frames: Int, gap: Int)? {
        // The lookahead at EOF may have crossed a whole erased unit.
        // Account for those samples once, before draining the renderer.
        if lostAtEnd > 0 {
            let frames = min(1536, lostAtEnd)
            lostAtEnd -= frames
            return ([], frames, 0)
        }
        guard let first = try pending ?? source.next() else { return nil }
        guard first.startsAudio, (1...6).contains(first.blocks), first.bytes.count <= 65_536 else { throw DTSError.decoding }
        let gap = (source as? ElementaryDolbySource)?.gapBeforeFrame ?? 0
        var data = first.bytes
        pending = nil
        // MP4 samples already contain dependent frames. The raw and
        // demuxed readers return one syncframe at a time.
        while let frame = try source.next() {
            if frame.startsAudio { pending = frame; break }
            guard !frame.bytes.isEmpty, frame.bytes.count <= 65_536 - data.count else { throw DTSError.decoding }
            data += frame.bytes
        }
        if pending == nil { lostAtEnd = (source as? ElementaryDolbySource)?.gapBeforeFrame ?? 0 }
        return (data, first.blocks * 256, gap)
    }

    private func refill() throws -> Bool {
        guard handle != nil, let recovery else { throw DTSError.decoding }
        for _ in 0..<12 {
            if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            if drained { return false }
            let next = try packet()
            drained = next == nil
            if let next { try recovery.enqueue(next.bytes, frames: next.frames, gap: next.gap) }
            let data = next?.bytes ?? []
            var produced: Int?
            // Skip object checks and rendering during cooldown and after the last attempt.
            let start = next?.frames == 1536 && recovery.canTry
            let intact = (!recovery.onBed || recovery.verifying || start)
                && (next?.gap ?? 0) == 0 && (drained || (!data.isEmpty && nff_eac3_crc(data, Int32(data.count))))
            // Keep the candidate on complete six-block units. Its output
            // starts at this packet's clock, including the delayed drain.
            if intact, start, let candidate = vjoc_open_scene(sceneLayout.wide) {
                if let handle { vjoc_close(handle) }
                handle = candidate
                recovery.beginVerification(frames: 1536)
            }
            if intact, !recovery.onBed || (recovery.verifying && (drained || next?.frames == 1536)), let handle {
                let result = data.withUnsafeBufferPointer {
                    vjoc_push(handle, $0.baseAddress, Int32($0.count), &objects, 4096)
                }
                if result >= 0 { produced = Int(result) }
            }
            output = try recovery.output(objects, frames: produced, end: drained)
            cursor = 0
            count = output.count / channels
            if count > 0 { return true }
        }
        throw DTSError.decoding
    }

    func seek(to frame: AVAudioFramePosition) throws {
        guard isOpen, frame >= 0, frame <= length else { throw DTSError.decoding }
        if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
        if frame == length { position = frame; return }
        // Rendering the whole song up to the frame took seconds. As in 1.4.8, start a fresh renderer a short way before
        // it: from there on it gives the samples of one that ran from the start.
        let from = Self.prerollStart(before: frame)
        if from > 0 {
            do {
                if try preroll(from: from, to: frame) { return }
            } catch {
                if error is CancellationError || NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            }
        }
        // A renderer that can't start there, or damage in the stretch before the frame, needs the song from its start:
        // the level measured before the damage is what the channel mix plays at.
        guard try source.seek(toSample: 0) == 0 else { throw DTSError.decoding }
        try reset()
        try prime()
        position = 0
        try advance(to: frame)
    }

    /// A whole number of packets (1536 frames) and of the comparison's level blocks (2400), so the blocks fall where they
    /// do from the start. One of them at least comes before the frame, which also settles the comparison's filters.
    static let prerollStretch: Int64 = 38_400

    static func prerollStart(before frame: Int64) -> Int64 {
        max(0, frame / prerollStretch - 1) * prerollStretch
    }

    /// False, with nothing to hand out yet, where the stretch had damage or the renderer gave nothing.
    private func preroll(from start: Int64, to frame: Int64) throws -> Bool {
        guard try source.seek(toSample: start) == start else { return false }
        try reset()
        recovery?.begin(at: start)
        try prime()
        position = start
        try advance(to: frame)
        guard let recovery, recovery.rendered, recovery.handoffs.bedStart == nil, recovery.concealedFrames == 0 else { return false }
        return true
    }

    private func advance(to frame: Int64) throws {
        if comparison.active { return try replayMix(to: frame) }
        while position < frame {
            if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            if cursor == count, try !refill() { throw DTSError.decoding }
            let step = min(frame - position, Int64(count - cursor))
            cursor += Int(step)
            position += step
        }
    }

    /// A raw stream with no damage so far. A fresh renderer given one packet before a frame returns, from that frame on,
    /// the same samples as one that ran from the start; two packets also cover the recovery's hold-back.
    func continuation(at frame: Int64) throws -> SceneMixDecoding? {
        guard isOpen, source is ElementaryDolbySource, let recovery, recovery.canCompare, recovery.handoffs.bedStart == nil,
              (0..<length).contains(frame) else { return nil }
        let copy = JOCDecoder(url: url, source: try ElementaryDolbySource(url: url), stream: stream, sceneLayout: sceneLayout)
        try copy.open()
        try copy.start(near: frame)
        return copy
    }

    private func start(near frame: Int64) throws {
        let from = max(0, frame / 1536 - 2) * 1536
        if from > 0 {
            guard try source.seek(toSample: from) == from else { throw DTSError.decoding }
            try reset()
            recovery?.begin(at: from)
            guard try refill() else { throw DTSError.decoding }
            position = from
        }
        comparison.mode = .objects
        try replayMix(to: frame)
    }

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DTSError.decoding }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        guard isOpen, buffer.format == processingFormat, let planes = buffer.floatChannelData else { throw DTSError.decoding }
        let want = min(Int(length), Int(buffer.frameCapacity), Int(self.length - position))
        if comparison.active, let recovery {
            let done = try comparison.read(into: planes, frames: want, position: position) { limit in
                if cursor == count, try !refill() { return false }
                let n = min(limit, count - cursor)
                guard try recovery.supply(comparison, primary: output, cursor: cursor, frames: n) else { return false }
                cursor += n
                return true
            }
            position += Int64(done)
            buffer.frameLength = AVAudioFrameCount(done)
            return
        }
        var done = 0
        while done < want {
            if cursor == count, try !refill() { break }
            let n = min(want - done, count - cursor)
            for c in 0..<channels {
                for i in 0..<n { planes[c][done + i] = output[channels * (cursor + i) + c] }
            }
            done += n
            cursor += n
        }
        position += Int64(done)
        buffer.frameLength = AVAudioFrameCount(done)
    }
}
