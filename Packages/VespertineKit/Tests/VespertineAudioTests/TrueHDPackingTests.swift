//
// Vespertine: "Keep speakers in place": PCM packed losslessly as Dolby TrueHD, checked by decoding it back with the app's own
// TrueHD decoder (FFmpeg's), by FFmpeg's S/PDIF muxer, by the stream checker, and through the carrier on a simulated device.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import CoreAudio
import CVespertineRT
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Dolby TrueHD packing (Keep speakers in place)")
struct TrueHDPackingTests {
    enum Signal: String, CaseIterable, Sendable { case random, silent, fullScale }

    /// Interleaved 24-bit samples: random over the whole range, all zero, or full-scale square waves (+max / -max, a
    /// different period per channel), which no predictor helps.
    static func signal(_ kind: Signal, frames: Int, channels: Int, seed: UInt64 = 717) -> [Int32] {
        var state = seed
        func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
        var out = [Int32](repeating: 0, count: frames * channels)
        switch kind {
        case .silent: break
        case .random: for i in out.indices { out[i] = (Int32(truncatingIfNeeded: next() & 0xFF_FFFF) << 8) >> 8 }
        case .fullScale:
            for f in 0..<frames { for c in 0..<channels { out[f * channels + c] = (f / (c + 1)) % 2 == 0 ? 8_388_607 : -8_388_608 } }
        }
        return out
    }

    /// Encodes `input` (whole units) through one packed stream: the units, the bursts and the stream.
    static func pack(_ input: [Int32], rate: Double, channels: Int) throws -> (units: [[UInt8]], bursts: [[Int16]], stream: TrueHDPackStream) {
        let stream = try TrueHDPackStream(rate: rate, channels: channels)
        stream.keptUnits = []
        let step = stream.samplesPerUnit * channels
        var bursts: [[Int16]] = []
        try input.withUnsafeBufferPointer { p in
            for start in stride(from: 0, to: input.count, by: step) { bursts += try stream.add(p.baseAddress! + start) }
        }
        bursts += try stream.finish()
        return (stream.keptUnits ?? [], bursts, stream)
    }

    static func temporary(_ ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("vt-pack-\(UUID().uuidString).\(ext)")
    }

    /// The units decoded by the app's own TrueHD decoder (`FFmpegDecoder`), as 24-bit integers, interleaved.
    static func decode(_ units: [[UInt8]]) throws -> (samples: [Int32], channels: Int, rate: Double) {
        let url = temporary("thd")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(units.flatMap { $0 }).write(to: url)
        let decoder = FFmpegDecoder(url: url)
        try decoder.open()
        let format = decoder.processingFormat
        let channels = Int(format.channelCount)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192)!
        var out: [Int32] = []
        while true {
            try decoder.decode(into: buffer, length: 8192)
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            let data = try #require(buffer.floatChannelData)
            for f in 0..<n {
                for c in 0..<channels {
                    let x = format.isInterleaved ? data[0][f * channels + c] : data[c][f]
                    out.append(Int32((Double(x) * 8_388_608).rounded()))
                }
            }
        }
        try decoder.close()
        return (out, channels, format.sampleRate)
    }

    static let stereoRates: [Double] = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000]
    static let surroundRates: [Double] = [44_100, 48_000, 88_200, 96_000]
    static var cases: [(Double, Int, Signal)] {
        stereoRates.flatMap { r in Signal.allCases.map { (r, 2, $0) } } + surroundRates.flatMap { r in Signal.allCases.map { (r, 6, $0) } }
    }

    @Test("Decoded by the app's TrueHD decoder, the samples come back bit for bit, and the stream keeps every rule", arguments: cases)
    func roundTrip(rate: Double, channels: Int, kind: Signal) throws {
        let spu = TrueHDUnits.samplesPerUnit(rate: rate)
        let units = Int((rate / Double(spu)).rounded())          // one second
        let input = Self.signal(kind, frames: units * spu, channels: channels)
        let packed = try Self.pack(input, rate: rate, channels: channels)
        #expect(packed.units.count == units)
        let decoded = try Self.decode(packed.units)
        #expect(decoded.channels == channels && decoded.rate == rate)
        #expect(decoded.samples.count == input.count)
        if decoded.samples != input {
            let first = zip(decoded.samples, input).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? -1
            Issue.record("first difference at sample \(first) (frame \(first / channels), channel \(first % channels))")
        }
        var check = packed.stream.check
        check.finish()
        #expect(check.passes, "check: \(check)")
        #expect(check.declaredPeak == TrueHDPacking.declaredPeak(rate: rate) && check.declaredPeak <= 18_000_000 && check.declaredPeak > 17_900_000)
        #expect(check.largestUnit <= TrueHDPacking.maxUnitBytes(rate: rate), "largest unit \(check.largestUnit)")
        #expect(check.largestFIFO < TrueHDPacking.decoderFIFOBytes)
        #expect(check.substreams == (channels > 2 ? 2 : 1))
        if channels == 2 { #expect(check.stereoModifier == 0, "stereo must not say Lt/Rt") }
        #expect(packed.stream.oversize == 0 && packed.stream.overlaps == 0 && packed.stream.refused == 0)
        // One burst per 24 units' time, and one more for the last MAT frame at most.
        #expect(packed.bursts.count >= units / 24 && packed.bursts.count <= units / 24 + 2)
        print("TrueHD pack \(channels)ch \(rate) \(kind.rawValue): largest unit \(check.largestUnit) of \(TrueHDPacking.maxUnitBytes(rate: rate)) bytes, peak \(Int(check.peakRate)) b/s, FIFO \(check.largestFIFO)")
    }

    @Test("The stereo presentation of 5.1 includes center and surrounds without clipping",
          .enabled(if: FFmpegTool.path != nil), arguments: [48_000.0, 96_000.0])
    func stereoPresentation(rate: Double) throws {
        let unit = TrueHDUnits.samplesPerUnit(rate: rate)
        let frames = unit * 31
        var input = Self.signal(.random, frames: frames, channels: 6)
        // One unit per speaker, then both full-scale extremes in phase. Leave the rest random.
        for f in 0..<(8 * unit) {
            let speaker = f / unit
            for c in 0..<6 {
                input[6 * f + c] = speaker == 7 ? -8_388_608 : (speaker == 6 || speaker == c ? 8_388_607 : 0)
            }
        }
        let packed = try Self.pack(input, rate: rate, channels: 6)
        #expect(packed.stream.check.passes)
        #expect(packed.stream.check.stereoModifier == 0)
        let thd = Self.temporary("thd"), out = Self.temporary("s32le")
        defer { try? FileManager.default.removeItem(at: thd); try? FileManager.default.removeItem(at: out) }
        try Data(packed.units.flatMap { $0 }).write(to: thd)
        // Request substream 0 from the decoder. An output channel count would test a mixer instead.
        let result = FFmpegTool.run(FFmpegTool.path!, ["-v", "error", "-xerror", "-y", "-f", "truehd", "-downmix", "stereo",
                                                      "-i", thd.path, "-f", "s32le", out.path])
        try #require(result.status == 0, "\(result.output)")
        let pcm = try Data(contentsOf: out)
        try #require(pcm.count == frames * 2 * 4)
        let gain = 0.41406674501181495
        var worst = 0.0
        pcm.withUnsafeBytes { bytes in
            for f in 0..<frames {
                for side in 0..<2 {
                    let front = Double(input[6 * f + side])
                    let sum = Double(input[6 * f + 2] + input[6 * f + 4 + side])
                    let expected = gain * (front + 0.7071 * sum)
                    let sample = bytes.loadUnaligned(fromByteOffset: (2 * f + side) * 4, as: Int32.self)
                    worst = max(worst, abs(Double(Int32(littleEndian: sample)) / 256 - expected))
                }
            }
        }
        #expect(worst < 1, "Maximum error in 24-bit steps was \(worst)")
    }

    @Test("5.1 at 192 kHz would break the 18 Mb/s limit: the checker sees it, and the planner packs such a song at 96 kHz from its start")
    func oversize() throws {
        let rate = 192_000.0, spu = 160
        let input = Self.signal(.random, frames: 240 * spu, channels: 6)
        let packed = try Self.pack(input, rate: rate, channels: 6)
        var check = packed.stream.check
        check.finish()
        #expect(packed.stream.oversize > 0 && check.over18 > 0 && check.overDeclared > 0 && !check.passes)
        // No burst from the invalid stream can reach the receiver.
        #expect(packed.bursts.isEmpty)
        #expect(TrueHDPacking.packedRate(source: 192_000, channels: 6, carrier441: false) == 96_000)
        #expect(TrueHDPacking.packedRate(source: 176_400, channels: 6, carrier441: true) == 88_200)
        #expect(TrueHDPacking.packedRate(source: 192_000, channels: 2, carrier441: false) == 192_000)
    }

    @Test("The stream checker catches a timing jump, a missing major sync, a unit over the peak and a broken length")
    func checker() throws {
        let input = Self.signal(.random, frames: 40 * 64, channels: 2)
        var units = try Self.pack(input, rate: 48_000, channels: 2).units
        var good = TrueHDStreamCheck()
        units.forEach { good.add($0) }
        good.finish()
        #expect(good.passes && good.majorSyncs == 8 && good.startsWithSync)
        // A unit's input timing moved by one sample (its check nibble no longer matters to the checker).
        units[20][3] &+= 1
        var jumped = TrueHDStreamCheck()
        units.forEach { jumped.add($0) }
        #expect(jumped.timingJumps > 0 && !jumped.passes)
        var noSync = TrueHDStreamCheck()
        units.dropFirst().forEach { noSync.add($0) }
        #expect(!noSync.passes)
        var cut = TrueHDStreamCheck()
        cut.add(Array(units[0].dropLast(2)))
        #expect(cut.malformed == 1)
    }

    @Test("Limits: 18 Mb/s declared as the encoder codes it; the largest unit that keeps within it")
    func limits() {
        #expect(TrueHDPacking.declaredPeak(rate: 48_000) == 17_997_000)
        #expect(TrueHDPacking.maxUnitBytes(rate: 48_000) == 1_874)
        #expect(TrueHDPacking.maxUnitBytes(rate: 96_000) == 1_874)
        #expect(TrueHDPacking.maxUnitBytes(rate: 192_000) == 1_872)
        #expect(TrueHDPacking.maxUnitBytes(rate: 44_100) == 2_040)
        // A unit that size, plus the codes a MAT frame can put inside it, still fits its 2,560 bytes of carrier.
        #expect(2_040 + 20 + 12 + 16 + 16 < MATFramer.bytesPerUnit)
    }

    @Test("Bursts are byte for byte what `ffmpeg -f spdif` makes of the same units", .enabled(if: FFmpegTool.path != nil),
          arguments: [(48_000.0, 2), (96_000, 6), (192_000, 2), (44_100, 6)])
    func matchesFFmpegSPDIF(rate: Double, channels: Int) throws {
        let spu = TrueHDUnits.samplesPerUnit(rate: rate)
        let input = Self.signal(.random, frames: 24 * 20 * spu + 7 * spu, channels: channels)
        let packed = try Self.pack(input, rate: rate, channels: channels)
        let thd = Self.temporary("thd"), out = Self.temporary("spdif")
        defer { try? FileManager.default.removeItem(at: thd); try? FileManager.default.removeItem(at: out) }
        try Data(packed.units.flatMap { $0 }).write(to: thd)
        let made = FFmpegTool.run(FFmpegTool.path!, ["-v", "error", "-y", "-f", "truehd", "-i", thd.path, "-c", "copy", "-f", "spdif", out.path])
        #expect(made.status == 0, "\(made.output)")
        let expected = [UInt8](try Data(contentsOf: out))
        let ours = TrueHDBitstreamTests.bytes(packed.bursts.flatMap { $0 })
        #expect(expected.count % MATFramer.burstBytes == 0 && expected.count >= 10 * MATFramer.burstBytes)
        // FFmpeg leaves out the last MAT frame it hasn't filled; here it is sent.
        #expect(ours.count == expected.count || ours.count == expected.count + MATFramer.burstBytes)
        #expect(Array(ours.prefix(expected.count)) == expected)
    }

    // MARK: Planning

    static func receiver(trueHD: [Double] = [768_000]) -> DeviceCapabilities {
        let formats = [2, 8].flatMap { ch in [16, 24].map { PhysicalFormat(minRate: 32_000, maxRate: 192_000, bitDepth: $0, isInteger: true, isMixable: true, channels: ch) } }
        var device = DeviceCapabilities(sampleRates: [32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000], physicalFormats: formats,
                                        outputChannels: 8, supportsDoP: false)
        device.encodedFormats = trueHD.map { EncodedFormat(formatID: BitstreamFormat.trueHDThirdFormatID, minRate: $0, maxRate: $0, channels: 2) }
        return device
    }

    static func source(_ rate: Double, channels: Int, labels: [UInt32]? = nil, bits: Int = 24) -> SourceFormat {
        var s = SourceFormat(encoding: .pcm, codec: "FLAC", sampleRate: rate, bitDepth: bits, channels: channels)
        s.channelLabels = labels
        return s
    }

    @Test("Decoded 5.1 can pack when no link was listed, but never after a failed attempt")
    func unlistedPacking() {
        let device = ReceiverSessionTests.output()
        let item = PlayableItem(url: URL(fileURLWithPath: "track.ac4"))
        var settings = EngineSettings()
        settings.packTrueHDDeviceUIDs = [device.uid]
        let source = TrueHDOutputTests.source(codec: DolbyAC4.channelCodec, channels: 6)
        var base = FormatPlanner.plan(source: source, device: device.planningCapabilities, bitstream: true)
        #expect(base.receiverFallback == .unlisted)
        #expect(settings.linkPlan(base, source: source, item: item, device: device).packed?.channels == 6)
        for failure in [OutputPlan.ReceiverFallback.refused, .unavailable, .packing] {
            base.receiverFallback = failure
            #expect(settings.linkPlan(base, source: source, item: item, device: device).packed == nil)
        }
    }

    @Test("Link planning honors the selected rate and uses native 16-bit stereo before packing")
    func linkPlan() {
        let caps = Self.receiver()
        let device = OutputDevice(id: 1, uid: "hdmi", name: "Receiver", manufacturer: "", modelUID: nil, transport: .hdmi,
                                  nominalSampleRate: 48_000, capabilities: caps, hasHardwareVolume: false, isDefault: true)
        let item = PlayableItem(url: URL(fileURLWithPath: "song.flac"))
        var settings = EngineSettings()
        settings.packTrueHDDeviceUIDs = [device.uid]
        func plan(bits: Int, policy: RatePolicy = .matchSource, channels: Int = 2) -> OutputPlan {
            let source = Self.source(48_000, channels: channels, bits: bits)
            let base = FormatPlanner.plan(source: source, device: caps, policy: policy)
            return settings.linkPlan(base, source: source, item: item, device: device)
        }
        for channels in [2, 6] {
            let fixed = plan(bits: 24, policy: .fixed(96_000), channels: channels)
            #expect(fixed.deviceSampleRate == 96_000 && fixed.decodedSampleRate == 48_000 && fixed.resamples)
            #expect(fixed.packed?.carrierRate == 768_000 && fixed.packed?.channels == channels)
        }
        let native = plan(bits: 24)
        #expect(native.packed?.channels == 2 && native.deviceSampleRate == 48_000 && !native.resamples)
        let matched = plan(bits: 16)
        #expect(matched.sixteenBit == .requested && matched.physicalBitDepth == 16 && matched.packed == nil)
        #expect(plan(bits: 16, policy: .fixed(96_000)).packed != nil)
        settings.exclusive = false
        #expect(plan(bits: 16).packed != nil)
    }

    @Test("Planned: stereo as stereo TrueHD, 5.1 as 5.1, at the song's rate where the format has it; the rest stays PCM")
    func planning() throws {
        let device = Self.receiver()
        func packed(_ s: SourceFormat, _ d: DeviceCapabilities = Self.receiver()) -> OutputPlan? {
            TrueHDPacking.pack(FormatPlanner.plan(source: s, device: d), source: s, device: d)
        }
        let stereo = try #require(packed(Self.source(48_000, channels: 2)))
        #expect(stereo.packed == TrueHDPack(formatID: BitstreamFormat.trueHDThirdFormatID, carrierRate: 768_000, channels: 2))
        #expect(stereo.deviceSampleRate == 48_000 && stereo.channels == 2 && stereo.mode == .pcm && !stereo.resamples)
        #expect(stereo.reason.contains("packed losslessly as Dolby TrueHD stereo at 48 kHz"))
        // 44.1 kHz: converted to 48 kHz where the output has no 705.6 kHz carrier, kept where it has.
        let cd = try #require(packed(Self.source(44_100, channels: 2, bits: 16)))
        #expect(cd.deviceSampleRate == 48_000 && cd.resamples && cd.reason.hasPrefix("converted from 44.1 kHz"))
        let both = Self.receiver(trueHD: [768_000, 705_600])
        let native = try #require(packed(Self.source(44_100, channels: 2, bits: 16), both))
        #expect(native.deviceSampleRate == 44_100 && native.packed?.carrierRate == 705_600 && !native.resamples)
        // Going out as 16-bit stereo already ("Match 16-bit sources", always on for HDMI): left alone, at its own rate. 5.1 is packed.
        for channels in [2, 6] {
            let s = Self.source(44_100, channels: channels, bits: 16), dev = LinkFormatTests.receiver
            let plan = FormatPlanner.matchSixteenBit(FormatPlanner.plan(source: s, device: dev), source: s, device: dev, eligible: true)
            #expect(plan.sixteenBit == .requested && plan.physicalBitDepth == 16)
            #expect((TrueHDPacking.pack(plan, source: s, device: dev) == nil) == (channels == 2))
        }
        // 5.1, side or back pair, named or not.
        let wide = [kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center, kAudioChannelLabel_LFEScreen,
                    kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_RearSurroundRight]
        for labels in [nil, wide] {
            let surround = try #require(packed(Self.source(96_000, channels: 6, labels: labels)))
            #expect(surround.packed?.channels == 6 && surround.channels == 6 && surround.deviceSampleRate == 96_000)
            #expect(surround.routeLabels == TrueHDPacking.fiveOneLabels && surround.destinationLabels == nil)
        }
        let high = try #require(packed(Self.source(192_000, channels: 6)))
        #expect(high.deviceSampleRate == 96_000 && high.resamples && high.reason.contains("TrueHD carries 5.1 up to 96 kHz"))
        // Not packed: 7.1, 4.0, no TrueHD format, a DoP or Spatial Audio plan.
        #expect(packed(Self.source(48_000, channels: 8)) == nil)
        #expect(packed(Self.source(48_000, channels: 4)) == nil)
        #expect(packed(Self.source(48_000, channels: 2), Self.receiver(trueHD: [])) == nil)
        var spatial = FormatPlanner.plan(source: Self.source(48_000, channels: 2), device: device)
        spatial.spatial = .fixed
        #expect(TrueHDPacking.pack(spatial, source: Self.source(48_000, channels: 2), device: device) == nil)
        // A packed plan and the plain one for the same song are not the same device format.
        #expect(!stereo.isDeviceCompatible(with: FormatPlanner.plan(source: Self.source(48_000, channels: 2), device: device)))
        #expect(stereo.isDeviceCompatible(with: try #require(packed(Self.source(48_000, channels: 1)))) == false)
    }

    @Test("Quantising: rounded once, held to 24 bits with the clip counted, NaN as 0; 24-bit samples convert back exactly")
    func quantise() {
        var clipped = 0
        #expect(TrueHDPacking.quantise(Float(0x7F_FFFF) / 8_388_608, clipped: &clipped) == 8_388_607)
        #expect(TrueHDPacking.quantise(-1, clipped: &clipped) == -8_388_608)
        #expect(TrueHDPacking.quantise(1, clipped: &clipped) == 8_388_607 && clipped == 1)
        #expect(TrueHDPacking.quantise(.nan, clipped: &clipped) == 0 && TrueHDPacking.quantise(.infinity, clipped: &clipped) == 0)
        for v in Self.signal(.random, frames: 10_000, channels: 1) {
            #expect(TrueHDPacking.quantise(Float(v) / 8_388_608, clipped: &clipped) == v)
        }
    }

    // MARK: The carrier, on a simulated device

    /// A packed session on a manual carrier (no threads: `run` does the worker's and the device's work in turn).
    final class Rig {
        let carrier: TrueHDCarrier
        var session: OutputSession
        var plan: OutputPlan
        var captured: [Int16] = []

        init(rate: Double, channels: Int, capture: Bool = true) throws {
            plan = Rig.plan(rate: rate, channels: channels)
            carrier = try TrueHDCarrier(simulating: plan.packed!, rate: rate, manual: true)
            carrier.keepUnits()
            carrier.simulated!.captures = capture
            session = try OutputSession(simulatingPacked: plan, carrier: carrier)
        }

        static func plan(rate: Double, channels: Int) -> OutputPlan {
            var plan = OutputPlan(mode: .pcm, deviceSampleRate: rate, decodedSampleRate: rate, physicalBitDepth: 24, channels: channels,
                                  dsdConvertedToPCM: false, reason: "")
            plan.routeLabels = channels > 2 ? TrueHDPacking.fiveOneLabels : nil
            plan.packed = TrueHDPack(formatID: BitstreamFormat.trueHDThirdFormatID, carrierRate: SampleRate.isFamily441(rate) ? 705_600 : 768_000,
                                     channels: channels > 2 ? 6 : 2)
            return plan
        }

        /// Plays `seconds` of the device, a burst's time at a time, with the worker keeping up.
        func run(_ seconds: Double, check: (() -> Void)? = nil) {
            let step = Double(TrueHDCarrier.framesPerBurst) / carrier.carrierRate
            for _ in 0..<Int((seconds / step).rounded()) {
                carrier.pump()
                carrier.simulated!.advance(seconds: step)
                check?()
            }
        }

        func write(_ samples: [Int32]) {
            let floats = samples.map { Float($0) / 8_388_608 }
            let channels = plan.channels
            var offset = 0
            while offset < floats.count / channels {
                let n = floats.withUnsafeBufferPointer { nrt_ring_write(session.ring, $0.baseAddress! + offset * channels, UInt32(floats.count / channels - offset)) }
                offset += Int(n)
                if n == 0 { run(0.1) }
            }
        }

        /// What the device was given, as 16-bit words.
        var words: [Int16] { carrier.simulated!.captured.map { Int16(($0 * 32_768).rounded()) } }
    }

    /// The carrier's words in bursts: each burst found by its preamble, whole, with nothing but zeros between bursts.
    static func bursts(in words: [Int16]) -> (count: Int, broken: Int, gaps: Int) {
        var i = 0, count = 0, broken = 0, gaps = 0, lastEnd = 0
        while i + 4 <= words.count {
            if UInt16(bitPattern: words[i]) == 0xF872, UInt16(bitPattern: words[i + 1]) == 0x4E1F {
                if i + MATFramer.burstBytes / 2 > words.count { break }        // cut by the end of the capture
                if UInt16(bitPattern: words[i + 2]) != 0x16 || UInt16(bitPattern: words[i + 3]) != UInt16(MATFramer.frameBytes) { broken += 1 }
                if count > 0, i != lastEnd { gaps += 1 }
                count += 1
                i += MATFramer.burstBytes / 2
                lastEnd = i
            } else {
                if count > 0, words[i] != 0, i >= lastEnd { broken += 1 }
                i += 1
            }
        }
        return (count, broken, gaps)
    }

    /// The decoded samples of a carrier's one stream, the silence before the music trimmed; nil when there's no music.
    static func music(_ samples: [Int32], channels: Int) -> (start: Int, samples: [Int32])? {
        guard let first = samples.firstIndex(where: { $0 != 0 }) else { return nil }
        let start = first / channels
        return (start, Array(samples[(start * channels)...]))
    }

    /// A signal with no zero sample in it (so silence can be told from it), distinct per frame and channel.
    static func ramp(frames: Int, channels: Int, from: Int32 = 1) -> [Int32] {
        (0..<(frames * channels)).map { i -> Int32 in
            let step = from + Int32(i % 4_000_000)
            return i.isMultiple(of: 2) ? step : -step
        }
    }

    @Test("Gapless: two songs written back to back decode as one run of samples, bit for bit, in whole bursts with no gap")
    func gapless() throws {
        let rig = try Rig(rate: 48_000, channels: 2)
        let a = Self.ramp(frames: 48_000, channels: 2), b = Self.ramp(frames: 36_000, channels: 2, from: 17)
        rig.write(a + b)
        try rig.session.start()
        rig.run(2.5)
        let streams = rig.carrier.keptStreams()
        #expect(streams.count == 1)
        let decoded = try Self.decode(streams[0].units)
        let music = try #require(Self.music(decoded.samples, channels: 2))
        #expect(Array(music.samples.prefix(a.count + b.count)) == a + b)
        #expect(music.samples.dropFirst(a.count + b.count).allSatisfy { $0 == 0 })
        let found = Self.bursts(in: rig.words)
        #expect(found.broken == 0 && found.gaps == 0 && found.count >= 120)
        #expect(nrt_context_take_underruns(rig.carrier.context) == 0)
        #expect(rig.session.totalRead == UInt64(84_000) && rig.session.readableFrames == 0)
        let stats = rig.carrier.statistics
        #expect(stats.oversize == 0 && stats.overlaps == 0 && stats.droppedBursts == 0 && stats.checkFailures == 0)
    }

    @Test("Pause: the carrier goes on with silence; resumed, the song goes on from the sample it stopped at; the position holds still meanwhile")
    func pause() throws {
        let rig = try Rig(rate: 96_000, channels: 6)
        let a = Self.ramp(frames: 96_000 * 2, channels: 6)
        rig.write(a)
        try rig.session.start()
        rig.run(0.6)
        rig.session.stop()
        rig.run(0.3)        // what was already in the carrier plays out
        let held = rig.session.totalRead
        rig.run(0.5)
        #expect(rig.session.totalRead == held && held > 0 && held < UInt64(96_000 * 2))
        try rig.session.start()
        rig.run(2.5)
        #expect(rig.session.totalRead == UInt64(96_000 * 2))
        let decoded = try Self.decode(rig.carrier.keptStreams()[0].units)
        // The music with the pause taken out is the song, whole.
        var frames: [Int32] = []
        for f in 0..<(decoded.samples.count / 6) where decoded.samples[(f * 6)..<(f * 6 + 6)].contains(where: { $0 != 0 }) {
            frames += decoded.samples[(f * 6)..<(f * 6 + 6)]
        }
        #expect(frames == a)
        let found = Self.bursts(in: rig.words)
        #expect(found.broken == 0 && found.gaps == 0)
    }

    @Test("Seek: the ring is dropped and the new place plays; the carrier never stops, the stream stays one")
    func seek() throws {
        let rig = try Rig(rate: 48_000, channels: 2)
        let a = Self.ramp(frames: 96_000, channels: 2), b = Self.ramp(frames: 24_000, channels: 2, from: 5_000_000)
        rig.write(a)
        try rig.session.start()
        rig.run(0.5)
        rig.session.flush()
        #expect(rig.session.totalWritten == 0)
        rig.write(b)
        try rig.session.start()
        rig.run(1.5)
        #expect(rig.session.totalRead == UInt64(24_000))
        let streams = rig.carrier.keptStreams()
        #expect(streams.count == 1)
        let decoded = try Self.decode(streams[0].units).samples
        let music = try #require(Self.music(decoded, channels: 2))
        // Some of the song before the seek (what had been rendered ahead), then B whole, then silence.
        let at = try #require(stride(from: 0, to: music.samples.count - 1, by: 2).first { music.samples[$0] == b[0] && music.samples[$0 + 1] == b[1] })
        let head = music.samples[..<at].prefix { $0 != 0 }
        #expect(head.count > 0 && Array(head) == Array(a.prefix(head.count)))
        #expect(music.samples[head.count..<at].allSatisfy { $0 == 0 })
        #expect(Array(music.samples[at...].prefix(b.count)) == b)
        #expect(music.samples[(at + b.count)...].allSatisfy { $0 == 0 })
        #expect(Self.bursts(in: rig.words).gaps == 0)
    }

    @Test("A change of rate and channels (stereo 48 kHz, then 5.1 96 kHz): the carrier runs on, a new stream starts, both decode exactly")
    func formatChange() throws {
        let rig = try Rig(rate: 48_000, channels: 2)
        let a = Self.ramp(frames: 24_000, channels: 2)
        rig.write(a)
        try rig.session.start()
        rig.run(1.0)
        #expect(rig.session.readableFrames == 0)
        rig.session.invalidate(releaseHog: false, restoreFormat: false)
        #expect(!rig.carrier.isShutDown)
        let plan = Rig.plan(rate: 96_000, channels: 6)
        let next = try OutputSession(simulatingPacked: plan, carrier: rig.carrier)
        let b = Self.ramp(frames: 48_000, channels: 6, from: 9)
        let floats = b.map { Float($0) / 8_388_608 }
        _ = floats.withUnsafeBufferPointer { nrt_ring_write(next.ring, $0.baseAddress!, UInt32(48_000)) }
        try next.start()
        rig.run(1.5)
        #expect(next.totalRead == UInt64(48_000))
        let streams = rig.carrier.keptStreams()
        #expect(streams.count == 2)
        #expect(streams.map(\.format) == [TrueHDCarrier.TrueHDStream(rate: 48_000, channels: 2), TrueHDCarrier.TrueHDStream(rate: 96_000, channels: 6)])
        let first = try #require(Self.music(try Self.decode(streams[0].units).samples, channels: 2))
        #expect(Array(first.samples.prefix(a.count)) == a)
        let second = try #require(Self.music(try Self.decode(streams[1].units).samples, channels: 6))
        #expect(Array(second.samples.prefix(b.count)) == b)
        // The new stream starts with its lead-in of silence before the music (0.1 s).
        #expect(second.start >= 9_600)
        let found = Self.bursts(in: rig.words)
        #expect(found.broken == 0 && found.gaps == 0)
        next.invalidate(releaseHog: true, idle: true)
        #expect(rig.carrier.isShutDown)
    }

    @Test("A stalled worker: the device gets zeros between whole bursts, never part of one; the stream starts again at a major sync and no sample is lost")
    func stall() throws {
        let rig = try Rig(rate: 48_000, channels: 2)
        let a = Self.ramp(frames: 72_000, channels: 2)
        rig.write(a)
        try rig.session.start()
        rig.run(0.5)
        // The worker stops for 100 ms, past the 60 ms of ready bursts.
        let step = Double(TrueHDCarrier.framesPerBurst) / rig.carrier.carrierRate
        for _ in 0..<5 { rig.carrier.simulated!.advance(seconds: step) }
        rig.run(1.5)
        #expect(rig.carrier.statistics.gaps == 1 && rig.carrier.statistics.streams == 2)
        #expect(rig.session.totalRead == UInt64(a.count / 2))
        let streams = rig.carrier.keptStreams()
        try #require(streams.count == 2)
        var decoded: [Int32] = []
        for stream in streams {
            let result = try Self.decode(stream.units)
            decoded += result.samples
            var check = TrueHDStreamCheck()
            for unit in stream.units { check.add(unit) }
            check.finish()
            #expect(check.passes && check.startsWithSync, "\(check)")
        }
        // Both streams decode, one after the other, to the song with nothing missing or repeated (silence aside).
        let music = decoded.filter { $0 != 0 }
        #expect(music == a.filter { $0 != 0 })
        let found = Self.bursts(in: rig.words)
        #expect(found.broken == 0, "a burst was cut")
        #expect(found.gaps >= 1, "the stall left no gap")
    }

    @Test("A late shutdown or detach cannot release a replacement session's hold")
    func staleShutdown() throws {
        let rig = try Rig(rate: 48_000, channels: 2)
        let next = try OutputSession(simulatingPacked: rig.plan, carrier: rig.carrier)
        rig.session.invalidate(releaseHog: true)
        #expect(rig.carrier.isAlive)
        next.invalidate(releaseHog: true)
        #expect(!rig.carrier.isAlive)
        var releases = 0
        rig.carrier.shutdown(restore: true) { releases += 1 }
        #expect(releases == 0)
    }

    @Test("Errors and a silent encoder stop after bounded work", arguments: [false, true])
    func encoderFailure(stall: Bool) throws {
        let attempts = Locked(0)
        let pack = try #require(Rig.plan(rate: 48_000, channels: 2).packed)
        let carrier = try TrueHDCarrier(simulating: pack, rate: 48_000, manual: true) { encoder, samples in
            // Even an unbounded loop eventually completes, so a regression can't hang the test process.
            if attempts.withLock({ $0 += 1; return $0 }) > 144 { return try encoder.add(samples) }
            if stall { return [] }
            throw TrueHDPackError.encoder
        }
        defer { carrier.shutdown(restore: false) }
        for _ in 0..<10 { carrier.pump() }
        #expect(!carrier.isAlive)
        #expect(carrier.statistics.bursts == 0)
        #expect(attempts.withLock { $0 } <= 3 * MATFramer.unitsPerFrame)
    }

    @Test("A damaged batch cannot reach the output even if the next encoder call succeeds")
    func damagedBatch() throws {
        let first = Locked(true)
        let pack = try #require(Rig.plan(rate: 48_000, channels: 2).packed)
        let carrier = try TrueHDCarrier(simulating: pack, rate: 48_000, manual: true) { encoder, samples in
            if first.withLock({ flag in defer { flag = false }; return flag }) { throw TrueHDPackError.encoder }
            return try encoder.add(samples)
        }
        defer { carrier.shutdown(restore: false) }
        #expect(!carrier.isAlive)
        #expect(carrier.statistics.bursts == 0)
    }

    @Test("Repeated encoder creation failure stops the carrier instead of retrying forever")
    func allocationFailure() throws {
        let rig = try Rig(rate: 48_000, channels: 2)
        var bad = Rig.plan(rate: 48_000, channels: 3)
        bad.packed?.channels = 3
        rig.session.invalidate(releaseHog: false, restoreFormat: false)
        let next = try OutputSession(simulatingPacked: bad, carrier: rig.carrier)
        defer { next.invalidate(releaseHog: true) }
        rig.run(0.5)
        #expect(!rig.carrier.isAlive)
        #expect((1...4).contains(rig.carrier.statistics.encodeErrors))
        #expect(next.formatChanged())
    }

    @Test("The output lost: the session sees it, and won't start")
    func deviceLoss() throws {
        let rig = try Rig(rate: 48_000, channels: 2)
        try rig.session.start()
        rig.run(0.1)
        rig.carrier.shutdown(restore: false)
        #expect(rig.session.formatChanged())
        rig.session.stop()
        #expect(throws: (any Error).self) { try rig.session.start() }
        rig.session.invalidate(releaseHog: false)
    }

    @Test("Delay: what is heard trails what the carrier took from the ring by the encoder and the ready bursts, under 100 ms",
          arguments: [(48_000.0, 2), (96_000, 6), (192_000, 2), (44_100, 6)])
    func delay(rate: Double, channels: Int) throws {
        let rig = try Rig(rate: rate, channels: channels, capture: false)
        rig.write(Self.ramp(frames: Int(rate) * 3, channels: channels))
        try rig.session.start()
        var lags: [Double] = []
        rig.run(2.0) { lags.append(Double(nrt_ring_total_read(rig.session.ring) - rig.session.totalRead) / rate) }
        let steady = lags.dropFirst(lags.count / 2)
        let most = steady.max() ?? 0, least = steady.min() ?? 0
        print("TrueHD pack delay \(channels)ch \(rate): \(Int(least * 1000))–\(Int(most * 1000)) ms between render and heard")
        #expect(most < 0.1 && least > 0.03)
    }

    @Test("Half an hour of simulated output: no drift, no growth, no underrun; the position follows the samples")
    func longRun() throws {
        let rate = 48_000.0, channels = 2
        let rig = try Rig(rate: rate, channels: channels, capture: false)
        let chunk = Self.signal(.random, frames: 4_800, channels: channels, seed: 99).map { Float($0) / 8_388_608 }
        var written: UInt64 = 0
        func topUp() {
            while nrt_ring_readable(rig.session.ring) < 48_000 {
                written += UInt64(chunk.withUnsafeBufferPointer { nrt_ring_write(rig.session.ring, $0.baseAddress!, 4_800) })
            }
        }
        topUp()
        try rig.session.start()
        var worstLead = 0.0, steps = 0
        var previous: UInt64 = 0
        var monotonic = true
        let minutes = Double(ProcessInfo.processInfo.environment["VESPERTINE_PACK_MINUTES"].flatMap(Double.init) ?? 30)
        let began = Date()
        rig.run(minutes * 60) {
            steps += 1
            topUp()
            let heard = rig.session.totalRead
            if heard < previous { monotonic = false }
            previous = heard
            if steps > 50 { worstLead = max(worstLead, Double(nrt_ring_total_read(rig.session.ring) - heard) / rate) }
            #expect(nrt_ring_readable(rig.carrier.ring) <= UInt32(TrueHDCarrier.framesPerBurst * 5))
        }
        let wall = Date().timeIntervalSince(began)
        let stats = rig.carrier.statistics
        let carrierFrames = rig.carrier.simulated!.rendered
        // The carrier ran at exactly its rate the whole time, and the music's position tracked it.
        #expect(carrierFrames == Int((minutes * 60 * 768_000).rounded()))
        let heardSeconds = Double(rig.session.totalRead) / rate
        #expect(abs(heardSeconds - minutes * 60) < 0.2, "heard \(heardSeconds) s")
        #expect(monotonic && worstLead < 0.1)
        #expect(nrt_context_take_underruns(rig.carrier.context) == 0)
        #expect(stats.oversize == 0 && stats.droppedBursts == 0 && stats.checkFailures == 0 && stats.encodeErrors == 0)
        let check = try #require(rig.carrier.currentCheck)
        #expect(check.units > Int(minutes * 60 * 1_150) && check.fifoOverflows == 0 && check.underflows == 0 && check.timingJumps == 0)
        print("TrueHD pack long run: \(minutes) min of 48 kHz stereo (random, the hardest case) in \(Int(wall)) s; worker \(String(format: "%.2f", stats.workSeconds)) s = \(String(format: "%.2f", 100 * stats.workSeconds / stats.audioSeconds))% of one core; lead \(Int(worstLead * 1000)) ms at most; largest unit \(stats.largestUnit) B")
    }

    @Test("CPU: the worker's share of one core for 20 s of the hardest input at each rate and layout",
          arguments: [(48_000.0, 2), (96_000, 2), (192_000, 2), (48_000, 6), (96_000, 6)])
    func cpu(rate: Double, channels: Int) throws {
        let rig = try Rig(rate: rate, channels: channels, capture: false)
        let chunk = Self.signal(.random, frames: Int(rate / 10), channels: channels, seed: 5).map { Float($0) / 8_388_608 }
        try rig.session.start()
        rig.run(20) {
            while nrt_ring_readable(rig.session.ring) < UInt32(rate / 2) {
                _ = chunk.withUnsafeBufferPointer { nrt_ring_write(rig.session.ring, $0.baseAddress!, UInt32(rate / 10)) }
            }
        }
        let stats = rig.carrier.statistics
        let share = stats.workSeconds / stats.audioSeconds
        print("TrueHD pack CPU \(channels)ch \(rate): \(String(format: "%.2f", 100 * share))% of one core (render, quantise, encode, frame)")
        #expect(share < 0.5)
    }
}
