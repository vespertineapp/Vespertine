// SPDX-License-Identifier: GPL-3.0-or-later
import CVespertineRT
import Foundation
import Testing
@testable import VespertineAudio

struct SceneHoldTests {
    @Test(arguments: [false, true])
    func slowJoin(_ chooseDuringHold: Bool) throws {
        let rig = ReceiverSessionTests.Rig()
        let engine = rig.engine
        let a = try SceneMixTests.repeatedJOC(2)
        let b = try SceneMixTests.repeatedJOC(10)
        defer { engine.stopAndWait(); for url in [a, b] { try? FileManager.default.removeItem(at: url) } }
        rig.settings.atmosBySystem = false
        rig.settings.bitstreamDeviceUIDs = []
        engine.update(settings: rig.settings)
        if !chooseDuringHold { engine.setSceneMix(.channels) }
        let next = PlayableItem(url: b)
        let held = Locked(false)
        engine.nextItemProvider = { [weak engine] item in
            guard item.url == a, let session = engine?.currentSessionForTesting else { return nil }
            _ = session.simulated?.advance(seconds: 2)
            if chooseDuringHold { engine?.setSceneMix(.channels) }
            held.withLock { $0 = nrt_context_is_starved(session.context) }
            return next
        }
        engine.play(PlayableItem(url: a))
        try rig.sync()
        let session = try #require(engine.currentSessionForTesting)
        let out = try #require(session.simulated)
        try #require(rig.wait {
            if !held.withLock({ $0 }) { _ = out.advance(seconds: 0.04) }
            return held.withLock { $0 }
        })
        #expect(rig.wait {
            _ = out.advance(seconds: 0.01)
            return !nrt_context_is_starved(session.context) && engine.snapshot.item?.id == next.id
        })
    }
}
