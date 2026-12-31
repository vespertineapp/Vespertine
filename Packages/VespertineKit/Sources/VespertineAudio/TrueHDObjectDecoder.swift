// SPDX-License-Identifier: GPL-3.0-or-later
// TrueHD presentation 3. The local renderer and the receiver path use separate
// packet readers, so the latter still carries the original access units.
import AVFAudio
import CVespertineDTS
import Foundation
import SFBAudioEngine

final class TrueHDObjectDecoder: NSObject, SceneMixDecoding, SceneRecoveryReporting, ConcealingDecoder {
    let url: URL
    let stream: Int?
    private let source: FFmpegTrueHDSource
    private var handle: OpaquePointer?
    private static let layout = ImmersiveLayout.surround714
    private static let channels = layout.roles.count
    private var recovery: SceneRecovery?
    var canCompare: Bool { recovery?.canCompare == true }
    let comparison = SceneComparison(layout: .surround714)
    var handoffs: SceneHandoffs { recovery?.handoffs ?? SceneHandoffs() }
    var concealedFrames: Int { recovery?.concealedFrames ?? 0 }
    private var clock = TrueHDClock()
    private var lastExtraBytes = 0
    private var measuredLength: Int64?
    private var samples: [Float] = []
    private var count = 0
    private var objects = [Float](repeating: 0, count: 40 * TrueHDObjectDecoder.channels)
    private var cursor = 0
    private var needsRestart = false
    private var atEnd = false
    let processingFormat = TrueHDObjectDecoder.layout.format
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { (try? InputSource(for: url)) ?? InputSource(data: Data()) }
    var isOpen: Bool { handle != nil }
    var decodingIsLossless: Bool { false }  // The speaker mix is processed.
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }
    var length: AVAudioFramePosition { measuredLength ?? source.totalSamples + clock.missing }
    private(set) var position: AVAudioFramePosition = 0

    init(url: URL, stream: Int?) throws {
        self.url = url
        self.stream = stream
        source = try FFmpegTrueHDSource(url: url, stream: stream)
    }

    deinit { try? close() }

    func open() throws {
        guard !isOpen else { return }
        guard source.sampleRate == 48_000, length > 0 else { throw DTSError.decoding }
        try restart()
    }

    func close() throws {
        if let handle { vthd_close(handle) }
        handle = nil
        recovery = nil
        comparison.reset()
    }

    private func restart() throws {
        try close()
        atEnd = false
        clock = TrueHDClock()
        lastExtraBytes = 0
        recovery = try SceneRecovery(trueHD: true, layout: Self.layout)
        let actual = try source.seek(toSample: 0)
        guard actual == 0, let session = vthd_open() else { throw DTSError.decoding }
        handle = session
        position = actual
        // A profile flag alone does not establish a playable presentation.
        // Require decoded objects with metadata at the first major sync.
        do {
            guard try refill() else { throw DTSError.decoding }
        } catch {
            try close()
            throw error
        }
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
                let intact = gap == 0 && source.damagedPackets == 0 && (10...8190).contains(unit.count)
                    && validObjectSubstream(unit, requireCheck: recovery.onBed)
                if intact, sync, recovery.canTry, let candidate = vthd_open() {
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

    func seek(to frame: AVAudioFramePosition) throws {
        // A raw duration scan counts only the packets that survived. The
        // restart clock can put missing samples back during this very seek.
        guard isOpen, frame >= 0, measuredLength.map({ frame <= $0 }) ?? true else { throw DTSError.decoding }
        if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
        if frame == measuredLength { position = frame; cursor = count; atEnd = true; return }
        // Trims persist across major syncs and can predate any fixed preroll.
        // A forward seek may continue the current verified timeline.
        if frame < position || needsRestart || atEnd { try restart() }
        if comparison.active { return try replayMix(to: frame) }
        while position < frame {
            if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            if cursor == count, try !refill() { throw DTSError.decoding }
            let n = min(Int(frame - position), count - cursor)
            cursor += n
            position += Int64(n)
        }
    }

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DTSError.decoding }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        guard isOpen, buffer.format == processingFormat, let planes = buffer.floatChannelData else { throw DTSError.decoding }
        guard !atEnd else { return }
        // Continue through the final access unit even when a coarse container clock
        // rounds its end down. The demuxer records the actual duration at EOF.
        let want = min(Int(length), Int(buffer.frameCapacity))
        if comparison.active, let recovery {
            let done = try comparison.read(into: planes, frames: want, position: position) { limit in
                if cursor == count, try !refill() { return false }
                let n = min(limit, count - cursor)
                guard try recovery.supply(comparison, primary: samples, cursor: cursor, frames: n) else { return false }
                cursor += n
                return true
            }
            position += Int64(done)
            buffer.frameLength = AVAudioFrameCount(done)
            return
        }
        var done = 0
        while done < want {
            if cursor == count, try !refill() { atEnd = true; break }
            let n = min(want - done, count - cursor)
            for c in 0..<Self.channels {
                for i in 0..<n { planes[c][done + i] = samples[Self.channels * (cursor + i) + c] }
            }
            done += n
            cursor += n
        }
        position += Int64(done)
        buffer.frameLength = AVAudioFrameCount(done)
    }
}

/// The input timing word describes delivery to a receiver and varies even on
/// intact tracks. The restart header carries the output sample modulo 65536.
/// Only bridge short, whole-unit forward jumps. A splice can reset the clock.
private struct TrueHDClock {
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

    private static func restart(_ unit: [UInt8]) -> UInt16? {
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
