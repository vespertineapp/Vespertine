// SPDX-License-Identifier: GPL-3.0-or-later
import CoreAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Output capabilities by rate, speaker count and stream")
struct OutputCompatibilityTests {
    private func pcm(_ channels: Int, _ rate: Double, _ bits: Int = 24, integer: Bool = true) -> PhysicalFormat {
        PhysicalFormat(minRate: rate, maxRate: rate, bitDepth: bits, isInteger: integer, isMixable: true, channels: channels)
    }

    private func device(_ formats: [PhysicalFormat], speakers: Int? = nil) -> DeviceCapabilities {
        DeviceCapabilities(sampleRates: Array(Set(formats.map(\.minRate))), physicalFormats: formats,
                           outputChannels: formats.map(\.channels).max()!, supportsDoP: false, speakerLayoutChannels: speakers)
    }

    private func song(_ channels: Int, _ rate: Double, codec: String = "FLAC") -> SourceFormat {
        SourceFormat(encoding: .pcm, codec: codec, sampleRate: rate, bitDepth: 24, channels: channels)
    }

    @Test("The rate and depth must exist together at the width the speakers receive")
    func actualWidth() {
        let formats = [pcm(2, 192_000, 32), pcm(6, 96_000, 32), pcm(8, 48_000, 24), pcm(2, 48_000, 32)]
        let room = device(formats, speakers: 8)
        for policy in [RatePolicy.matchSource, .maximum, .fixed(96_000)] {
            let plan = FormatPlanner.plan(source: song(6, 96_000), device: room, policy: policy)
            #expect(plan.deviceChannels == 8 && plan.deviceSampleRate == 48_000 && plan.physicalBitDepth == 24)
            #expect(plan.resamples)
        }
        let smaller = FormatPlanner.plan(source: song(8, 96_000), device: device(formats, speakers: 6))
        #expect(smaller.deviceChannels == 6 && smaller.deviceSampleRate == 96_000)
        let headphones = FormatPlanner.plan(source: song(8, 192_000), device: room, spatial: .fixed)
        #expect(headphones.deviceChannels == 2 && headphones.deviceSampleRate == 192_000)
        let dsd = SourceFormat(encoding: .dsd, codec: "DSF", sampleRate: 2_822_400, bitDepth: 1, channels: 6)
        let converted = FormatPlanner.plan(source: dsd, device: room)
        #expect(converted.dsdConvertedToPCM && converted.deviceChannels == 8 && converted.deviceSampleRate == 48_000)
    }

    @Test("On split USB interfaces the first streams in order have to cover the route")
    func splitStreams() {
        let pair = [pcm(2, 48_000), pcm(2, 96_000, 32), pcm(2, 176_400)]
        let limited = [pcm(2, 48_000), pcm(2, 176_400, 32, integer: false)]
        let streams = [pair, limited, pair, pair]
        let dac = DeviceCapabilities(sampleRates: [48_000, 96_000, 176_400], physicalFormats: pair + limited,
                                     outputChannels: 8, supportsDoP: true, streamFormats: streams)
        let surround = FormatPlanner.plan(source: song(6, 96_000), device: dac)
        #expect(surround.deviceSampleRate == 176_400 && surround.physicalBitDepth == 24)
        #expect(FormatPlanner.plan(source: song(2, 96_000), device: dac).deviceSampleRate == 96_000)
        var stereo = dac
        stereo.streamFormats = [limited, pair]
        let dsd = SourceFormat(encoding: .dsd, codec: "DSF", sampleRate: 2_822_400, bitDepth: 1, channels: 2)
        #expect(FormatPlanner.plan(source: dsd, device: stereo).mode == .pcm)
    }

    @Test("A 16-bit match must reach every used pair in stream order")
    func splitSixteen() {
        let sixteen = pcm(2, 48_000, 16), twentyFour = pcm(2, 48_000)
        var dac = DeviceCapabilities(sampleRates: [48_000], physicalFormats: [sixteen, twentyFour],
                                     outputChannels: 4, supportsDoP: false, streamFormats: [[twentyFour], [sixteen]])
        #expect(!dac.offersInteger(bits: 16, at: 48_000, channels: 2))
        #expect(dac.offersInteger(bits: 24, at: 48_000, channels: 2))
        #expect(!dac.offersInteger(bits: 16, at: 48_000, channels: 4))
        dac.streamFormats = [[twentyFour, sixteen], [sixteen]]
        #expect(dac.offersInteger(bits: 16, at: 48_000, channels: 4))
    }

    @Test("An AC-4 refusal leaves the other carrier and rate family available for preflight")
    func ac4Clock() {
        let id = DolbyAC4.formatID
        let receiver = TrueHDOutputTests.receiver(LinkFormatTests.encoded(id, [44_100, 48_000, 176_400, 192_000]))
        let refused: Set<OutputCarrier> = [.encoded(id, rate: 48_000, channels: 2)]
        #expect(FormatPlanner.ac4Rates(device: receiver, refused: refused) == [44_100, 176_400, 192_000])
        var source = song(6, 48_000, codec: DolbyAC4.codecName)
        source.ac4CarrierRate = 48_000
        #expect(FormatPlanner.plan(source: source, device: receiver, bitstream: true, refused: refused).mode == .pcm)
        source.ac4CarrierRate = 192_000
        let next = FormatPlanner.plan(source: source, device: receiver, bitstream: true, refused: refused)
        #expect(next.carrier == .encoded(id, rate: 192_000, channels: 2))
    }

    @Test("IEC 61937 fallback needs an integer stereo pair at the carrier clock")
    func stereoCarrier() {
        let dd = song(6, 48_000, codec: "Dolby Digital")
        for bad in [[pcm(8, 48_000)], [pcm(2, 48_000, 32, integer: false)], [pcm(2, 44_100), pcm(8, 48_000)]] {
            let plan = FormatPlanner.plan(source: dd, device: device(bad), bitstream: true)
            #expect(plan.mode == .pcm && plan.reason.contains("Dolby Digital"))
        }
        let mixed = device([pcm(2, 48_000, 24), pcm(8, 48_000, 16)])
        let legacy = FormatPlanner.plan(source: dd, device: mixed, bitstream: true)
        #expect(legacy.mode == .bitstream && legacy.physicalBitDepth == 24)
    }

    @Test("A receiver listing only Dolby Digital can still use a 192 kHz integer pair for Dolby Digital Plus")
    func specificFormat() {
        var receiver = device([pcm(2, 192_000), pcm(8, 48_000)])
        receiver.encodedFormats = [EncodedFormat(formatID: kAudioFormat60958AC3, minRate: 48_000, maxRate: 48_000, channels: 2)]
        let plan = FormatPlanner.plan(source: song(6, 48_000, codec: "Dolby Digital Plus"), device: receiver, bitstream: true)
        #expect(plan.carrier == .iecOverPCM(rate: 192_000))
    }

    @Test("A capability report replays the advertised codecs and stream order without device identifiers")
    func replay() throws {
        let receiver = LinkFormatTests.receiver
        let stereo = pcm(2, 96_000)
        let limited = pcm(2, 48_000)
        let dac = DeviceCapabilities(sampleRates: [48_000, 96_000], physicalFormats: [stereo, limited], outputChannels: 4,
                                     supportsDoP: false, streamFormats: [[limited], [limited, stereo]])
        for original in [receiver, dac] {
            let json = try JSONEncoder().encode(original)
            let keys = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
            #expect(keys["uid"] == nil && keys["name"] == nil && keys["modelUID"] == nil)
            let restored = try JSONDecoder().decode(DeviceCapabilities.self, from: json)
            #expect(restored == original)
            for track in [song(2, 96_000), song(6, 48_000, codec: "Dolby Digital Plus")] {
                #expect(FormatPlanner.plan(source: track, device: restored, bitstream: true)
                    == FormatPlanner.plan(source: track, device: original, bitstream: true))
            }
        }
    }

    @Test("A refusal applies to just one link, clock and width")
    func scopedRefusal() throws {
        let device = LinkFormatTests.receiver
        let ddp = song(6, 48_000, codec: "Dolby Digital Plus")
        let denied = try #require(FormatPlanner.plan(source: ddp, device: device, bitstream: true).carrier)
        func route(_ source: SourceFormat) -> OutputPlan {
            FormatPlanner.plan(source: source, device: device, bitstream: true, refused: [denied])
        }
        #expect(route(ddp).mode == .pcm)
        #expect(route(song(6, 44_100, codec: ddp.codec)).encodedFormatID == BitstreamFormat.eac3LinkFormatID)
        #expect(route(song(6, 48_000, codec: "Dolby Digital")).encodedFormatID == kAudioFormat60958AC3)
        #expect(route(song(6, 48_000, codec: "DTS")).encodedFormatID == kAudioFormat60958AC3)
        let legacy = TrueHDOutputTests.receiver(nil)
        #expect(FormatPlanner.plan(source: ddp, device: legacy, bitstream: true, refused: [.iecOverPCM(rate: 192_000)]).mode == .pcm)
        let dsd = SourceFormat(encoding: .dsd, codec: "DSF", sampleRate: 2_822_400, bitDepth: 1, channels: 2)
        var dac = legacy
        dac.supportsDoP = true
        let converted = FormatPlanner.plan(source: dsd, device: dac, refused: [.dop(rate: 176_400, channels: 2)])
        #expect(converted.dsdConvertedToPCM && !converted.dopAvailable && converted.reason.contains("DoP"))
        #expect(FormatPlanner.plan(source: dsd, device: dac, refused: [.dop(rate: 176_400, channels: 6)]).mode == .dop)
    }

    @Test("Exhaust advertised TrueHD variants once, without discarding other clocks or reusing a refused packing carrier")
    func matVariants() throws {
        let first = BitstreamFormat.trueHDFormatID, second = BitstreamFormat.trueHDThirdFormatID
        let device = TrueHDOutputTests.receiver([
            TrueHDOutputTests.mat(192_000, channels: 8),
            EncodedFormat(formatID: second, minRate: 768_000, maxRate: 768_000, channels: 2),
            EncodedFormat(formatID: first, minRate: 705_600, maxRate: 768_000, channels: 2),
        ])
        let source = TrueHDOutputTests.source()
        var refused: Set<OutputCarrier> = []
        for expected in [OutputCarrier.encoded(first, rate: 768_000, channels: 2),
                         .encoded(second, rate: 768_000, channels: 2), .encoded(first, rate: 192_000, channels: 8)] {
            let plan = FormatPlanner.plan(source: source, device: device, bitstream: true, refused: refused)
            #expect(plan.carrier == expected)
            refused.insert(expected)
            let stereo = song(2, 48_000)
            let packed = TrueHDPacking.pack(FormatPlanner.plan(source: stereo, device: device), source: stereo, device: device, refused: refused)
            if refused.count == 1 { #expect(packed?.carrier == .encoded(second, rate: 768_000, channels: 2)) }
            else { #expect(packed == nil) }
        }
        #expect(FormatPlanner.plan(source: source, device: device, bitstream: true, refused: refused).mode == .pcm)
        #expect(FormatPlanner.plan(source: TrueHDOutputTests.source(44_100), device: device, bitstream: true, refused: refused).deviceSampleRate == 705_600)
    }

    @Test("The physical description may omit word size or stride, the virtual one must state both")
    func encodedLayout() throws {
        for (id, rate, frames) in [(kAudioFormat60958AC3, 48_000.0, UInt32(1536)),
                                   (BitstreamFormat.eac3LinkFormatID, 192_000, 6144),
                                   (BitstreamFormat.trueHDThirdFormatID, 768_000, 15360)] {
            var format = GroupMemberFormatTests.pcm(16, rate: rate)
            format.mFormat.mFormatID = id
            format.mFormat.mFormatFlags = 0x4c
            format.mFormat.mFramesPerPacket = frames
            format.mFormat.mBytesPerPacket = frames * 4
            let full = format.mFormat
            for (bits, bytes) in [(16, 4), (0, 4), (16, 0), (0, 0), (24, 0), (0, 8)] {
                var physical = full
                physical.mBitsPerChannel = UInt32(bits)
                physical.mBytesPerFrame = UInt32(bytes)
                format.mFormat = physical
                let usable = bits <= 16 && bytes <= 4
                #expect((DeviceControl.encodedFormat([format], id: id, rate: rate, channels: 2) != nil) == usable)
                #expect(OutputSession.carries(id, physical: physical, virtual: full, rate: rate, channels: 2) == usable)
                #expect(OutputSession.carries(id, physical: full, virtual: physical, rate: rate, channels: 2) == (bits == 16 && bytes == 4))
                physical.mSampleRate = rate / 2
                #expect(!OutputSession.carries(id, physical: physical, virtual: full, rate: rate, channels: 2))
            }
        }
        var strict = GroupMemberFormatTests.pcm(16, rate: 48_000).mFormat
        strict.mFormatID = DolbyAC4.formatID
        let virtual = strict
        strict.mBitsPerChannel = 0
        #expect(!OutputSession.carries(DolbyAC4.formatID, physical: strict, virtual: virtual, rate: 48_000, channels: 2))
    }

    @Test("Both descriptions must carry packed words. Ignore unusable duplicates and exclude MAT from PCM capacity.")
    func descriptions() throws {
        let id = BitstreamFormat.trueHDFormatID
        let stereo = GroupMemberFormatTests.pcm(24, rate: 48_000)
        var good = GroupMemberFormatTests.pcm(16, channels: 8, rate: 192_000)
        good.mFormat.mFormatID = id
        #expect(DeviceQuery.widestPCM([good, stereo]) == 2)
        for change in 0..<4 {
            var bad = good
            switch change {
            case 0: bad.mFormat.mChannelsPerFrame = 2
            case 1: bad.mFormat.mFormatFlags |= kAudioFormatFlagIsFloat
            case 2: bad.mFormat.mFormatFlags |= kAudioFormatFlagIsNonInterleaved
            default: bad.mFormat.mBytesPerFrame = 32
            }
            let selected = try #require(DeviceControl.encodedFormat([bad, good], id: id, rate: 192_000, channels: 8))
            #expect(OutputSession.carries(id, physical: selected, virtual: selected, rate: 192_000, channels: 8))
            #expect(!OutputSession.carries(id, physical: bad.mFormat, virtual: selected, rate: 192_000, channels: 8))
            #expect(!OutputSession.carries(id, physical: selected, virtual: bad.mFormat, rate: 192_000, channels: 8))
        }
    }

    @Test("A silent 16-bit pair cannot lower a stereo DoP or PCM readback")
    func usedPairs() {
        let p = GroupMemberFormatTests.pcm(24, rate: 176_400).mFormat
        let shallow = GroupMemberFormatTests.pcm(16, rate: 176_400).mFormat
        let v = GroupMemberFormatTests.pcm(32, integer: false, rate: 176_400).mFormat
        let dop = OutputPlan(mode: .dop, deviceSampleRate: 176_400, decodedSampleRate: 176_400, physicalBitDepth: 24,
                             channels: 2, dsdConvertedToPCM: false, reason: "")
        #expect(OutputSession.pcmCarrier(dop, physicals: [p, shallow], virtuals: [v, v], rate: 176_400))
        #expect(!OutputSession.pcmCarrier(dop, physicals: [shallow, p], virtuals: [v, v], rate: 176_400))
        #expect(OutputSession.routeFormat([p, shallow], virtuals: [v, v], channels: 2)?.mBitsPerChannel == 24)
        #expect(OutputSession.routeFormat([p, shallow], virtuals: [v, v], channels: 4)?.mBitsPerChannel == 16)
        #expect(OutputSession.routeFormat([p], virtuals: [v, v], channels: 2) == nil)
    }

    @Test("Reject wider, float, partial and off-clock physical readbacks before passthrough")
    func readback() {
        let plan = FormatPlanner.plan(source: song(6, 48_000, codec: "DTS"), device: TrueHDOutputTests.receiver(nil), bitstream: true)
        let pair = GroupMemberFormatTests.pcm(16, rate: 48_000).mFormat
        let virtual = GroupMemberFormatTests.pcm(32, integer: false, rate: 48_000).mFormat
        let wide = GroupMemberFormatTests.pcm(16, channels: 8, rate: 48_000)
        #expect(DeviceControl.bestPhysicalFormat([wide], rate: 48_000, channels: 2, bitDepth: 16, current: nil, exactChannels: true) == nil)
        #expect(OutputSession.pcmCarrier(plan, physicals: [pair], virtuals: [virtual], rate: 48_000))
        for bad in [wide.mFormat, virtual, GroupMemberFormatTests.pcm(16, rate: 44_100).mFormat] {
            #expect(!OutputSession.pcmCarrier(plan, physicals: [bad], virtuals: [virtual], rate: 48_000))
        }
        var tooNarrow = pair
        tooNarrow.mBytesPerFrame = 2
        #expect(!OutputSession.pcmCarrier(plan, physicals: [tooNarrow], virtuals: [virtual], rate: 48_000))
        let valid = GroupMemberFormatTests.pcm(16, rate: 48_000)
        var broken = valid
        broken.mFormat = tooNarrow
        let chosen = DeviceControl.bestPhysicalFormat([broken, valid], rate: 48_000, channels: 2, bitDepth: 16,
                                                      current: tooNarrow, exactChannels: true)
        #expect(chosen?.mBytesPerFrame == 4)
        #expect(!DeviceControl.isSameFormat(tooNarrow, pair))
        var swapped = virtual
        swapped.mFormatFlags |= kAudioFormatFlagIsBigEndian
        #expect(!OutputSession.pcmCarrier(plan, physicals: [pair], virtuals: [swapped], rate: 48_000))
        var planar = virtual
        planar.mFormatFlags |= kAudioFormatFlagIsNonInterleaved
        #expect(!OutputSession.pcmCarrier(plan, physicals: [pair], virtuals: [planar], rate: 48_000))
        planar.mBytesPerFrame = 4
        #expect(OutputSession.pcmCarrier(plan, physicals: [pair], virtuals: [planar], rate: 48_000))
        let dop = OutputPlan(mode: .dop, deviceSampleRate: 176_400, decodedSampleRate: 176_400, physicalBitDepth: 24,
                             channels: 6, dsdConvertedToPCM: false, reason: "")
        let p = GroupMemberFormatTests.pcm(24, rate: 176_400).mFormat
        let v = GroupMemberFormatTests.pcm(32, integer: false, rate: 176_400).mFormat
        var truncated = p
        truncated.mBytesPerFrame = 4
        #expect(!OutputSession.pcmCarrier(dop, physicals: [p, truncated, p], virtuals: [v, v, v], rate: 176_400))
        var padded = p
        padded.mBytesPerFrame = 8
        padded.mBytesPerPacket = 8
        #expect(OutputSession.pcmCarrier(dop, physicals: [p, padded, p], virtuals: [v, v, v], rate: 176_400))
        #expect(OutputSession.pcmCarrier(dop, physicals: [p, p, p], virtuals: [v, v, v], rate: 176_400))
        #expect(!OutputSession.pcmCarrier(dop, physicals: [p, v, p], virtuals: [v, v, v], rate: 176_400))
        #expect(!OutputSession.pcmCarrier(dop, physicals: [p, p], virtuals: [v, v, v], rate: 176_400))
    }
}

// Engine tests
extension OutputCompatibilityTests {
    @Test("A TrueHD refusal retries the next advertised carrier, then opens local PCM if all fail", arguments: [true, false])
    func engineRetry(refuseAll: Bool) throws {
        let caps = TrueHDOutputTests.receiver([TrueHDOutputTests.mat(768_000, channels: 2), TrueHDOutputTests.mat(192_000, channels: 8)])
        let device = OutputDevice(id: 4621, uid: "test-mat", name: "HDMI", manufacturer: "", modelUID: nil,
                                  transport: .hdmi, nominalSampleRate: 48_000, capabilities: caps, hasHardwareVolume: false, isDefault: true)
        let engine = PlaybackEngine()
        defer { engine.stopAndWait() }
        let attempts = Locked<[OutputPlan]>([])
        let accepted = DispatchSemaphore(value: 0)
        engine.outputListing = { [device] }
        engine.sessionFactory = { _, plan in
            attempts.withLock { $0.append(plan) }
            if plan.mode == .bitstream && (refuseAll || plan.deviceChannels == 2) { throw DTSError.decoding }
            let opened = try OutputSession(simulating: plan, rate: plan.deviceSampleRate, bufferFrames: 512)
            opened.simulated!.held = true
            accepted.signal()
            return opened
        }
        var settings = EngineSettings()
        settings.deviceUID = device.uid
        settings.bitstreamDeviceUIDs = [device.uid]
        engine.update(settings: settings)
        engine.play(PlayableItem(url: TrueHDBitstreamTests.url("truehd-tones.mka")))
        try #require(accepted.wait(timeout: .now() + 10) == .success)
        let plans = attempts.withLock { $0 }
        #expect(plans.map(\.deviceSampleRate) == (refuseAll ? [768_000, 192_000, 48_000] : [768_000, 192_000]))
        #expect(plans.last?.mode == (refuseAll ? .pcm : .bitstream))
    }
}
