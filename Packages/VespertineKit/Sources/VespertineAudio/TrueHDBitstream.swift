//
// Vespertine: sending Dolby TrueHD to an AV receiver untouched (Dolby Atmos included, when the receiver decodes it).
// TrueHD doesn't fit an IEC 61937 burst frame by frame like Dolby Digital: its access units (1/1200 s each) are packed
// into MAT frames, 24 units' worth of time to a frame, and each MAT frame goes out as one burst of 61,440 bytes
// (IEC 61937-9). The layout follows FFmpeg's S/PDIF muxer (libavformat/spdifenc.c, LGPL-2.1-or-later), whose output
// the tests compare against byte for byte.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFoundation
import CVespertineDTS
import Foundation
import SFBAudioEngine

/// Dolby TrueHD access units, as they sit in a file or a container's packets.
public enum TrueHDUnits {
    /// A unit's length in bytes, from its first two bytes (four check bits, then twelve bits counting 16-bit words).
    static func length(_ bytes: [UInt8], at offset: Int) -> Int? {
        guard offset + 4 <= bytes.count else { return nil }
        let length = (Int(bytes[offset] & 0x0F) << 8 | Int(bytes[offset + 1])) * 2
        return length >= 4 ? length : nil
    }

    /// Whether the unit starts with a major sync (a point a decoder can start from): 0xF8726FBA for TrueHD.
    static func hasMajorSync(_ unit: [UInt8]) -> Bool {
        unit.count >= 10 && unit[4] == 0xF8 && unit[5] == 0x72 && unit[6] == 0x6F && unit[7] == 0xBA
    }

    /// The units in a packet (containers store one or several back to back). A tail that isn't a whole unit is left
    /// out, and `damaged` says so.
    public static func split(_ packet: [UInt8]) -> (units: [[UInt8]], damaged: Bool) {
        var units: [[UInt8]] = [], offset = 0
        while offset < packet.count {
            guard let length = length(packet, at: offset), offset + length <= packet.count else { return (units, true) }
            units.append(Array(packet[offset..<(offset + length)]))
            offset += length
        }
        return (units, false)
    }

    /// Samples in one access unit at `rate`: 40 at 44.1 and 48 kHz, 80 at twice that, 160 at four times.
    public static func samplesPerUnit(rate: Double) -> Int {
        let base = SampleRate.isFamily441(rate) ? 44_100.0 : 48_000.0
        return 40 * max(1, Int((rate / base).rounded()))
    }

    /// Whether `rate` is four times the base rate (176.4 or 192 kHz). A receiver that is decoding a 44.1 to 96 kHz stream
    /// can lose the signal for good when one of these follows in the same HDMI format (a Pioneer SC-81 does, every time
    /// after 48 kHz), so the two kinds never share an output session and the link is set up again between them.
    static func isQuadRate(_ rate: Double) -> Bool { samplesPerUnit(rate: rate) >= 160 }
}

/// Packs TrueHD access units into MAT frames (IEC 61937-9). A MAT frame is 61,424 bytes: a start code, the units, a
/// middle code at byte 30,708 and an end code in its last 16 bytes; a unit runs on across a code, or into the next
/// frame. Each unit starts where its timing word says it plays: 2,560 bytes after the one before it per 1/1200 s,
/// the space between filled with zeros, so the receiver's buffer runs neither dry nor over.
public struct MATFramer: Sendable {
    /// A MAT frame's bytes, and the burst that carries it (the preamble before, eight zero bytes after).
    public static let frameBytes = 61_424, burstBytes = 61_440
    /// Carrier bytes one access unit's time takes (at 48 kHz: 768,000 frames × 4 bytes / 1200 units a second).
    public static let bytesPerUnit = 2_560
    /// Access units' worth of time in one MAT frame.
    public static let unitsPerFrame = burstBytes / bytesPerUnit
    /// The burst's data type (Pc): MAT.
    static let dataType: UInt16 = 0x16

    static let startCode: [UInt8] = [0x07, 0x9E, 0x00, 0x03, 0x84, 0x01, 0x01, 0x01, 0x80, 0x00, 0x56, 0xA5, 0x3B, 0xF4, 0x81, 0x83,
                                     0x49, 0x80, 0x77, 0xE0]
    static let middleCode: [UInt8] = [0xC3, 0xC1, 0x42, 0x49, 0x3B, 0xFA, 0x82, 0x83, 0x49, 0x80, 0x77, 0xE0]
    static let endCode: [UInt8] = [0xC3, 0xC2, 0xC0, 0xC4, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x97, 0x11]
    static let middlePosition = 30_708
    /// Where each code sits in the frame, in order.
    static let codes: [(position: Int, bytes: [UInt8])] = [
        (0, startCode), (middlePosition, middleCode), (frameBytes - endCode.count, endCode),
    ]

    private var frame = [UInt8](repeating: 0, count: MATFramer.frameBytes)
    private var filled = 0
    /// Whether the frame being filled holds any of a unit yet (a frame of nothing but codes isn't worth sending).
    private var holdsData = false
    /// Samples per access unit, from the last major sync; 0 until one has arrived.
    private var samplesPerUnit = 0
    /// The last unit's size as the receiver counts it (the codes that fell inside it included), and its timing word.
    private var previousSize = 0
    private var previousTime: UInt16 = 0
    /// Units that began before the one before them had ended on the carrier (their timing left less room than their size),
    /// sent straight after it instead. Packing keeps every unit small enough that this stays 0.
    public private(set) var overlaps = 0

    public init() {}

    /// Starts over, as for a new stream (after a seek): the next unit starts a new MAT frame.
    public mutating func reset() { let overlaps = overlaps; self = MATFramer(); self.overlaps = overlaps }

    /// Adds one access unit; returns the MAT frames it completed (none, or one). Throws for a unit that can't be sent:
    /// cut short (`notAFrame`), before the stream's first major sync (`noSync`), or not TrueHD (`wrongCodec`).
    public mutating func add(_ unit: [UInt8]) throws(BurstError) -> [[UInt8]] {
        guard unit.count >= 10, TrueHDUnits.length(unit, at: 0) == unit.count else { throw .notAFrame }
        if unit[4] == 0xF8, unit[5] == 0x72, unit[6] == 0x6F {
            // A major sync: the rate. 0xBA is TrueHD; 0xBB is MLP (DVD-Audio), which isn't sent this way.
            guard unit[7] == 0xBA else { throw .wrongCodec }
            samplesPerUnit = 40 << Int((unit[8] >> 4) & 3)
        }
        guard samplesPerUnit > 0 else { throw .noSync }

        let time = UInt16(unit[2]) << 8 | UInt16(unit[3])
        var padding = 0
        if previousSize > 0 {
            // The unit starts as many bytes after the last one as the time between them takes on the carrier.
            let samples = Int(time &- previousTime)
            padding = samples * Self.bytesPerUnit / samplesPerUnit - previousSize
            // A jump in the timing (a splice, a damaged unit): no padding rather than a frame of zeros or a negative count.
            if padding < 0 { overlaps += 1 }
            if padding < 0 || padding >= Self.frameBytes / 2 { padding = 0 }
        }

        var done: [[UInt8]] = []
        var next = Self.codes.firstIndex { filled <= $0.position } ?? 0
        var size = unit.count, offset = 0
        while padding > 0 || offset < unit.count || Self.codes[next].position == filled {
            if Self.codes[next].position == filled {
                let code = Self.codes[next].bytes
                frame.replaceSubrange(filled..<(filled + code.count), with: code)
                filled += code.count
                var counted = code.count
                next += 1
                if next == Self.codes.count {
                    // The end code: this MAT frame is done. The gap up to the next frame's start counts as well.
                    next = 0
                    done.append(frame)
                    filled = 0; holdsData = false
                    counted += Self.burstBytes - Self.frameBytes
                }
                // A code is padding while padding is owed; the rest of it is part of this unit's size.
                let asPadding = min(padding, counted)
                padding -= asPadding
                size += counted - asPadding
            }
            if padding > 0 {
                let n = min(Self.codes[next].position - filled, padding)
                for i in filled..<(filled + n) { frame[i] = 0 }
                filled += n; padding -= n
                if padding > 0 { continue }   // up against a code
            }
            if offset < unit.count {
                let n = min(Self.codes[next].position - filled, unit.count - offset)
                frame.replaceSubrange(filled..<(filled + n), with: unit[offset..<(offset + n)])
                filled += n; offset += n
                if n > 0 { holdsData = true }
            }
        }
        previousSize = size
        previousTime = time
        return done
    }

    /// The end of the stream: the frame being filled, its remaining space zeros and its codes in place, or nil if it
    /// holds nothing. The framer is left as new.
    public mutating func finish() -> [UInt8]? {
        defer { reset() }
        guard holdsData else { return nil }
        for (position, code) in Self.codes where position >= filled {
            for i in filled..<position { frame[i] = 0 }
            frame.replaceSubrange(position..<(position + code.count), with: code)
            filled = position + code.count
        }
        return frame
    }

    /// The burst carrying one MAT frame: 30,720 16-bit words (61,440 bytes). Pd is the frame's length in bytes.
    public static func burst(_ frame: [UInt8]) throws(BurstError) -> [Int16] {
        guard frame.count == frameBytes else { throw .notAFrame }
        return try IEC61937.burst(type: dataType, payload: frame, lengthInBytes: true, period: burstBytes / 4)
    }
}

/// Where TrueHD access units come from.
protocol TrueHDUnitSource: AnyObject {
    /// The next access unit, or nil at the end.
    func next() throws -> [UInt8]?
    /// Positions at a unit a decoder can start from (a major sync) at or before `sample` where the file allows, and
    /// returns that unit's first sample.
    func seek(toSample sample: Int64) throws -> Int64
    var totalSamples: Int64 { get }
    var sampleRate: Double { get }
    /// Packets that weren't whole access units.
    var damagedPackets: Int { get }
}

/// TrueHD in Matroska (.mkv, .mka) and raw streams (.thd): the container's packets through FFmpeg's demuxers, undecoded.
final class FFmpegTrueHDSource: TrueHDUnitSource {
    private let decoder: FFmpegDecoder
    private var pending: [[UInt8]] = []
    private(set) var started = false
    private var packet = [UInt8](repeating: 0, count: 65_536)
    let sampleRate: Double
    private(set) var totalSamples: Int64
    private var unitsRead: Int64 = 0
    private var firstRestart: UInt16?
    private(set) var damagedPackets = 0
    private let samplesPerUnit: Int
    /// Placed by `start(near:)`: what is read from there on is not the whole stream, so it does not measure its length.
    private var placed = false
    /// Opened with its length measured by reading every packet, which leaves the demuxer an index of the whole stream (a
    /// raw one; a container has its own), and not opened again since.
    private(set) var indexed: Bool

    /// `knownSamples`: the length, already measured (a raw stream is otherwise read to its end to measure it).
    init(url: URL, stream: Int? = nil, knownSamples: Int64 = 0) throws {
        decoder = FFmpegDecoder(url: url, stream: stream)
        indexed = knownSamples <= 0
        try decoder.open(knownSamples: knownSamples)
        guard let handle = decoder.rawHandle, String(cString: nff_codec(handle)) == "truehd" else { throw SourceOpenerError.unsupported(url) }
        sampleRate = Double(nff_sample_rate(handle))
        totalSamples = nff_length(handle)
        samplesPerUnit = TrueHDUnits.samplesPerUnit(rate: sampleRate)
    }

    /// Reads one packet into `pending`; returns its time in samples (-1 unknown), or nil at the end.
    private func readPacket() throws -> Int64? {
        guard let handle = decoder.rawHandle else { return nil }
        started = true
        while true {
            if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            var sample: Int64 = -1
            let size = Int(nff_read_packet(handle, &packet, Int32(packet.count), &sample))
            if size == 0 {
                // A container duration can include a track offset or a longer neighbouring track.
                // Only count demuxed units, never a second delivery of the seek history.
                if damagedPackets == 0, !placed { totalSamples = unitsRead * Int64(samplesPerUnit) }
                return nil
            }
            if size == -1 { throw SourceOpenerError.unsupported(decoder.url) }
            // The demuxer reports the required capacity as a negative size.
            // Reject corrupt lengths before growing a packet buffer.
            guard size >= -(1 << 20) else { throw DTSError.decoding }
            if size < 0 { packet = [UInt8](repeating: 0, count: -size); continue }
            enqueue(Array(packet[0..<size]))
            return sample
        }
    }

    func enqueue(_ bytes: [UInt8]) {
        let (units, damaged) = TrueHDUnits.split(bytes)
        if damaged { damagedPackets += 1 }
        if unitsRead == 0, !placed, let first = units.first { firstRestart = TrueHDClock.restart(first) }
        unitsRead += Int64(units.count)
        pending += units
    }

    func next() throws -> [UInt8]? {
        while pending.isEmpty { guard try readPacket() != nil else { return nil } }
        return pending.removeFirst()
    }

    /// Positions at the major sync at or before `sample` through the demuxer's own index (for a raw stream, the one its
    /// length scan built on opening; for a container, its cues), not by reading the stream from its start, and returns that
    /// unit's first sample. The packets' times count the units the demuxer found, so a stream with units missing before
    /// `sample` can land a little off the sample clock of `seek(toSample:)`. nil where the packets carry no time, or no major
    /// sync is found within a few seconds before `sample`.
    func start(near sample: Int64) throws -> Int64? {
        guard let handle = decoder.rawHandle, sample >= 0 else { return nil }
        if !started { _ = try next() }
        guard let firstRestart else { return nil }
        let step = Int64(samplesPerUnit)
        for back in [Int64(4_800), 192_000] {
            if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            pending.removeAll(keepingCapacity: true)
            placed = true
            started = true
            guard nff_seek_packets(handle, max(0, sample - back)) else { return nil }
            var history: [[UInt8]] = []
            var anchor: Int64?
            var passed = false
            while history.count < 4096, !passed {
                guard let at = try readPacket() else { return nil }
                guard at >= 0 else { return nil }
                // Containers keep milliseconds: the unit's place on the 40-sample grid.
                var unitSample = (at + step / 2) / step * step
                let units = pending
                pending.removeAll(keepingCapacity: true)
                for (i, unit) in units.enumerated() {
                    if TrueHDUnits.hasMajorSync(unit) {
                        history.removeAll(keepingCapacity: true)
                        anchor = unitSample
                    }
                    if anchor != nil { history.append(unit) }
                    if unitSample + step > sample {
                        guard let anchor else { passed = true; break }
                        // A raw index skips lost units. Use the full render if its clock disagrees.
                        guard let first = history.first, let stamp = TrueHDClock.restart(first),
                              stamp &- firstRestart == UInt16(truncatingIfNeeded: anchor) else { return nil }
                        pending = history + units[(i + 1)...]
                        return anchor
                    }
                    unitSample += step
                }
            }
        }
        return nil
    }

    func seek(toSample sample: Int64) throws -> Int64 {
        if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
        pending.removeAll(keepingCapacity: true)
        damagedPackets = 0
        unitsRead = 0
        placed = false
        if started {
            try decoder.close()
            try decoder.open(knownSamples: totalSamples)
            indexed = false
        }
        // Keep only the most recent random access interval, including the
        // unread portion of the packet containing the requested sample.
        var history: [[UInt8]] = []
        let step = Int64(samplesPerUnit)
        var anchor: Int64 = 0, ordinal: Int64 = 0
        while let unit = try next() {
            if TrueHDUnits.hasMajorSync(unit) {
                history.removeAll(keepingCapacity: true)
                anchor = ordinal
            } else if history.isEmpty {
                throw DTSError.decoding
            }
            guard history.count < 4096 else { throw DTSError.decoding }
            history.append(unit)
            if ordinal >= max(0, sample) / step {
                pending = history + pending
                return anchor * step
            }
            ordinal += 1
        }
        return totalSamples
    }
}

/// Produces the IEC 61937 carrier for a TrueHD source: whole bursts of one MAT frame each, as 16-bit words. On a
/// two-channel carrier (768 kHz, or 705.6 for the 44.1 kHz family) a frame is two words; on an eight-channel one at a
/// quarter of that rate, eight: the same words in the same order either way. Positions are carrier frames.
/// A unit the framer refuses is left out (its time passes as padding) and counted in `concealedFrames`.
final class TrueHDBitstreamDecoder: NSObject, PCMDecoding, ConcealingDecoder {
    private let source: TrueHDUnitSource
    private let url: URL
    private var framer = MATFramer()
    private var pendingSamples: [Int16] = []    // carrier words not yet delivered
    private var position_: AVAudioFramePosition = 0
    private var done = false
    private var fromStart = true
    private var measuredLength: AVAudioFramePosition?
    /// Words per carrier frame (2 or 8), and carrier frames per stream sample.
    private let channels: Int
    private let framesPerUnit: Int64
    private let samplesPerUnit: Int64
    private(set) var isOpen = false
    private let outFormat: AVAudioFormat
    private var refused = 0
    var concealedFrames: Int { refused + source.damagedPackets }

    /// The carrier's sample rate on two channels for a stream at `rate`: 768 kHz, or 705.6 kHz for 44.1 kHz and its multiples.
    static func carrierRate(for rate: Double) -> Double { SampleRate.isFamily441(rate) ? 705_600 : 768_000 }

    init(url: URL, source: TrueHDUnitSource, channels: Int = 2) {
        self.url = url
        self.source = source
        self.channels = channels == 8 ? 8 : 2
        let rate = Self.carrierRate(for: source.sampleRate) * 2 / Double(self.channels)
        samplesPerUnit = Int64(TrueHDUnits.samplesPerUnit(rate: source.sampleRate))
        framesPerUnit = Int64(MATFramer.bytesPerUnit / 2 / self.channels)
        if self.channels == 2 {
            outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 2, interleaved: true)!
        } else {
            // Eight unnamed channels: the words aren't audio, and no layout must reorder them.
            let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 8)!
            var asbd = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                                                   mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                                   mBytesPerPacket: 16, mFramesPerPacket: 1, mBytesPerFrame: 16, mChannelsPerFrame: 8,
                                                   mBitsPerChannel: 16, mReserved: 0)
            outFormat = AVAudioFormat(streamDescription: &asbd, channelLayout: layout)!
        }
    }

    static func open(url: URL, stream: Int? = nil, channels: Int = 2) throws -> TrueHDBitstreamDecoder {
        let d = TrueHDBitstreamDecoder(url: url, source: try FFmpegTrueHDSource(url: url, stream: stream), channels: channels)
        try d.open()
        return d
    }

    var inputSource: InputSource { (try? InputSource(for: url)) ?? InputSource(data: Data()) }
    var sourceFormat: AVAudioFormat { outFormat }
    var processingFormat: AVAudioFormat { outFormat }
    var decodingIsLossless: Bool { true }     // the access units arrive untouched
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }
    var supportsSeeking: Bool { true }
    var position: AVAudioFramePosition { position_ }
    /// Whole bursts: the last MAT frame is sent in full, so the stream runs up to 20 ms past its last sample.
    var length: AVAudioFramePosition {
        if let measuredLength { return measuredLength }
        let units = (source.totalSamples + samplesPerUnit - 1) / samplesPerUnit
        let perBurst = Int64(MATFramer.unitsPerFrame)
        return (units + perBurst - 1) / perBurst * perBurst * framesPerUnit
    }

    func open() throws { isOpen = true }
    func close() throws { isOpen = false }

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DTSError.decoding }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        guard isOpen, buffer.format == processingFormat, let out = buffer.int16ChannelData?[0] else { throw DTSError.decoding }
        let want = Int(min(length, buffer.frameCapacity))
        while pendingSamples.count < want * channels, !done { try refill() }
        let n = min(want, pendingSamples.count / channels)
        if n > 0 {
            pendingSamples.withUnsafeBufferPointer { out.update(from: $0.baseAddress!, count: n * channels) }
        }
        pendingSamples.removeFirst(n * channels)
        buffer.frameLength = AVAudioFrameCount(n)
        position_ += AVAudioFramePosition(n)
    }

    /// A burst can't be entered partway (the receiver would find no preamble), so a seek lands on the start of a burst
    /// whose first unit a decoder can start from, at or before `frame`; `position` says where.
    func seek(to frame: AVAudioFramePosition) throws {
        let sample = max(0, frame) / framesPerUnit * samplesPerUnit
        let start = try source.seek(toSample: sample)
        pendingSamples.removeAll(); framer.reset(); done = false; refused = 0
        fromStart = start == 0
        position_ = start / samplesPerUnit * framesPerUnit
    }

    private func refill() throws {
        guard let unit = try source.next() else {
            if let last = framer.finish() { append(last) }
            // Unit timing can leave a partial burst after the nominal duration.
            if fromStart { measuredLength = position_ + Int64(pendingSamples.count / channels) }
            done = true
            return
        }
        do throws(BurstError) { for frame in try framer.add(unit) { append(frame) } }
        catch { refused += 1 }
    }

    private func append(_ frame: [UInt8]) {
        if let burst = try? MATFramer.burst(frame) { pendingSamples += burst }
    }
}
