// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VespertineAudio

struct QueuedMeterTests {
    @Test(arguments: [false, true])
    func switchMode(_ intoBitstream: Bool) throws {
        let rig = ReceiverSessionTests.Rig()
        let engine = rig.engine
        let pcm = try TrueHDPackingTests.writeWAV(rate: 48_000, channels: 6, seconds: 2)
        defer { engine.stopAndWait(); try? FileManager.default.removeItem(at: pcm) }
        let dts = TrueHDBitstreamTests.url("dts-tones.dts")
        let first = PlayableItem(url: intoBitstream ? pcm : dts)
        let next = PlayableItem(url: intoBitstream ? dts : pcm)
        if !intoBitstream {
            rig.settings.packTrueHDDeviceUIDs = ["port"]
            engine.update(settings: rig.settings)
        }
        engine.nextItemProvider = { $0.id == first.id ? next : nil }
        engine.play(first)
        try rig.sync()
        let out = try #require(engine.currentSessionForTesting?.simulated)
        try #require(rig.wait { engine.snapshot.item?.id == first.id && (intoBitstream || engine.snapshot.bedMeters != nil) })
        try #require(rig.wait {
            if !out.isShutDown { _ = out.advance(seconds: 0.05) }
            return engine.snapshot.item?.id == next.id
        })
        if intoBitstream {
            #expect(engine.currentSessionForTesting?.plan.mode == .bitstream)
            #expect(rig.wait { engine.snapshot.bedMeters?.layout == "5.1" })
        } else {
            #expect(engine.currentSessionForTesting?.plan.packed != nil)
            #expect(engine.snapshot.bedMeters == nil)
        }
    }
}
