// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
import VespertineAudio
import VespertineReceiver
@testable import Vespertine

@MainActor
struct HDMIReceiverSignalPathTests {
    private func path() -> SignalPath {
        let source = SourceFormat(encoding: .lossy, codec: "Dolby Digital Plus", sampleRate: 48_000, bitDepth: nil, channels: 6)
        let stage = SignalPath.RendererStage(name: "Example", protocolName: "UPnP AV", processing: [],
                                             sentCodec: source.codec, sentSampleRate: 48_000, sentBitDepth: nil,
                                             sentChannels: 6, gapless: false)
        return SignalPath.renderer(stage, source: source, decoderName: source.codec, volume: .fixed)
    }

    @Test func digitalPlusPayload() {
        var path = path()
        #expect(HDMIReceiverModel.format(path) == nil)
        path.renderer = nil
        path.plan.mode = .bitstream
        path.plan.deviceSampleRate = 192_000
        path.plan.channels = 2
        #expect(HDMIReceiverModel.format(path) == ReceiverPlan(codec: .dolbyDigitalPlus, rateHz: 48_000, channels: 6))
        path.source.codec = "Dolby TrueHD"
        path.plan.deviceSampleRate = 768_000
        path.plan.channels = 8
        #expect(HDMIReceiverModel.format(path) == ReceiverPlan(codec: .trueHD, rateHz: 48_000, channels: 6))
    }

    /// Rendered locally an Atmos song counts 7.1.4 speakers. Sent as is, the stream still carries its 7.1 bed.
    @Test func atmosSentAsIs() {
        var path = path()
        path.renderer = nil
        path.plan.mode = .bitstream
        path.source.codec = "Dolby Atmos (TrueHD)"
        path.source.channels = 8
        #expect(HDMIReceiverModel.format(path) == ReceiverPlan(codec: .trueHD, rateHz: 48_000, channels: 8, atmos: true))
        path.source.codec = "Dolby Atmos"
        path.source.channels = 6
        #expect(HDMIReceiverModel.format(path) == ReceiverPlan(codec: .dolbyDigitalPlus, rateHz: 48_000, channels: 6, atmos: true))
    }

    @Test func pcmAndPackedOutput() {
        var path = path()
        path.renderer = nil
        path.plan.deviceSampleRate = 44_100
        path.plan.deviceChannelCount = 2
        #expect(HDMIReceiverModel.format(path) == ReceiverPlan(codec: .pcm, rateHz: 44_100, channels: 2))
        path.plan.packed = TrueHDPack(formatID: BitstreamFormat.trueHDFormatID, carrierRate: 705_600, channels: 6)
        #expect(HDMIReceiverModel.format(path) == ReceiverPlan(codec: .trueHD, rateHz: 44_100, channels: 6))
        path.plan.mode = .dop
        #expect(HDMIReceiverModel.format(path) == nil)
    }

    @Test func lastStepToneFollowsVerdict() {
        let plan = ReceiverPlan(codec: .dolbyDigitalPlus, rateHz: 48_000, channels: 6)
        let confirmed = HDMIReceiverModel.step(plan: plan, model: "SC-81", codec: .dolbyDigitalPlus, rateHz: 48_000, channels: 6,
                                               listeningMode: "Stereo", verdict: .confirmed)
        #expect(confirmed.title == "Pioneer SC-81 receives Dolby Digital Plus, 48\u{00A0}kHz, 5.1")
        #expect(confirmed.detail == "Plays it as: Stereo")
        #expect(confirmed.value == "confirmed" && confirmed.tone == .good)

        let different = HDMIReceiverModel.step(plan: plan, model: "TX-NR717", codec: .pcm, rateHz: 48_000, channels: 2,
                                               listeningMode: nil, verdict: .different)
        #expect(different.title == "Onkyo TX-NR717 receives PCM, 48\u{00A0}kHz, Stereo")
        #expect(different.detail == "Vespertine sent Dolby Digital Plus, 48\u{00A0}kHz, 5.1.")
        #expect(different.value == "different" && different.tone == .changed)

        // Before lock, or with fields missing, nothing is claimed either way.
        let unknown = HDMIReceiverModel.step(plan: plan, model: "SC-81", codec: .dolbyDigitalPlus, rateHz: nil, channels: 6,
                                             listeningMode: nil, verdict: .unknown)
        #expect(unknown.title == "Pioneer SC-81 receives Dolby Digital Plus, 5.1")
        #expect(unknown.value.isEmpty && unknown.tone == .plain)
    }
}
