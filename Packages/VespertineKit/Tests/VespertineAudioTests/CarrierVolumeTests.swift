// SPDX-License-Identifier: GPL-3.0-or-later
import CVespertineRT
import Foundation
import Testing
@testable import VespertineAudio

struct CarrierVolumeTests {
    @Test func volumeBoundary() throws {
        let rig = ReceiverSessionTests.Rig()
        rig.settings.digitalVolumeDB = 0
        rig.engine.update(settings: rig.settings)
        #expect(try rig.play("dolby-digital-tones.ac3").mode == .bitstream)
        for db in [-120.0, -20, -10, -0.1, 0] {
            rig.settings.digitalVolumeDB = db
            rig.engine.update(settings: rig.settings)
            try rig.sync()
            let session = try #require(rig.engine.currentSessionForTesting)
            #expect(session.plan.mode == (db < 0 ? .pcm : .bitstream))
            #expect(abs(nrt_context_gain(session.context) - pow(10, db / 20)) < 0.00001)
        }
        #expect(rig.attempts.withLock { $0.map(\.mode) } == [.bitstream, .pcm, .bitstream])
    }

    @Test func nativeDSD() {
        let rig = ReceiverSessionTests.Rig()
        let formats = [PhysicalFormat(minRate: 44_100, maxRate: 384_000, bitDepth: 24, isInteger: true, isMixable: true, channels: 2)]
        let caps = DeviceCapabilities(sampleRates: [176_400, 352_800], physicalFormats: formats, outputChannels: 2, supportsDoP: true)
        let source = SourceFormat(encoding: .dsd, codec: "DSF", sampleRate: 2_822_400, bitDepth: 1, channels: 2)
        for db: Double? in [nil, 0, -1, -120] {
            rig.settings.digitalVolumeDB = db
            let plan = rig.engine.forecastPlan(source: source, item: PlayableItem(url: URL(fileURLWithPath: "/a.dsf")),
                                               device: ReceiverSessionTests.output(caps, transport: .usb), settings: rig.settings, bitstream: false)
            #expect(plan.mode == ((db ?? 0) < 0 ? .pcm : .dop))
        }
    }
}
