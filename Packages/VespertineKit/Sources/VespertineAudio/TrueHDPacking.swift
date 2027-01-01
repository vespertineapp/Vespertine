//
// Vespertine: "Keep speakers in place": what Vespertine plays, packed losslessly into Dolby TrueHD for an HDMI receiver.
// Plain PCM over some HDMI links starts on the wrong speakers after a format change (the channels rotated by a random number
// of slots; see docs/DEVICES.md). An encoded stream names its own speakers, so the receiver puts each one in place. The
// rendered PCM (after ReplayGain, the equalizer, room correction, volume, balance and transitions) is quantised once to 24
// bits, encoded by FFmpeg's TrueHD encoder (libavcodec/mlpenc.c, with the patch in scripts/patches), framed in MAT frames
// and sent in IEC 61937 bursts on the output's TrueHD format, as TrueHD passthrough is.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreAudio
import CVespertineDTS
import Foundation
import VespertineChannels

/// How a plan's PCM goes out packed: the output's TrueHD format (two 16-bit words a frame at `carrierRate`) and the
/// stream's channels (2, or 6 for 5.1 as L R C LFE Ls Rs).
public struct TrueHDPack: Sendable, Hashable {
    public var formatID: UInt32
    public var carrierRate: Double
    public var channels: Int

    public init(formatID: UInt32, carrierRate: Double, channels: Int) {
        self.formatID = formatID
        self.carrierRate = carrierRate
        self.channels = channels
    }
}

public enum TrueHDPacking {
    /// TrueHD's own limit on an access unit's rate (Dolby TrueHD high-level bitstream description, §2.7).
    public static let peakBitsPerSecond = 18_000_000
    /// The decoder's input buffer the stream is checked against (the same document's minimum FIFO).
    public static let decoderFIFOBytes = 120_000
    /// Access units between major syncs (a point a decoder can start from): the fewest the format allows, so the encoder
    /// holds back as little as it can (8 units: 6.7 ms at 48 kHz).
    public static let syncInterval = 8
    /// The 5.1 stream's channel order (FFmpeg's 5.1: the side pair, which TrueHD names Ls and Rs).
    public static let fiveOneLabels: [AudioChannelLabel] = [kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center,
                                                           kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround]

    /// The peak the stream's headers declare, in bits a second, as a decoder reads it back (the encoder codes it in 1/16 bit
    /// per sample, rounded down; `ff_mlp_read_major_sync`).
    public static func declaredPeak(rate: Double) -> Int {
        let r = Int(rate.rounded())
        let coded = ((peakBitsPerSecond << 4) - 8) / r
        return (coded * r + 8) >> 4
    }

    /// The largest access unit that stays within the declared peak: 8 × bytes × rate / samples per unit, in whole 16-bit
    /// words. 1,874 bytes at 48 and 96 kHz, 1,872 at 192 kHz, 2,040 at 44.1 kHz. Far inside a MAT frame's 2,560 bytes
    /// per unit, so units never overlap there.
    public static func maxUnitBytes(rate: Double) -> Int {
        let unitsPerSecond = rate / Double(TrueHDUnits.samplesPerUnit(rate: rate))
        return Int(Double(declaredPeak(rate: rate)) / 8 / unitsPerSecond) & ~1
    }

    /// The rate a song at `rate` is packed at. Its own where the format has it (44.1 kHz and its multiples only with a
    /// 705.6 kHz carrier), else the lowest of 48, 96 and 192 kHz at or above it. At 96 kHz, 80 samples of six raw
    /// 24-bit channels and four matrix bits per sample take 1,480 bytes, leaving room for headers inside 1,874.
    /// At 192 kHz the payload alone can take 2,960 bytes, so 5.1 is converted to 96 or 88.2 kHz from the start.
    public static func packedRate(source rate: Double, channels: Int, carrier441: Bool) -> Double {
        let base = SampleRate.isFamily441(rate) && carrier441 ? 44_100.0 : 48_000.0
        var multiple = 1.0
        while multiple < 4, base * multiple < rate - 0.5 { multiple *= 2 }
        if channels > 2 { multiple = min(multiple, 2) }
        return base * multiple
    }

    /// The output's TrueHD format at `rate` on two channels (768 or 705.6 kHz), nil when it has none.
    static func carrier(device: DeviceCapabilities, rate: Double, refused: Set<OutputCarrier> = []) -> (id: UInt32, rate: Double)? {
        let formats = device.encodedFormats ?? []
        for id in BitstreamFormat.trueHDFormatIDs where !refused.contains(.encoded(id, rate: rate, channels: 2))
            && formats.contains(where: { $0.formatID == id && $0.channels == 2 && $0.supports(rate: rate) }) {
            return (id, rate)
        }
        return nil
    }

    /// Whether an output can take packed TrueHD: an HDMI output whose TrueHD format runs at 768 kHz on two channels.
    public static func offered(by device: DeviceCapabilities) -> Bool { carrier(device: device, rate: 768_000) != nil }

    /// The speakers of a source that packs as 5.1: six channels naming L R C LFE and one surround pair (side, or back);
    /// none named is WAV order. nil for anything else (3, 4, 5, 7 or more channels, heights, a wide pair): those play as PCM.
    static func fiveOne(_ source: SourceFormat) -> Bool {
        guard source.channels == 6 else { return false }
        let labels = ChannelLayouts.speakerLabels(source.channelLabels.flatMap { $0.count == 6 ? $0 : nil })
            ?? ChannelLayouts.wavOrderLabels(channels: 6) ?? []
        let set = Set(labels.map(ChannelLayouts.canonical))
        let front: Set<AudioChannelLabel> = [kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center, kAudioChannelLabel_LFEScreen]
        let pairs: [Set<AudioChannelLabel>] = [[kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround],
                                              [kAudioChannelLabel_LeftSurroundDirect, kAudioChannelLabel_RightSurroundDirect],
                                              [kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_RearSurroundRight]]
        return pairs.contains { set == front.union($0) }
    }

    /// `plan` packed as TrueHD for `device`, or nil when it stays as it is: the output offers no TrueHD format at
    /// 768 kHz, the plan isn't plain PCM (DoP, bitstream, Spatial Audio, upmix), or the source is neither mono, stereo nor 5.1.
    /// The ring then carries PCM at the packed rate in the stream's channel order (5.1 by speaker, not by HDMI slot).
    public static func pack(_ plan: OutputPlan, source: SourceFormat, device: DeviceCapabilities, refused: Set<OutputCarrier> = []) -> OutputPlan? {
        guard plan.mode == .pcm, plan.spatial == .off, !plan.upmix, plan.encodedFormatID == nil,
              offered(by: device) else { return nil }
        let surround = fiveOne(source)
        guard source.channels <= 2 || surround else { return nil }
        // 16-bit stereo already keeps its channels in order on a 16-bit link (docs/DEVICES.md), at its own rate.
        guard surround || plan.sixteenBit != .requested else { return nil }
        let channels = surround ? 6 : 2
        let carrier441 = carrier(device: device, rate: 705_600, refused: refused) != nil
        // Include a fixed output, a Live Set or a transition into an existing session.
        let rate = packedRate(source: plan.deviceSampleRate, channels: channels, carrier441: carrier441)
        guard let carrier = carrier(device: device, rate: SampleRate.isFamily441(rate) ? 705_600 : 768_000, refused: refused) else { return nil }
        var packed = plan
        packed.deviceSampleRate = rate
        packed.physicalBitDepth = 24
        packed.channels = surround ? 6 : min(max(plan.channels, 1), 2)
        packed.deviceChannelCount = nil
        packed.routeLabels = surround ? fiveOneLabels : nil
        packed.destinationLabels = nil
        packed.integerSamples = false
        packed.sixteenBit = nil
        packed.packed = TrueHDPack(formatID: carrier.id, carrierRate: carrier.rate, channels: channels)
        let converted = abs(rate - plan.decodedSampleRate) > 0.5
            ? "converted from \(SampleRate.format(plan.decodedSampleRate)) kHz" + (channels > 2 && plan.decodedSampleRate > rate ? " (TrueHD carries 5.1 up to \(SampleRate.format(rate)) kHz)" : "") + ", then "
            : ""
        packed.reason = "\(converted)packed losslessly as Dolby TrueHD \(channels > 2 ? "5.1" : "stereo") at \(SampleRate.format(rate)) kHz, "
            + "24-bit, in MAT frames (IEC 61937 at \(SampleRate.format(carrier.rate)) kHz) so the receiver puts each channel on its own speaker"
        return packed
    }

    /// One rendered sample as the 24-bit integer the encoder takes: rounded once, held to 24 bits (`clipped` counts one that
    /// had to be), NaN and infinity as 0. The chain before it adds TPDF dither at 24 bits whenever it changes the samples
    /// (PlaybackEngine.applyGain); untouched 24-bit or shallower PCM converts back exactly.
    @inline(__always)
    static func quantise(_ x: Float, clipped: inout Int) -> Int32 {
        guard x.isFinite else { return 0 }
        let v = (Double(x) * 8_388_608).rounded()
        if v > 8_388_607 { clipped += 1; return 8_388_607 }
        if v < -8_388_608 { clipped += 1; return -8_388_608 }
        return Int32(v)
    }
}

/// FFmpeg's TrueHD encoder, one access unit in and at most one out (after it has held back `TrueHDPacking.syncInterval`).
final class TrueHDUnitEncoder {
    let rate: Double
    let channels: Int
    let samplesPerUnit: Int
    private let encoder: OpaquePointer
    private var out = [UInt8](repeating: 0, count: 16_384)
    private(set) var unitsIn = 0
    private(set) var unitsOut = 0

    init?(rate: Double, channels: Int, syncInterval: Int = TrueHDPacking.syncInterval) {
        guard let encoder = nthd_encoder_create(Int32(rate.rounded()), Int32(channels), Int32(syncInterval)) else { return nil }
        self.encoder = encoder
        self.rate = rate
        self.channels = channels
        samplesPerUnit = Int(nthd_encoder_unit_samples(encoder))
    }

    deinit { nthd_encoder_destroy(encoder) }

    /// `samples`: one unit's interleaved 24-bit samples (`samplesPerUnit` frames of `channels`). Returns a unit once the
    /// encoder has one.
    func encode(_ samples: UnsafePointer<Int32>) throws -> [UInt8]? {
        unitsIn += 1
        let n = out.withUnsafeMutableBufferPointer { nthd_encoder_encode(encoder, samples, $0.baseAddress!, Int32($0.count)) }
        guard n >= 0 else { throw TrueHDPackError.encoder }
        guard n > 0 else { return nil }
        unitsOut += 1
        return Array(out[0..<Int(n)])
    }

    /// The units still held, at the end of the stream.
    func flush() throws -> [[UInt8]] {
        var units: [[UInt8]] = []
        while true {
            let n = out.withUnsafeMutableBufferPointer { nthd_encoder_encode(encoder, nil, $0.baseAddress!, Int32($0.count)) }
            guard n >= 0 else { throw TrueHDPackError.encoder }
            guard n > 0 else { return units }
            guard unitsOut < unitsIn else { throw TrueHDPackError.encoder }
            unitsOut += 1
            units.append(Array(out[0..<Int(n)]))
        }
    }
}

enum TrueHDPackError: Error { case encoder, unsupported }

/// Checks a TrueHD stream unit by unit against the format's rules for a decoder's buffer: the stream starts at a major sync
/// and has one at least every 128 units; each unit's rate (8 × bytes × rate / the time to the next unit's input timing) is
/// within the peak the headers declare and within 18 Mb/s; and a decoder that takes each unit in whole at its input timing
/// and out at its output timing (the restart header's, then one unit later per unit) neither decodes a unit before it has
/// arrived nor holds more than 120,000 bytes. Times are the units' 16-bit stamps, unwrapped.
public struct TrueHDStreamCheck: Sendable {
    public private(set) var units = 0
    public private(set) var majorSyncs = 0
    public private(set) var largestUnit = 0
    /// The highest unit rate, bits a second.
    public private(set) var peakRate = 0.0
    /// The peak the last major sync declared, bits a second.
    public private(set) var declaredPeak = 0
    public private(set) var overDeclared = 0
    public private(set) var over18 = 0
    /// Bytes in the modelled decoder buffer at most, and times it held more than 120,000 or a unit was due out before it was in.
    public private(set) var largestFIFO = 0
    public private(set) var fifoOverflows = 0
    public private(set) var underflows = 0
    public private(set) var timingJumps = 0
    public private(set) var syncGaps = 0
    public private(set) var startsWithSync = false
    public private(set) var malformed = 0
    /// Plain stereo (0) in the 2-channel presentation's modifier, not Lt/Rt (1): the last major sync's.
    public private(set) var stereoModifier = -1
    public private(set) var substreams = 0

    private var sampleRate = 0.0
    private var samplesPerUnit = 0
    private var lastInput: Int64 = 0, lastInputRaw: UInt16 = 0
    private var lastOutput: Int64?
    private var sinceSync = 0
    private var pendingSize = 0, pendingInput: Int64 = 0
    /// Units in the modelled buffer: (output time, bytes).
    private var held: [(out: Int64, bytes: Int)] = []

    public init() {}

    public mutating func add(_ unit: [UInt8]) {
        guard unit.count >= 4, let length = TrueHDUnits.length(unit, at: 0), length == unit.count else { malformed += 1; return }
        let inputRaw = UInt16(unit[2]) << 8 | UInt16(unit[3])
        var offset = 4
        let major = TrueHDUnits.hasMajorSync(unit)
        if major {
            guard unit.count >= 32 else { malformed += 1; return }
            let ratebits = Int(unit[8] >> 4)
            sampleRate = ratebits == 0xF ? 0 : Double((ratebits & 8) != 0 ? 44_100 : 48_000) * Double(1 << (ratebits & 7))
            samplesPerUnit = 40 << (ratebits & 7)
            stereoModifier = Int(unit[9] >> 6)
            let coded = Int(unit[18] & 0x7F) << 8 | Int(unit[19])
            declaredPeak = (coded * Int(sampleRate) + 8) >> 4
            substreams = Int(unit[20] >> 4)
            offset += (unit[29] & 1) != 0 ? 30 + 2 * Int(unit[30] >> 4) : 28   // mlp_get_major_sync_size
            majorSyncs += 1
            if units == 0 { startsWithSync = true }
            sinceSync = 0
        } else {
            sinceSync += 1
            if sinceSync >= 128 { syncGaps += 1 }
        }
        guard samplesPerUnit > 0 else { malformed += 1; units += 1; return }
        // The input timing, unwrapped; the unit before this one is measured against it.
        let input = units == 0 ? Int64(inputRaw) : lastInput + Int64(inputRaw &- lastInputRaw)
        if units > 0 {
            let gap = input - pendingInput
            if gap != Int64(samplesPerUnit) { timingJumps += 1 }
            if gap > 0 { note(rate: 8 * Double(pendingSize) * sampleRate / Double(gap)) }
        }
        // Substream 0's restart header, where there is one: its output timing restarts the output clock.
        var output: Int64? = lastOutput.map { $0 + Int64(samplesPerUnit) }
        let directory = max(substreams, 1)
        var data = offset
        for _ in 0..<directory {
            guard data + 2 <= unit.count else { break }
            data += (unit[data] & 0x80) != 0 ? 4 : 2
        }
        if data + 4 <= unit.count {
            let word = UInt32(unit[data]) << 24 | UInt32(unit[data + 1]) << 16 | UInt32(unit[data + 2]) << 8 | UInt32(unit[data + 3])
            let sync = (word >> 16) & 0x3FFF
            if word >> 30 == 3, sync == 0x31EA || sync == 0x31EB {
                let rawOut = UInt16(truncatingIfNeeded: word)
                output = input + Int64(Int16(bitPattern: rawOut &- inputRaw))
            }
        }
        if let output {
            if output < input { underflows += 1 }
            if let lastOutput, output != lastOutput + Int64(samplesPerUnit) { timingJumps += 1 }
            held.removeAll { $0.out <= input }
            held.append((output, unit.count))
            let bytes = held.reduce(0) { $0 + $1.bytes }
            largestFIFO = max(largestFIFO, bytes)
            if bytes > TrueHDPacking.decoderFIFOBytes { fifoOverflows += 1 }
        } else {
            malformed += 1
        }
        lastOutput = output
        lastInput = input
        lastInputRaw = inputRaw
        pendingSize = unit.count
        pendingInput = input
        largestUnit = max(largestUnit, unit.count)
        units += 1
    }

    /// The last unit, whose time to the next is one unit's.
    public mutating func finish() {
        guard units > 0, samplesPerUnit > 0 else { return }
        note(rate: 8 * Double(pendingSize) * sampleRate / Double(samplesPerUnit))
        pendingSize = 0
    }

    private mutating func note(rate: Double) {
        peakRate = max(peakRate, rate)
        if rate > Double(declaredPeak) + 0.5 { overDeclared += 1 }
        if rate > Double(TrueHDPacking.peakBitsPerSecond) { over18 += 1 }
    }

    /// Nothing wrong found.
    public var passes: Bool {
        units > 0 && startsWithSync && overDeclared == 0 && over18 == 0 && fifoOverflows == 0 && underflows == 0
            && timingJumps == 0 && syncGaps == 0 && malformed == 0
    }
}

/// One TrueHD stream from PCM to IEC 61937 bursts: the encoder, the MAT framer and the check, on one thread. Takes whole
/// access units of 24-bit samples; gives whole bursts (30,720 words each). `finish()` sends what the encoder still holds and
/// the last MAT frame, so the stream's end is heard.
final class TrueHDPackStream {
    let rate: Double
    let channels: Int
    let samplesPerUnit: Int
    let maxUnitBytes: Int
    private let encoder: TrueHDUnitEncoder
    private var framer = MATFramer()
    private(set) var check = TrueHDStreamCheck()
    /// A unit over the limit or a framing error invalidates the rest of the stream.
    private(set) var oversize = 0
    private(set) var refused = 0
    private(set) var bursts = 0
    /// Every unit, for tests (nil: not kept).
    var keptUnits: [[UInt8]]?

    init(rate: Double, channels: Int) throws {
        guard let encoder = TrueHDUnitEncoder(rate: rate, channels: channels) else { throw TrueHDPackError.unsupported }
        self.encoder = encoder
        self.rate = rate
        self.channels = channels
        samplesPerUnit = encoder.samplesPerUnit
        maxUnitBytes = TrueHDPacking.maxUnitBytes(rate: rate)
    }

    var unitsIn: Int { encoder.unitsIn }
    var unitsOut: Int { encoder.unitsOut }

    /// One unit's interleaved samples in; the bursts it completed out.
    func add(_ samples: UnsafePointer<Int32>) throws -> [[Int16]] {
        guard let unit = try encoder.encode(samples) else { return [] }
        return frame(unit)
    }

    func finish() throws -> [[Int16]] {
        var out: [[Int16]] = []
        for unit in try encoder.flush() { out += frame(unit) }
        check.finish()
        guard oversize == 0, refused == 0 else { return [] }
        if let last = framer.finish() { out.append(try MATFramer.burst(last)); bursts += 1 }
        return out
    }

    private func frame(_ unit: [UInt8]) -> [[Int16]] {
        check.add(unit)
        keptUnits?.append(unit)
        if unit.count > maxUnitBytes { oversize += 1 }
        guard oversize == 0, refused == 0 else { return [] }
        do {
            let frames = try framer.add(unit)
            let bursts = try frames.map { try MATFramer.burst($0) }
            self.bursts += bursts.count
            return bursts
        } catch {
            refused += 1
            return []
        }
    }

    var overlaps: Int { framer.overlaps }
}

extension EngineSettings {
    /// Apply the same link choices to a planned format in playback and in the output list.
    public func linkPlan(_ plan: OutputPlan, source: SourceFormat, item: PlayableItem, device: OutputDevice,
                         allowPacking: Bool = true, refused: Set<OutputCarrier> = []) -> OutputPlan {
        guard plan.mode == .pcm, !GroupOutput.isGroupOutput(device) else { return plan }
        let eligible = (matchSixteenBit || device.transport == .hdmi || device.transport == .displayPort)
            && !transitions.avoidsUnmixableModes && exclusive && !device.alwaysShared
            && digitalVolume(for: device) == nil && (item.replayGainDB ?? 0) == 0 && equalizer(for: device) == nil
            && roomCorrection(for: device) == nil && appliedBalance(for: device, plan: plan) == nil
            && appliedSpeed(plan: plan) == nil
        let caps = device.planningCapabilities
        let matched = FormatPlanner.matchSixteenBit(plan, source: source, device: caps, eligible: eligible)
        // A missing link involved no failed attempt. Its decoded mix still benefits from packing.
        guard allowPacking, plan.receiverFallback == nil || plan.receiverFallback == .unlisted,
              packTrueHDDeviceUIDs.contains(device.uid), device.transport == .hdmi else { return matched }
        if let packed = TrueHDPacking.pack(matched, source: source, device: caps, refused: refused) { return packed }
        guard !refused.isEmpty, TrueHDPacking.pack(matched, source: source, device: caps) != nil else { return matched }
        var local = matched
        local.receiverFallback = .packing
        local.reason = "TrueHD packing failed on this output. " + local.reason
        return local
    }
}
