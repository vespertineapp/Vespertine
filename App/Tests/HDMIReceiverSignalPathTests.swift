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
}
