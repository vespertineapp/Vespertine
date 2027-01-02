//
// Vespertine: the carrier for packed TrueHD ("Keep speakers in place"). One per output, running from the first packed song to
// the last: songs, gaps, pauses, seeks and changes of rate or channels go out inside it, so the HDMI link never changes
// format and the receiver never locks again.
//
//   session ring (PCM) ─▶ session render context ─▶ worker: 24-bit, TrueHD encoder, MAT frames ─▶ carrier ring ─▶ I/O proc
//                         (EQ, room, gain, fades)    (a thread of its own, ahead of the device)      (bursts)    (copies)
//
// The I/O proc is the usual `nrt_device_ioproc` on a render context of the carrier's own in 16-bit-word mode: it only copies
// words, as for TrueHD passthrough. Encoding, allocation, locks and logging all happen on the worker.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreAudio
import CVespertineRT
import Foundation
import os

final class TrueHDCarrier: @unchecked Sendable {
    /// The carrier's frames per access unit's time (2,560 bytes of two 16-bit words), and per burst.
    static let framesPerUnit = MATFramer.bytesPerUnit / 4
    static let framesPerBurst = MATFramer.burstBytes / 4
    /// Bursts kept ready ahead of the device: 60 ms, the worker's margin against being held up.
    static let readyBursts = 3
    /// Silence at the start of a new stream after a change of rate or channels, so the receiver's decoder has taken the new
    /// stream before the music starts.
    static let leadInSeconds = 0.1

    let deviceID: AudioObjectID
    let formatID: UInt32
    let carrierRate: Double
    /// Whether its streams run at 176.4 or 192 kHz: the two kinds never share a carrier (`TrueHDUnits.isQuadRate`).
    let quadRate: Bool
    let ring: OpaquePointer
    let context: OpaquePointer
    private var ioProcID: AudioDeviceIOProcID?
    private(set) var simulated: SimulatedOutput?
    /// The device's latency, safety offset and stream latency, in carrier frames.
    let latencyFrames: Int
    let bufferFrames: Int
    /// The words' byte order on the device.
    let swapped: Bool
    private var watch: CarrierWatch?
    var needsReadback: Bool { watch?.ready == false }

    /// Everything the worker and the engine thread share.
    private let lock = NSLock()
    private var attachment: Attachment?
    private var stream: Stream?
    /// The last stream's format, kept for silence between sessions.
    private var thread: Thread?
    private var cancelled = false
    private var failed = false
    private var emptyBatches = 0
    private static let failureLimit = 3
    var encodingFailed: Bool { lock.withLock { failed } }
    private let done = DispatchSemaphore(value: 0)
    /// Manual: no worker thread, `pump()` does its work (tests).
    private let manual: Bool
    /// Replaces a single encoder call on a simulated output.
    private var addUnit: (@Sendable (TrueHDPackStream, UnsafePointer<Int32>) throws -> [[Int16]])?
    /// Parked: no session attached since `parkedAt`; let go after `parkTimeout`.
    private var parkedAt: Date?
    static let parkTimeout: TimeInterval = 5
    /// Counters for the signal path and the tests.
    private(set) var stats = Stats()

    struct Stats {
        var unitsEncoded = 0
        var bursts = 0
        var streams = 0
        var oversize = 0
        var refused = 0
        var overlaps = 0
        var clipped = 0
        var encodeErrors = 0
        var largestUnit = 0
        var largestFIFO = 0
        var checkFailures = 0
        /// Bursts that found no room in the ring (never expected; counted so a test would see one).
        var droppedBursts = 0
        /// Times the device ran out of bursts (the worker fell behind) and the stream started again.
        var gaps = 0
        /// Seconds the worker spent working, and the audio time it made.
        var workSeconds = 0.0
        var audioSeconds = 0.0
    }

    /// One TrueHD stream in the carrier: its format, encoder and where it starts on the carrier.
    fileprivate final class Stream {
        let pack: TrueHDStream
        let encoder: TrueHDPackStream
        /// Encoder-input frames so far, and the carrier frame the stream's first burst starts at (nil until written).
        var frames: Int64 = 0
        var startCarrier: UInt64?
        /// Units of silence still to go first (a new stream's lead-in).
        var leadIn = 0
        init(pack: TrueHDStream) throws {
            self.pack = pack
            encoder = try TrueHDPackStream(rate: pack.rate, channels: pack.channels)
        }
    }

    /// A stream's format: its rate and channels.
    struct TrueHDStream: Hashable { var rate: Double; var channels: Int }

    /// A session's PCM feeding the carrier: its ring and render context, and the record that turns the carrier's read
    /// position back into the ring's (`heardRead`).
    final class Attachment: @unchecked Sendable {
        let ring: OpaquePointer
        let context: OpaquePointer
        let format: TrueHDStream
        fileprivate(set) weak var carrier: TrueHDCarrier?
        /// Consuming the ring (the session is started).
        fileprivate var running = false
        /// Chunks rendered: the stream's encoder-input frame after each, and the ring's read position after it.
        fileprivate var chunks: [(frame: Int64, read: UInt64)] = []
        /// The stream's encoder-input frame where this attachment began (before it, the ring's position is `baseRead`).
        fileprivate var startFrame: Int64 = 0
        fileprivate var baseRead: UInt64 = 0
        fileprivate var stream: Stream?
        fileprivate var scratch: [Float] = []
        fileprivate var words: [Int32] = []

        init(ring: OpaquePointer, context: OpaquePointer, format: TrueHDStream) {
            self.ring = ring
            self.context = context
            self.format = format
        }

        /// The ring position that is being heard: the carrier's read position, as stream time, through the chunks rendered.
        var heardRead: UInt64 { carrier?.heard(self) ?? nrt_ring_total_read(ring) }
        func start() { carrier?.setRunning(self, true) }
        func stop() { carrier?.setRunning(self, false) }
        /// Drops what the ring holds and what room correction remembers (a seek or skip), with the worker held off.
        func flush() { carrier?.flush(self) }
    }

    // MARK: Opening

    /// Serialize taking a parked device with the end of its timeout, including restoration and release.
    /// The worker never waits for this lock. Shutdown can therefore join it while holding the lock.
    private static let lifecycle = NSRecursiveLock()
    nonisolated(unsafe) private static var open: [AudioObjectID: TrueHDCarrier] = [:]

    static func carrier(on deviceID: AudioObjectID, pack: TrueHDPack, rate: Double) throws -> TrueHDCarrier {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        guard DeviceControl.acquireHog(deviceID) else {
            throw CoreAudioError(kAudioHardwareIllegalOperationError, String(localized: "Bitstream requires exclusive, bit-transparent output"))
        }
        if let running = open[deviceID] {
            if running.formatID == pack.formatID, abs(running.carrierRate - pack.carrierRate) < 0.5,
               running.quadRate == TrueHDUnits.isQuadRate(rate), running.stillCarries(), running.reserve() { return running }
            running.shutdown(restore: false)
        }
        do {
            let carrier = try TrueHDCarrier(deviceID: deviceID, pack: pack, first: TrueHDStream(rate: rate, channels: pack.channels))
            open[deviceID] = carrier
            return carrier
        } catch {
            DeviceControl.releaseHog(deviceID)
            throw error
        }
    }

    private func reserve() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return false }
        parkedAt = nil
        return true
    }

    static func release(deviceID: AudioObjectID, restore: Bool) {
        lifecycle.withLock { open[deviceID]?.shutdown(restore: restore) }
    }

    static func running(on deviceID: AudioObjectID) -> TrueHDCarrier? { lifecycle.withLock { open[deviceID] } }

    private init(deviceID: AudioObjectID, pack: TrueHDPack, first: TrueHDStream) throws {
        self.deviceID = deviceID
        formatID = pack.formatID
        carrierRate = pack.carrierRate
        quadRate = TrueHDUnits.isQuadRate(first.rate)
        manual = false
        let streams = DeviceQuery.outputStreams(deviceID)
        // What the device was set to before Vespertine changed it, so quitting can put it back.
        DeviceRestore.remember(deviceID)
        var ready = false
        defer { if !ready { DeviceControl.restoreLinearPCM(deviceID) } }
        try DeviceControl.applyEncodedFormat(pack.formatID, device: deviceID, stream: streams.count == 1 ? streams.first : nil, rate: pack.carrierRate, channels: 2,
                                             trueHDRate: first.rate)
        guard let stream = streams.first,
              let physical = try? HAL.get(stream, .global(kAudioStreamPropertyPhysicalFormat), initial: AudioStreamBasicDescription()),
              let virtual = try? HAL.get(stream, .global(kAudioStreamPropertyVirtualFormat), initial: AudioStreamBasicDescription()),
              OutputSession.carries(pack.formatID, physical: physical, virtual: virtual, rate: pack.carrierRate, channels: 2) else {
            throw CoreAudioError(DeviceControl.switchTimedOut, String(localized: "Bitstream requires exclusive, bit-transparent output"))
        }
        swapped = virtual.mFormatFlags & kAudioFormatFlagIsBigEndian != 0
        let buffer = (try? HAL.get(deviceID, .global(kAudioDevicePropertyBufferFrameSize), initial: UInt32(512))) ?? 512
        bufferFrames = Int(buffer)
        watch = try CarrierWatch(device: deviceID, streams: streams, frames: buffer)
        let deviceLatency = (try? HAL.get(deviceID, .output(kAudioDevicePropertyLatency), initial: UInt32(0))) ?? 0
        let safetyOffset = (try? HAL.get(deviceID, .output(kAudioDevicePropertySafetyOffset), initial: UInt32(0))) ?? 0
        let streamLatency = (try? HAL.get(stream, .global(kAudioStreamPropertyLatency), initial: UInt32(0))) ?? 0
        latencyFrames = Int(deviceLatency) + Int(safetyOffset) + Int(streamLatency)
        guard let ring = nrt_ring_create(UInt32(Self.framesPerBurst * 8), 2) else {
            throw CoreAudioError(-1, String(localized: "allocate ring buffer", comment: "Followed by “failed: <error code>”."))
        }
        guard let context = nrt_context_create(ring, max(buffer * 2, 4096)) else {
            nrt_ring_destroy(ring)
            throw CoreAudioError(-1, String(localized: "allocate render context", comment: "Followed by “failed: <error code>”."))
        }
        self.ring = ring
        self.context = context
        if let watch { nrt_context_guard_carrier(context, watch.gate, buffer) }
        nrt_context_set_words16(context, true, swapped)
        // Silence until the first burst is ready is expected, not an underrun.
        nrt_context_set_draining(context, true)
        // The first bursts are ready before the device starts.
        lock.lock(); startStreamLocked(first, leadIn: 0); fillLocked(); lock.unlock()
        guard !failed else { throw TrueHDPackError.encoder }
        guard stillCarries() else {
            throw CoreAudioError(kAudioHardwareIllegalOperationError, String(localized: "Bitstream requires exclusive, bit-transparent output"))
        }
        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcID(deviceID, nrt_device_ioproc, UnsafeMutableRawPointer(context), &procID)
        guard status == noErr, let procID else {
            throw CoreAudioError(status, "AudioDeviceCreateIOProcID")
        }
        ioProcID = procID
        let started = AudioDeviceStart(deviceID, procID)
        guard started == noErr else {
            AudioDeviceDestroyIOProcID(deviceID, procID)
            throw CoreAudioError(started, "AudioDeviceStart")
        }
        ready = true
        startWorker()
    }

    /// Tests: a carrier with no device. `SimulatedOutput` stands in for the device at the carrier's rate (paced, or `held`
    /// and advanced by the test); with `manual`, there is no worker thread and the test calls `pump()`.
    init(simulating pack: TrueHDPack, rate: Double, bufferFrames: Int = 512, manual: Bool = false,
         addUnit: (@Sendable (TrueHDPackStream, UnsafePointer<Int32>) throws -> [[Int16]])? = nil) throws {
        self.addUnit = addUnit
        deviceID = 0
        formatID = pack.formatID
        carrierRate = pack.carrierRate
        quadRate = TrueHDUnits.isQuadRate(rate)
        self.manual = manual
        swapped = false
        latencyFrames = 0
        self.bufferFrames = bufferFrames
        guard let ring = nrt_ring_create(UInt32(Self.framesPerBurst * 8), 2),
              let context = nrt_context_create(ring, UInt32(max(bufferFrames * 2, 4096))) else { throw CoreAudioError(-1, "allocate ring buffer") }
        self.ring = ring
        self.context = context
        nrt_context_set_words16(context, true, false)
        nrt_context_set_draining(context, true)
        lock.lock(); startStreamLocked(TrueHDStream(rate: rate, channels: pack.channels), leadIn: 0); fillLocked(); lock.unlock()
        let output = SimulatedOutput(context: context, channels: 2, rate: carrierRate, bufferFrames: bufferFrames)
        output.held = manual
        output.start()
        simulated = output
        if !manual { startWorker() }
    }

    deinit {
        nrt_context_destroy(context)
        nrt_ring_destroy(ring)
    }

    private func startWorker() {
        let thread = Thread { [unowned self] in self.work() }
        thread.name = "Vespertine TrueHD packing"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
    }

    /// Whether the device is still in the carrier's format (another app, or the receiver, can change it).
    func stillCarries() -> Bool {
        guard isAlive else { return false }
        guard simulated == nil else { return true }
        return watch?.verify { formatMatches() } == true
    }

    private func formatMatches() -> Bool {
        guard DeviceControl.hogOwner(deviceID) == getpid() else { return false }
        let streams = DeviceQuery.outputStreams(deviceID)
        guard streams.count == 1, let stream = streams.first,
              let physical = try? HAL.get(stream, .global(kAudioStreamPropertyPhysicalFormat), initial: AudioStreamBasicDescription()),
              let virtual = try? HAL.get(stream, .global(kAudioStreamPropertyVirtualFormat), initial: AudioStreamBasicDescription()) else { return false }
        return swapped == (virtual.mFormatFlags & kAudioFormatFlagIsBigEndian != 0)
            && OutputSession.carries(formatID, physical: physical, virtual: virtual, rate: carrierRate, channels: 2)
    }

    private(set) var isShutDown = false
    /// Running: not stopped, and not stopping by itself after the park timeout.
    var isAlive: Bool { lock.lock(); defer { lock.unlock() }; return !cancelled && !isShutDown }

    /// Stops the device's I/O and the worker. `restore`: put the device back on linear PCM (it is let go, or left idle).
    func shutdown(restore: Bool, release: () -> Void = {}) {
        Self.lifecycle.lock()
        defer { Self.lifecycle.unlock() }
        lock.lock()
        guard !isShutDown else { lock.unlock(); return }
        isShutDown = true
        cancelled = true
        attachment?.carrier = nil
        attachment = nil
        lock.unlock()
        if thread != nil { done.wait() }
        if let simulated { simulated.shutdown() }
        if let ioProcID {
            AudioDeviceStop(deviceID, ioProcID)
            AudioDeviceDestroyIOProcID(deviceID, ioProcID)
            self.ioProcID = nil
        }
        if restore, simulated == nil { DeviceControl.restoreLinearPCM(deviceID) }
        if Self.open[deviceID] === self { Self.open[deviceID] = nil }
        release()
    }

    // MARK: Sessions

    /// Attaches a session's ring and render context. The stream carries on when its format is the same; otherwise the
    /// stream in the carrier is ended (the encoder's last units and the last MAT frame go out) and a new one starts with
    /// `leadInSeconds` of silence.
    func attach(ring: OpaquePointer, context: OpaquePointer, rate: Double, channels: Int) -> Attachment {
        let a = Attachment(ring: ring, context: context, format: TrueHDStream(rate: rate, channels: channels))
        lock.lock()
        defer { lock.unlock() }
        attachment?.carrier = nil
        a.carrier = self
        parkedAt = nil
        if stream?.pack != a.format {
            endStreamLocked()
            startStreamLocked(a.format, leadIn: stats.streams > 0 ? Self.leadInSeconds : 0)
        }
        a.stream = stream
        a.startFrame = stream?.frames ?? 0
        a.baseRead = nrt_ring_total_read(ring)
        attachment = a
        return a
    }

    /// The session is done with the carrier. `release`: the output is let go or left idle (stop, end of queue, another
    /// output): the carrier stops and the device goes back to linear PCM. Otherwise it keeps sending silence for the next
    /// session (the next song, at another rate or channel count), and stops by itself after `parkTimeout` without one.
    func detach(_ a: Attachment, release: Bool, releaseHog: Bool) {
        Self.lifecycle.lock()
        defer { Self.lifecycle.unlock() }
        lock.lock()
        guard attachment === a else { lock.unlock(); return }
        attachment = nil
        parkedAt = Date()
        a.carrier = nil
        lock.unlock()
        if release {
            shutdown(restore: true) {
                if releaseHog, simulated == nil { DeviceControl.releaseHog(deviceID) }
            }
        }
    }

    fileprivate func setRunning(_ a: Attachment, _ running: Bool) {
        lock.lock(); a.running = running; lock.unlock()
    }

    fileprivate func flush(_ a: Attachment) {
        lock.lock()
        defer { lock.unlock() }
        a.running = false
        nrt_context_cancel_discard(a.context)
        nrt_ring_reset(a.ring)
        nrt_context_reset_history(a.context)
        a.chunks.removeAll()
        a.baseRead = 0
        a.startFrame = a.stream?.frames ?? 0
    }

    /// The ring position heard: the carrier's read position, less the stream's start, as encoder-input frames (one unit
    /// later: a decoder gives out a unit one unit after it has it), through the chunks rendered since.
    fileprivate func heard(_ a: Attachment) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        guard let stream = a.stream, let start = stream.startCarrier else { return a.baseRead }
        let read = nrt_ring_total_read(ring)
        let spu = Int64(stream.encoder.samplesPerUnit)
        let carrierFrames = Int64(read) - Int64(start) - Int64(MATFramer.startCode.count / 4)
        let frame = carrierFrames * spu / Int64(Self.framesPerUnit) - spu
        guard frame > a.startFrame else { return a.baseRead }
        var previous = (frame: a.startFrame, read: a.baseRead)
        for chunk in a.chunks {
            if frame < chunk.frame {
                // Within this chunk: as far into it as the music went (what the ring held of it).
                let into = UInt64(frame - previous.frame)
                return min(previous.read + into, chunk.read)
            }
            previous = chunk
        }
        return previous.read
    }

    // MARK: The worker

    private func work() {
        while true {
            lock.lock()
            if cancelled { lock.unlock(); break }
            let wrote = fillLocked()
            let parkedTooLong = attachment == nil && parkedAt.map { Date().timeIntervalSince($0) > Self.parkTimeout } ?? false
            // No session came back for it: it stops (a session can no longer attach) and lets the device go, as stopping
            // playback would have.
            let abandoned = parkedTooLong || (failed && attachment == nil)
            if abandoned { cancelled = true }
            lock.unlock()
            if abandoned {
                DispatchQueue.global().async { [self] in
                    shutdown(restore: true) { if simulated == nil { DeviceControl.releaseHog(deviceID) } }
                }
                break
            }
            if !wrote { usleep(2_000) }
        }
        done.signal()
    }

    /// Tests with a manual carrier: does what the worker would, once (fills the ring up to `readyBursts`).
    @discardableResult
    func pump() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return fillLocked()
    }

    /// Encodes until `readyBursts` bursts are waiting for the device. Whole bursts only go into the ring, so the device never
    /// gets part of one (it gets zeros between bursts if the worker falls behind, which IEC 61937 allows).
    @discardableResult
    private func fillLocked() -> Bool {
        guard !cancelled else { return false }
        var wrote = false
        var batches = 0
        // The device ran out of bursts: the worker fell behind by more than the ready ones, and the receiver heard a gap
        // (zeros between whole bursts, never part of one). The stream so far is finished and a new one starts at a major
        // sync, so the receiver's decoder starts again cleanly rather than on units that arrive late.
        if nrt_context_take_underruns(context) > 0, stream?.startCarrier != nil { restartLocked() }
        while !cancelled, batches < Self.readyBursts + Self.failureLimit,
              Int(nrt_ring_readable(ring)) < Self.framesPerBurst * Self.readyBursts,
              Int(nrt_ring_writable(ring)) >= Self.framesPerBurst * 2 {
            guard let stream else { break }
            let began = Date()
            batches += 1
            let before = stats.bursts
            encodeLocked(stream, units: MATFramer.unitsPerFrame)
            stats.workSeconds += Date().timeIntervalSince(began)
            if stats.bursts == before {
                // Encoder lookahead can delay the first burst. It cannot consume PCM indefinitely.
                emptyBatches += 1
                if emptyBatches >= Self.failureLimit { failLocked() }
            } else {
                emptyBatches = 0
                wrote = true
            }
        }
        return wrote
    }

    private func failLocked() {
        failed = true
        cancelled = true
    }

    private func startStreamLocked(_ format: TrueHDStream, leadIn: Double) {
        guard !cancelled else { return }
        emptyBatches = 0
        for _ in 0..<Self.failureLimit {
            do {
                let s = try Stream(pack: format)
                stream = s
                stats.streams += 1
                s.leadIn = Int((leadIn * format.rate / Double(s.encoder.samplesPerUnit)).rounded(.up))
                if unitLog != nil { s.encoder.keptUnits = [] }
                return
            } catch { stats.encodeErrors += 1 }
        }
        failLocked()
    }

    /// After a gap: the stream ends as at a change of format, and the same format starts again with no lead-in. The
    /// session's samples the encoder held go out at the end of the old stream, so none are lost; the time shown runs up
    /// to 40 ms ahead while those last bursts play.
    private func restartLocked() {
        guard let old = stream else { return }
        stats.gaps += 1
        endStreamLocked()
        startStreamLocked(old.pack, leadIn: 0)
        if let a = attachment, a.format == old.pack {
            a.stream = stream
            a.startFrame = stream?.frames ?? 0
            a.baseRead = nrt_ring_total_read(a.ring)
            a.chunks = []
        }
    }

    /// Ends the stream: what the encoder holds, then the last MAT frame, all into the ring (waiting for room if need be).
    private func endStreamLocked() {
        guard let s = stream else { return }
        stream = nil
        do {
            let tail = try s.encoder.finish()
            if s.encoder.oversize > 0 || s.encoder.refused > 0 { failLocked() }
            else { write(tail, stream: s) }
        } catch {
            stats.encodeErrors += 1
            failLocked()
        }
        record(s)
    }

    /// Renders `units` access units' worth from the attached session (silence when none is attached or it isn't started),
    /// quantises them to 24 bits once, encodes and frames them.
    private func encodeLocked(_ s: Stream, units: Int) {
        let spu = s.encoder.samplesPerUnit, channels = s.pack.channels
        let frames = spu * units
        let a = s.leadIn > 0 ? nil : attachment.flatMap { $0.running && $0.format == s.pack ? $0 : nil }
        s.leadIn = max(0, s.leadIn - units)
        if a == nil, let idle = attachment, idle.format == s.pack {
            // Not consuming: the heard position stays where the ring is.
            idle.chunks.append((s.frames + Int64(frames), nrt_ring_total_read(idle.ring)))
            trim(idle)
        }
        var words = a?.words ?? []
        if words.count < frames * channels { words = [Int32](repeating: 0, count: frames * channels) }
        if let a {
            if a.scratch.count < frames * channels { a.scratch = [Float](repeating: 0, count: frames * channels) }
            a.scratch.withUnsafeMutableBufferPointer { nrt_context_render_interleaved(a.context, $0.baseAddress!, UInt32(frames), UInt32(channels)) }
            var clipped = 0
            for i in 0..<(frames * channels) { words[i] = TrueHDPacking.quantise(a.scratch[i], clipped: &clipped) }
            stats.clipped += clipped
            a.chunks.append((s.frames + Int64(frames), nrt_ring_total_read(a.ring)))
            trim(a)
        } else {
            for i in 0..<(frames * channels) { words[i] = 0 }
        }
        var bursts: [[Int16]] = []
        words.withUnsafeBufferPointer { p in
            for u in 0..<units {
                let input = p.baseAddress! + u * spu * channels
                do { bursts += try addUnit?(s.encoder, input) ?? s.encoder.add(input) }
                catch {
                    stats.encodeErrors += 1
                    // The encoder may already have consumed the input. Never frame a stream with a missing unit.
                    failLocked()
                    break
                }
                if s.encoder.oversize > 0 || s.encoder.refused > 0 { failLocked(); break }
            }
        }
        a?.words = words
        s.frames += Int64(frames)
        stats.audioSeconds += Double(frames) / s.pack.rate
        if !failed { write(bursts, stream: s) }
        record(s)
    }

    /// Keeps the chunk record short: only what the carrier hasn't played yet, and the one before.
    private func trim(_ a: Attachment) {
        if a.chunks.count > 64 {
            let heardFrame = a.chunks[a.chunks.count - 64].frame
            a.startFrame = heardFrame
            a.baseRead = a.chunks[a.chunks.count - 64].read
            a.chunks.removeFirst(a.chunks.count - 63)
        }
    }

    private func write(_ bursts: [[Int16]], stream s: Stream) {
        for burst in bursts {
            var floats = [Float](repeating: 0, count: burst.count)
            for i in burst.indices { floats[i] = Float(burst[i]) / 32_768 }
            if s.startCarrier == nil { s.startCarrier = nrt_ring_total_written(ring) }
            // Whole bursts only. The ring holds 8; the worker keeps at most 4 in it, and the end of a stream adds at most 2.
            guard Int(nrt_ring_writable(ring)) >= burst.count / 2 else { stats.droppedBursts += 1; failLocked(); return }
            _ = floats.withUnsafeBufferPointer { nrt_ring_write(ring, $0.baseAddress!, UInt32(burst.count / 2)) }
            stats.bursts += 1
        }
        if !bursts.isEmpty { nrt_context_set_draining(context, false) }
    }

    private func record(_ s: Stream) {
        if unitLog != nil, let units = s.encoder.keptUnits, !units.isEmpty {
            if unitLog!.last?.format == s.pack, unitLog!.last?.stream === s { unitLog![unitLog!.count - 1].units += units }
            else { unitLog!.append((s.pack, s, units)) }
            s.encoder.keptUnits = []
        }
        stats.unitsEncoded = s.encoder.unitsIn
        stats.oversize = max(stats.oversize, s.encoder.oversize)
        stats.refused = max(stats.refused, s.encoder.refused)
        stats.overlaps = max(stats.overlaps, s.encoder.overlaps)
        stats.largestUnit = max(stats.largestUnit, s.encoder.check.largestUnit)
        stats.largestFIFO = max(stats.largestFIFO, s.encoder.check.largestFIFO)
        let c = s.encoder.check
        if c.units > 0, !(c.overDeclared == 0 && c.over18 == 0 && c.fifoOverflows == 0 && c.underflows == 0 && c.syncGaps == 0 && c.malformed == 0) {
            stats.checkFailures = 1
        }
    }

    /// The counters, read from another thread.
    var statistics: Stats { lock.lock(); defer { lock.unlock() }; return stats }
    /// The stream being sent (tests).
    var streamFormat: TrueHDStream? { lock.lock(); defer { lock.unlock() }; return stream?.pack }
    /// Tests: every unit sent from the next stream on, stream by stream.
    private var unitLog: [(format: TrueHDStream, stream: Stream, units: [[UInt8]])]?
    func keepUnits() { lock.lock(); unitLog = []; stream?.encoder.keptUnits = []; lock.unlock() }
    func keptStreams() -> [(format: TrueHDStream, units: [[UInt8]])] {
        lock.lock(); defer { lock.unlock() }
        if let s = stream { record(s) }
        return (unitLog ?? []).map { ($0.format, $0.units) }
    }
    /// Tests: the check of the stream being sent.
    var currentCheck: TrueHDStreamCheck? { lock.lock(); defer { lock.unlock() }; return stream?.encoder.check }
}
