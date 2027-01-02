//
// Vespertine: where Dolby TrueHD goes: an HDMI output's own TrueHD format when it has one, decoded when it hasn't.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import CoreAudio
import CVespertineRT
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Dolby TrueHD output format")
struct TrueHDOutputTests {
    static let trueHD = BitstreamFormat.trueHDFormatID

    static func source(_ rate: Double = 48_000, codec: String = "Dolby TrueHD", channels: Int = 8) -> SourceFormat {
        SourceFormat(encoding: .pcm, codec: codec, sampleRate: rate, bitDepth: 24, channels: channels)
    }

    /// An HDMI receiver as macOS lists one: PCM up to 192 kHz on 2 and 8 channels, plus `encoded`.
    static func receiver(_ encoded: [EncodedFormat]?) -> DeviceCapabilities {
        let rates: [Double] = [32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000]
        let formats = [2, 8].flatMap { ch in [16, 24].map { PhysicalFormat(minRate: 32_000, maxRate: 192_000, bitDepth: $0, isInteger: true, isMixable: true, channels: ch) } }
        var device = DeviceCapabilities(sampleRates: rates, physicalFormats: formats, outputChannels: 8, supportsDoP: false)
        device.encodedFormats = encoded
        return device
    }

    static func mat(_ rate: Double, channels: Int) -> EncodedFormat { EncodedFormat(formatID: trueHD, minRate: rate, maxRate: rate, channels: channels) }

    @Test("The format ID is 'mtc+'")
    func formatID() {
        #expect(Self.trueHD == UInt32(UInt8(ascii: "m")) << 24 | UInt32(UInt8(ascii: "t")) << 16 | UInt32(UInt8(ascii: "c")) << 8 | UInt32(UInt8(ascii: "+")))
        #expect(BitstreamFormat(codec: "Dolby TrueHD") == .truehd && BitstreamFormat(codec: "Dolby Atmos (TrueHD)") == .truehd)
        #expect(BitstreamFormat(codec: "MLP Lossless") == nil && BitstreamFormat(codec: "DTS-HD Master Audio") == nil)
        #expect(SourceInspector.canBitstream(URL(fileURLWithPath: "/a.mkv"), codec: "Dolby Atmos (TrueHD)"))
    }

    @Test("A receiver with the TrueHD format at 768 kHz on two channels gets the stream untouched on it",
          arguments: [(48_000.0, 768_000.0), (96_000, 768_000), (192_000, 768_000), (44_100, 705_600), (88_200, 705_600)])
    func twoChannels(rate: Double, carrier: Double) {
        let device = Self.receiver([Self.mat(768_000, channels: 2), Self.mat(705_600, channels: 2), Self.mat(192_000, channels: 8)])
        let plan = FormatPlanner.plan(source: Self.source(rate), device: device, bitstream: true)
        #expect(plan.mode == .bitstream && plan.isPassthrough)
        #expect(plan.encodedFormatID == Self.trueHD)
        #expect(plan.deviceSampleRate == carrier && plan.decodedSampleRate == carrier)
        #expect(plan.channels == 2 && plan.deviceChannels == 2 && plan.physicalBitDepth == 16)
        #expect(plan.reason.contains("Dolby TrueHD sent untouched") && plan.reason.contains("MAT"))
    }

    @Test("Dolby Atmos in TrueHD goes the same way, and the path says who renders the objects")
    func atmos() {
        let plan = FormatPlanner.plan(source: Self.source(codec: "Dolby Atmos (TrueHD)"), device: Self.receiver([Self.mat(768_000, channels: 2)]), bitstream: true)
        #expect(plan.mode == .bitstream && plan.encodedFormatID == Self.trueHD && plan.deviceSampleRate == 768_000)
        #expect(plan.reason.contains("Dolby Atmos") && plan.reason.contains("receiver"))
    }

    @Test("Only eight channels at 192 kHz offered: the same words go out there")
    func eightChannels() {
        let plan = FormatPlanner.plan(source: Self.source(), device: Self.receiver([Self.mat(192_000, channels: 8)]), bitstream: true)
        #expect(plan.mode == .bitstream && plan.encodedFormatID == Self.trueHD)
        #expect(plan.deviceSampleRate == 192_000 && plan.channels == 8)
        #expect(plan.reason.contains("8 channels"))
        // 44.1 kHz family: a quarter of 705.6 kHz, which this device doesn't list, so it is decoded.
        #expect(FormatPlanner.plan(source: Self.source(44_100), device: Self.receiver([Self.mat(192_000, channels: 8)]), bitstream: true).mode == .pcm)
    }

    @Test("No TrueHD format on the output: decoded to PCM, and the path says why",
          arguments: [nil, [], [EncodedFormat(formatID: 0x63616333 /* 'cac3' */, minRate: 48_000, maxRate: 48_000, channels: 2)],
                      [EncodedFormat(formatID: BitstreamFormat.trueHDFormatID, minRate: 48_000, maxRate: 48_000, channels: 2)]] as [[EncodedFormat]?])
    func noFormat(encoded: [EncodedFormat]?) {
        let plan = FormatPlanner.plan(source: Self.source(), device: Self.receiver(encoded), bitstream: true)
        #expect(plan.mode == .pcm && plan.encodedFormatID == nil)
        #expect(plan.deviceSampleRate == 48_000 && plan.channels == 8)
        #expect(plan.reason.hasPrefix("This output offers no Dolby TrueHD format at 768 kHz"))
        // The same plan as with the switch off, but for the explanation.
        var off = FormatPlanner.plan(source: Self.source(), device: Self.receiver(encoded), bitstream: false)
        #expect(!off.reason.contains("TrueHD"))
        #expect(plan.receiverFallback == .unlisted)
        off.receiverFallback = plan.receiverFallback
        off.reason = plan.reason
        #expect(off == plan)
    }

    @Test("'mtct' is used where 'mtc+' isn't offered, and 'mtc+' where both are")
    func alternate() {
        let alt = EncodedFormat(formatID: BitstreamFormat.trueHDAlternateFormatID, minRate: 768_000, maxRate: 768_000, channels: 2)
        #expect(BitstreamFormat.trueHDAlternateFormatID == 0x6D74_6374)
        let only = FormatPlanner.plan(source: Self.source(), device: Self.receiver([alt]), bitstream: true)
        #expect(only.mode == .bitstream && only.encodedFormatID == BitstreamFormat.trueHDAlternateFormatID && only.deviceSampleRate == 768_000 && only.channels == 2)
        let both = FormatPlanner.plan(source: Self.source(), device: Self.receiver([alt, Self.mat(768_000, channels: 2)]), bitstream: true)
        #expect(both.encodedFormatID == Self.trueHD)
        // Two channels under the other ID before eight under the first.
        let mixed = FormatPlanner.plan(source: Self.source(), device: Self.receiver([alt, Self.mat(192_000, channels: 8)]), bitstream: true)
        #expect(mixed.encodedFormatID == BitstreamFormat.trueHDAlternateFormatID && mixed.channels == 2)
    }

    @Test("'mtat', the only one macOS lists for an Onkyo TX-NR717, is used, after the other two")
    func onkyo() {
        let third = EncodedFormat(formatID: BitstreamFormat.trueHDThirdFormatID, minRate: 768_000, maxRate: 768_000, channels: 2)
        #expect(BitstreamFormat.trueHDThirdFormatID == 0x6D74_6174)
        let only = FormatPlanner.plan(source: Self.source(), device: Self.receiver([third]), bitstream: true)
        #expect(only.mode == .bitstream && only.encodedFormatID == BitstreamFormat.trueHDThirdFormatID && only.deviceSampleRate == 768_000 && only.channels == 2)
        let both = FormatPlanner.plan(source: Self.source(), device: Self.receiver([third, Self.mat(768_000, channels: 2)]), bitstream: true)
        #expect(both.encodedFormatID == Self.trueHD)
    }

    @Test("An output that lists TrueHD under any of its IDs, 'mtat' too, is said to take it; none or another format is not")
    func offersTrueHD() {
        for id in BitstreamFormat.trueHDFormatIDs {
            #expect(Self.receiver([EncodedFormat(formatID: id, minRate: 768_000, maxRate: 768_000, channels: 2)]).offersTrueHD, "\(id)")
        }
        #expect(Self.receiver([Self.mat(192_000, channels: 8)]).offersTrueHD)
        #expect(!Self.receiver(nil).offersTrueHD)
        #expect(!Self.receiver([EncodedFormat(formatID: 0x6365_6333 /* 'cec3' */, minRate: 192_000, maxRate: 192_000, channels: 2)]).offersTrueHD)
    }

    @Test("A rate only a compressed format has isn't one of the output's PCM rates")
    func carrierIsNoRate() {
        let pcm = [44_100.0, 48_000, 192_000].map { PhysicalFormat(minRate: $0, maxRate: $0, bitDepth: 24, isInteger: true, isMixable: true, channels: 8) }
        let encoded = [EncodedFormat(formatID: BitstreamFormat.trueHDThirdFormatID, minRate: 768_000, maxRate: 768_000, channels: 2),
                       EncodedFormat(formatID: 0x6365_6333 /* 'cec3' */, minRate: 192_000, maxRate: 192_000, channels: 2)]
        #expect(DeviceQuery.pcmRates([44_100, 48_000, 192_000, 768_000], formats: pcm, encoded: encoded) == [44_100, 48_000, 192_000])
        // No format explains it, or no PCM format is listed at all: left as the device says.
        #expect(DeviceQuery.pcmRates([48_000, 96_000], formats: pcm, encoded: encoded) == [48_000, 96_000])
        #expect(DeviceQuery.pcmRates([48_000, 768_000], formats: [], encoded: encoded) == [48_000, 768_000])
    }

    @Test("768 kHz or eight-channel linear PCM is never used for it: a receiver would play the frames as noise")
    func neverPCM() {
        var device = Self.receiver(nil)
        device.sampleRates += [705_600, 768_000]
        device.physicalFormats += [PhysicalFormat(minRate: 44_100, maxRate: 768_000, bitDepth: 16, isInteger: true, isMixable: true, channels: 2)]
        #expect(FormatPlanner.plan(source: Self.source(), device: device, bitstream: true).mode == .pcm)
    }

    @Test("An output that refused its TrueHD format is not asked again: decoded, with the reason")
    func refused() {
        let device = Self.receiver([Self.mat(768_000, channels: 2)])
        let plan = FormatPlanner.plan(source: Self.source(), device: device, bitstream: true, trueHDRefused: true)
        #expect(plan.mode == .pcm && plan.encodedFormatID == nil)
        #expect(plan.reason.hasPrefix("The output didn't take its Dolby TrueHD format"))
        // A MAT refusal affects neither stereo IEC nor the listed Dolby Digital link.
        let dd = SourceFormat(encoding: .lossy, codec: "Dolby Digital", sampleRate: 48_000, bitDepth: nil, channels: 6)
        let missing = FormatPlanner.plan(source: dd, device: device, bitstream: true, trueHDRefused: true)
        #expect(missing.mode == .bitstream && missing.carrier == .iecOverPCM(rate: 48_000))
        let ac3 = FormatPlanner.plan(source: dd, device: LinkFormatTests.receiver, bitstream: true, trueHDRefused: true)
        #expect(ac3.mode == .bitstream && ac3.encodedFormatID == kAudioFormat60958AC3 && ac3.deviceSampleRate == 48_000)
    }

    @Test("With the bitstream switch off, or for MLP, nothing changes")
    func untouched() {
        let device = Self.receiver([Self.mat(768_000, channels: 2)])
        #expect(FormatPlanner.plan(source: Self.source(), device: device, bitstream: false).mode == .pcm)
        let mlp = FormatPlanner.plan(source: Self.source(codec: "MLP Lossless", channels: 6), device: device, bitstream: true)
        #expect(mlp.mode == .pcm && !mlp.reason.contains("TrueHD"))
    }

    @Test("A TrueHD plan joins another TrueHD plan without touching the device, and nothing else")
    func compatibility() {
        let device = Self.receiver([Self.mat(768_000, channels: 2)])
        let a = FormatPlanner.plan(source: Self.source(48_000), device: device, bitstream: true)
        let b = FormatPlanner.plan(source: Self.source(96_000, codec: "Dolby Atmos (TrueHD)"), device: device, bitstream: true)
        #expect(a.isDeviceCompatible(with: b))                                   // both 768 kHz: gapless from one to the next
        // 192 kHz never follows a lower rate (or the other way round) on the same session: the receiver loses the signal.
        let c = FormatPlanner.plan(source: Self.source(192_000), device: device, bitstream: true)
        #expect(c.encodedFormatID == a.encodedFormatID && c.deviceSampleRate == a.deviceSampleRate && c.trueHDRate == 192_000)
        #expect(!a.isDeviceCompatible(with: c) && !b.isDeviceCompatible(with: c) && !c.isDeviceCompatible(with: a))
        #expect(c.isDeviceCompatible(with: c))
        var pcm = a; pcm.encodedFormatID = nil
        #expect(!a.isDeviceCompatible(with: pcm))
        let ac3 = FormatPlanner.plan(source: SourceFormat(encoding: .lossy, codec: "Dolby Digital", sampleRate: 48_000, bitDepth: nil, channels: 6),
                                     device: device, bitstream: true)
        #expect(!a.isDeviceCompatible(with: ac3))
    }

    @Test("The link is set up again only for a 176.4 or 192 kHz stream that follows anything else")
    func freshLink() {
        #expect([44_100, 48_000, 88_200, 96_000].allSatisfy { !TrueHDUnits.isQuadRate($0) })
        #expect([176_400, 192_000].allSatisfy { TrueHDUnits.isQuadRate($0) })
        #expect(DeviceControl.needsFreshLink(from: false, to: true) && DeviceControl.needsFreshLink(from: nil, to: true))
        #expect(!DeviceControl.needsFreshLink(from: true, to: true))
        #expect(!DeviceControl.needsFreshLink(from: true, to: false) && !DeviceControl.needsFreshLink(from: false, to: false)
            && !DeviceControl.needsFreshLink(from: nil, to: false))
    }

    private static func ranged(_ id: UInt32, _ rate: Double, _ channels: UInt32, bits: UInt32 = 16) -> AudioStreamRangedDescription {
        AudioStreamRangedDescription(mFormat: asbd(id, rate, channels, bits: bits), mSampleRateRange: AudioValueRange(mMinimum: rate, mMaximum: rate))
    }

    private static func asbd(_ id: UInt32, _ rate: Double, _ channels: UInt32, bits: UInt32 = 16, flags: AudioFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(mSampleRate: rate, mFormatID: id, mFormatFlags: flags, mBytesPerPacket: bits / 8 * channels, mFramesPerPacket: 1,
                                    mBytesPerFrame: bits / 8 * channels, mChannelsPerFrame: channels, mBitsPerChannel: bits, mReserved: 0)
    }

    @Test("The stream is asked for the device's own description of the format, with the right channels and rate")
    func request() {
        let available = [Self.ranged(kAudioFormatLinearPCM, 48_000, 2, bits: 24), Self.ranged(kAudioFormatLinearPCM, 192_000, 8, bits: 24),
                         Self.ranged(0x63616333, 48_000, 2), Self.ranged(Self.trueHD, 192_000, 8), Self.ranged(Self.trueHD, 768_000, 2)]
        let two = DeviceControl.encodedFormat(available, id: Self.trueHD, rate: 768_000, channels: 2)
        #expect(two?.mFormatID == Self.trueHD && two?.mSampleRate == 768_000 && two?.mChannelsPerFrame == 2)
        let eight = DeviceControl.encodedFormat(available, id: Self.trueHD, rate: 192_000, channels: 8)
        #expect(eight?.mFormatID == Self.trueHD && eight?.mSampleRate == 192_000 && eight?.mChannelsPerFrame == 8)
        #expect(DeviceControl.encodedFormat(available, id: Self.trueHD, rate: 705_600, channels: 2) == nil)
        #expect(DeviceControl.encodedFormat(Array(available.prefix(3)), id: Self.trueHD, rate: 768_000, channels: 2) == nil)
        // A PCM request never lands on an encoded format, and a stream left on one isn't taken for the PCM format wanted.
        let pcm = DeviceControl.bestPhysicalFormat(available, rate: 48_000, channels: 2, bitDepth: 24, current: two)
        #expect(pcm?.mFormatID == kAudioFormatLinearPCM)
        var same = Self.asbd(kAudioFormatLinearPCM, 768_000, 2), other = same
        other.mFormatID = Self.trueHD
        #expect(!DeviceControl.isSameFormat(same, other))
        same.mFormatID = Self.trueHD
        #expect(DeviceControl.isSameFormat(same, other))
    }

    @Test("Words are written only to a stream that reads back as that format in 16-bit words")
    func readback() {
        let good = Self.asbd(Self.trueHD, 768_000, 2)
        #expect(OutputSession.carries(Self.trueHD, physical: good, virtual: good, rate: 768_000, channels: 2))
        #expect(!OutputSession.carries(Self.trueHD, physical: good, virtual: good, rate: 192_000, channels: 2))
        #expect(!OutputSession.carries(Self.trueHD, physical: good, virtual: good, rate: 768_000, channels: 8))
        // Still linear PCM (the change didn't take), a float buffer, or another word size: refused.
        #expect(!OutputSession.carries(Self.trueHD, physical: Self.asbd(kAudioFormatLinearPCM, 768_000, 2), virtual: good, rate: 768_000, channels: 2))
        #expect(!OutputSession.carries(Self.trueHD, physical: good, virtual: Self.asbd(kAudioFormatLinearPCM, 768_000, 2, bits: 32, flags: kAudioFormatFlagIsFloat),
                                       rate: 768_000, channels: 2))
        #expect(!OutputSession.carries(Self.trueHD, physical: good, virtual: Self.asbd(Self.trueHD, 768_000, 2, bits: 24), rate: 768_000, channels: 2))
        #expect(!OutputSession.carries(Self.trueHD, physical: Self.asbd(Self.trueHD, 768_000, 8), virtual: good, rate: 768_000, channels: 2))
        #expect(!OutputSession.carries(Self.trueHD, physical: Self.asbd(Self.trueHD, 768_000, 2, bits: 24), virtual: good, rate: 768_000, channels: 2))
        let eight = Self.asbd(Self.trueHD, 192_000, 8)
        #expect(OutputSession.carries(Self.trueHD, physical: eight, virtual: eight, rate: 192_000, channels: 8))
    }

    @Test("A default-output notification during HDMI setup must not split the first MAT burst", arguments: [2, 8])
    func deviceNoticeDuringSetup(channels: Int) throws {
        let rate = channels == 2 ? 768_000.0 : 192_000.0
        let device = OutputDevice(id: 4250, uid: "sim-hdmi", name: "HDMI", manufacturer: "", modelUID: nil,
                                  transport: .hdmi, nominalSampleRate: 48_000,
                                  capabilities: Self.receiver([Self.mat(rate, channels: channels)]),
                                  hasHardwareVolume: false, isDefault: true)
        let engine = PlaybackEngine()
        defer { engine.stopAndWait() }
        let frames = MATFramer.burstBytes / (2 * channels)
        let first = Locked<(queued: Int, burst: Data)?>(nil)
        let rendered = DispatchSemaphore(value: 0)
        engine.sessionFactory = { [weak engine] _, plan in
            let session = try OutputSession(simulating: plan, rate: plan.deviceSampleRate, bufferFrames: frames)
            session.simulated!.held = true
            nrt_context_set_words16(session.context, true, false)
            // Taking exclusive access can move the system default. The HDMI device itself is still connected.
            engine?.devicesChanged()
            return session
        }
        engine.outputListing = { [weak engine] in
            // Run the first callback while the engine handles that notice, before it can refill the ring.
            if let session = engine?.currentSessionForTesting, session.isRunning, first.withLock({ $0 == nil }) {
                let queued = session.readableFrames
                var burst = Data(count: MATFramer.burstBytes)
                burst.withUnsafeMutableBytes { raw in
                    let buffer = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
                    var list = AudioBufferList(mNumberBuffers: 1, mBuffers: buffer)
                    var now = AudioTimeStamp(), input = AudioBufferList()
                    _ = nrt_device_ioproc(0, &now, &input, &now, &list, &now, UnsafeMutableRawPointer(session.context))
                }
                first.withLock { $0 = (queued, burst) }
                rendered.signal()
            }
            return [device]
        }
        var settings = EngineSettings()
        settings.deviceUID = device.uid
        settings.bitstreamDeviceUIDs = [device.uid]
        engine.update(settings: settings)
        engine.play(PlayableItem(url: TrueHDBitstreamTests.url("truehd-tones.mka")))
        try #require(rendered.wait(timeout: .now() + 10) == .success)
        let got = try #require(first.withLock { $0 })
        let expected = try Data(contentsOf: TrueHDBitstreamTests.url("truehd-tones.first-burst.spdif"))
        // At 50 bursts/s the usual 300 ms prefill holds 15. If the producer stalls here,
        // there must be no partial packet at the end of the ring for the IOProc to pad with zeros.
        #expect(got.queued >= 15 * frames)
        #expect(got.queued % frames == 0)
        #expect(got.burst == expected)
        #expect(engine.currentSessionForTesting?.totalRead == UInt64(frames))
    }

    @Test("Through the engine's converter to the ring and back to 16-bit words, every word is the one the framer made", arguments: [2, 8])
    func wordsSurvive(channels: Int) throws {
        let url = TrueHDBitstreamTests.url("truehd-tones.mka")
        let decoder = try TrueHDBitstreamDecoder.open(url: url, channels: channels)
        let device = Self.receiver([channels == 2 ? Self.mat(768_000, channels: 2) : Self.mat(192_000, channels: 8)])
        let plan = FormatPlanner.plan(source: Self.source(), device: device, bitstream: true)
        #expect(plan.channels == channels)
        let layout = OutputSession.routeLayout(plan: plan, speakers: nil)
        let ring = try #require(AudioFormats.float32(sampleRate: plan.deviceSampleRate, channels: plan.channels, interleaved: true, layout: layout))
        let converter = try #require(OutputSession.converter(from: decoder.processingFormat, to: ring, plan: plan))
        let frames: AVAudioFrameCount = 15_360 * 2 / AVAudioFrameCount(channels)          // one burst
        let input = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: frames))
        let output = try #require(AVAudioPCMBuffer(pcmFormat: ring, frameCapacity: frames))
        try decoder.decode(into: input, length: frames)
        #expect(input.frameLength == frames)
        try converter.convert(to: output, from: input)
        #expect(output.frameLength == frames)
        let count = Int(frames) * channels
        let words = UnsafeBufferPointer(start: input.int16ChannelData![0], count: count)
        let floats = UnsafeBufferPointer(start: output.floatChannelData![0], count: count)
        // What the IOProc does with the ring's floats (vespertine_rt.c, words16).
        let back = floats.map { Int16(max(-32768, min(32767, ($0 * 32768).rounded()))) }
        #expect(back == Array(words))
        #expect(UInt16(bitPattern: back[0]) == 0xF872 && UInt16(bitPattern: back[1]) == 0x4E1F && UInt16(bitPattern: back[2]) == 0x16)
    }
}
