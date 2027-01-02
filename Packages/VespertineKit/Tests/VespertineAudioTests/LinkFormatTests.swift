//
// Vespertine: tests of the formats Dolby Digital, Dolby Digital Plus and DTS go out on over HDMI.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Dolby and DTS link formats")
struct LinkFormatTests {
    static let cec3 = BitstreamFormat.eac3LinkFormatID

    static func encoded(_ id: UInt32, _ rates: [Double]) -> [EncodedFormat] { rates.map { EncodedFormat(formatID: id, minRate: $0, maxRate: $0, channels: 2) } }
    /// What macOS 27.2 lists for a Pioneer SC-81.
    static let receiver = TrueHDOutputTests.receiver(encoded(kAudioFormat60958AC3, [32_000, 44_100, 48_000]) + encoded(cec3, [176_400, 192_000])
                                                     + encoded(BitstreamFormat.trueHDThirdFormatID, [705_600, 768_000]))

    @Test("'cec3' is the ID macOS uses") func id() { #expect(Self.cec3 == 0x6365_6333) }

    @Test("Each codec goes out on the format the receiver lists for it, in 16-bit words", arguments: [
        ("Dolby Digital", 48_000.0, 48_000.0, kAudioFormat60958AC3), ("DTS", 48_000, 48_000, kAudioFormat60958AC3), ("DTS", 44_100, 44_100, kAudioFormat60958AC3),
        ("Dolby Digital Plus", 48_000, 192_000, cec3), ("Dolby Atmos", 48_000, 192_000, cec3)])
    func listed(codec: String, rate: Double, carrier: Double, id: UInt32) {
        let codec = codec == "Dolby Atmos" ? DolbyAtmos.codecName : codec
        let plan = FormatPlanner.plan(source: TrueHDOutputTests.source(rate, codec: codec, channels: 6), device: Self.receiver, bitstream: true)
        let name = id == Self.cec3 ? "Dolby Digital Plus" : codec
        let exact = OutputPlan(mode: .bitstream, deviceSampleRate: carrier, decodedSampleRate: carrier, physicalBitDepth: 16,
                               channels: 2, dsdConvertedToPCM: false,
                               reason: "\(name) sent untouched to the receiver (IEC 61937 at \(SampleRate.format(carrier)) kHz)",
                               encodedFormatID: id)
        #expect(plan == exact)
        #expect(PlaybackEngine.takesDevice(ReceiverSessionTests.output(), plan: plan, exclusiveSetting: false))
    }

    @Test("Listed links at the wrong rate and refused links decode locally without sending bursts in PCM words")
    func localDecode() throws {
        for codec in ["Dolby Digital", "DTS", "Dolby Digital Plus", DolbyAtmos.codecName] {
            let source = TrueHDOutputTests.source(codec: codec, channels: 6)
            let id = try #require(BitstreamFormat(codec: codec)?.linkFormatID)
            for (listed, refused) in [(Self.encoded(id, [44_100]), false), (Self.receiver.encodedFormats, true)] {
                let device = TrueHDOutputTests.receiver(listed)
                let plan = FormatPlanner.plan(source: source, device: device, bitstream: true, linkFormatRefused: refused)
                var local = FormatPlanner.plan(source: source, device: device)
                #expect(plan.reason.contains("decoded here"))
                #expect(plan.receiverFallback == (refused ? .refused : .unlisted))
                local.receiverFallback = plan.receiverFallback
                local.reason = plan.reason
                #expect(plan == local)
            }
        }
    }

    @Test("The tested MAT receiver plans stay unchanged")
    func receiverPlans() {
        for (rate, carrier) in [(44_100.0, 705_600.0), (48_000, 768_000)] {
            let plan = FormatPlanner.plan(source: TrueHDOutputTests.source(rate), device: Self.receiver, bitstream: true)
            let exact = OutputPlan(mode: .bitstream, deviceSampleRate: carrier, decodedSampleRate: carrier, physicalBitDepth: 16,
                                   channels: 2, dsdConvertedToPCM: false,
                                   reason: "Dolby TrueHD sent untouched to the receiver (MAT frames, IEC 61937 at \(SampleRate.format(carrier)) kHz)",
                                   encodedFormatID: BitstreamFormat.trueHDThirdFormatID, trueHDRate: rate)
            #expect(plan == exact)
            #expect(PlaybackEngine.takesDevice(ReceiverSessionTests.output(), plan: plan, exclusiveSetting: false))
        }
    }

    @Test("With no compressed formats, legacy carriers prefer 16 bits and allow 24-bit adapters")
    func notListed() {
        for codec in ["Dolby Digital", "DTS", "Dolby Digital Plus"] {
            let plan = FormatPlanner.plan(source: TrueHDOutputTests.source(codec: codec, channels: 6), device: TrueHDOutputTests.receiver(nil), bitstream: true)
            #expect(plan.mode == .bitstream && plan.encodedFormatID == nil && plan.physicalBitDepth == 16)
        }
        var only24 = TrueHDOutputTests.receiver(nil)
        only24.physicalFormats.removeAll { $0.bitDepth == 16 }
        #expect(FormatPlanner.plan(source: TrueHDOutputTests.source(codec: "DTS", channels: 6), device: only24, bitstream: true).physicalBitDepth == 24)
    }

    private func checkLinks(_ ids: [UInt32], display: Bool = true) throws {
        var device = TrueHDOutputTests.receiver(Self.receiver.encodedFormats?.filter { ids.contains($0.formatID) })
        device.isDisplayLink = display
        for codec in ["Dolby Digital", "DTS", "Dolby Digital Plus", DolbyAtmos.codecName] {
            let source = TrueHDOutputTests.source(codec: codec, channels: 6)
            let id = try #require(BitstreamFormat(codec: codec)?.linkFormatID)
            let rate = id == Self.cec3 ? 192_000.0 : 48_000.0
            let listed = OutputCarrier.encoded(id, rate: rate, channels: 2)
            let plan = FormatPlanner.plan(source: source, device: device, bitstream: true)
            #expect(plan.mode == .bitstream && plan.deviceChannels == 2 && plan.physicalBitDepth == 16)
            #expect(plan.carrier == (ids.contains(id) ? listed : .iecOverPCM(rate: rate)))
            #expect(FormatPlanner.plan(source: source, device: device).mode == .pcm)
            let refused = FormatPlanner.plan(source: source, device: device, bitstream: true, refused: [listed])
            #expect(refused.mode == .pcm && refused.receiverFallback == .refused)
        }
    }

    @Test("Onkyo TX-NR717 lists only MAT and uses stereo IEC for DD, DTS and DD+")
    func onkyoLinks() throws { try checkLinks([BitstreamFormat.trueHDThirdFormatID]) }

    @Test("A Dolby Digital link carries DD and DTS, leaving stereo IEC for DD+")
    func ac3Links() throws { try checkLinks([kAudioFormat60958AC3]) }

    @Test("Pioneer SC-81 always uses the matching link and never substitutes PCM words")
    func pioneerLinks() throws { try checkLinks([kAudioFormat60958AC3, Self.cec3, BitstreamFormat.trueHDThirdFormatID]) }

    @Test("An optical output with no compressed list uses stereo IEC at the exact clock")
    func opticalLinks() throws { try checkLinks([], display: false) }

    @Test("An empty list also permits stereo IEC on display links")
    func noFormats() throws { try checkLinks([]) }

    @Test("A shared output refuses every burst before even checking the device rate")
    func ownership() {
        for codec in ["Dolby Digital", "Dolby Digital Plus", "DTS", "Dolby TrueHD"] {
            for device in [Self.receiver, TrueHDOutputTests.receiver(nil)] {
                let plan = FormatPlanner.plan(source: TrueHDOutputTests.source(codec: codec), device: device, bitstream: true)
                guard plan.mode == .bitstream else { continue }
                do {
                    _ = try OutputSession(deviceID: kAudioObjectUnknown, plan: plan, exclusive: false, leavingFormatAlone: true)
                    Issue.record("Opened a shared bitstream")
                } catch let error as CoreAudioError {
                    #expect(error.operation == String(localized: "Bitstream requires exclusive, bit-transparent output"))
                } catch { Issue.record(error) }
            }
        }
    }

    @Test("Refusing these formats doesn't touch TrueHD, nor the other way round")
    func refusals() {
        let hd = TrueHDOutputTests.source(codec: "Dolby TrueHD"), dd = TrueHDOutputTests.source(codec: "Dolby Digital", channels: 6)
        #expect(FormatPlanner.plan(source: hd, device: Self.receiver, bitstream: true, linkFormatRefused: true).encodedFormatID == BitstreamFormat.trueHDThirdFormatID)
        #expect(FormatPlanner.plan(source: dd, device: Self.receiver, bitstream: true, trueHDRefused: true).encodedFormatID == kAudioFormat60958AC3)
    }

    @Test("Only a held display link narrows and matches 16 bits", arguments: [kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort])
    func shared(transport: UInt32) throws {
        let formats = BitstreamLinkTests.receiver()
        let wide = try #require(formats.first { $0.mFormat.mChannelsPerFrame == 8 && $0.mFormat.mBitsPerChannel == 24 }).mFormat
        for held in [false, true] {
            for bits in [16, 24] {
                var plan = OutputPlan(mode: .pcm, deviceSampleRate: 192_000, decodedSampleRate: 192_000, physicalBitDepth: bits,
                                      channels: 2, dsdConvertedToPCM: false, reason: "")
                if bits == 16 { plan.sixteenBit = .requested }
                let request = DeviceControl.physicalRequest(plan, transport: transport, held: held)
                let best = try #require(DeviceControl.bestPhysicalFormat(formats, rate: plan.deviceSampleRate, channels: 2, bitDepth: request.bits,
                                                                         current: wide, narrowOnRateChange: request.narrow))
                #expect(best.mChannelsPerFrame == (held ? 2 : 8))
                #expect(best.mBitsPerChannel == (held ? UInt32(bits) : 24))
            }
        }
    }

    @Test("A change of word length renegotiates the link, so stereo takes two channels then")
    func narrows() throws {
        func pcm(_ bits: UInt32, _ channels: UInt32) -> AudioStreamBasicDescription {
            let bytes = bits == 16 ? 2 * channels : 4 * channels
            return AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger,
                                               mBytesPerPacket: bytes, mFramesPerPacket: 1, mBytesPerFrame: bytes, mChannelsPerFrame: channels, mBitsPerChannel: bits, mReserved: 0)
        }
        let all = [16, 24].flatMap { b in [2, 8].map { AudioStreamRangedDescription(mFormat: pcm(b, $0), mSampleRateRange: AudioValueRange(mMinimum: 48_000, mMaximum: 48_000)) } }
        let changed = try #require(DeviceControl.bestPhysicalFormat(all, rate: 48_000, channels: 2, bitDepth: 16, current: pcm(24, 8), narrowOnRateChange: true))
        #expect(changed.mBitsPerChannel == 16 && changed.mChannelsPerFrame == 2)
        let same = try #require(DeviceControl.bestPhysicalFormat(all, rate: 48_000, channels: 2, bitDepth: 24, current: pcm(24, 8), narrowOnRateChange: true))
        #expect(same.mBitsPerChannel == 24 && same.mChannelsPerFrame == 8)
    }
}
