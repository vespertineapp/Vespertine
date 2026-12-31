// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VespertineAudio

/// A mix chosen just before another song starts, or before a seek, is heard from the start of what plays next. The
/// control must not keep showing it as waiting there.
@Suite("A mix choice waits no longer than its song", .serialized)
struct SceneMixPendingTests {
    @Test("A choice made just before another song or a seek is not shown as waiting on what plays next")
    func endsWithItsSong() throws {
        let first = try SceneMixTests.repeatedJOC(40)
        let second = try SceneMixTests.repeatedJOC(40)
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let run = SceneMixLatencyTests.Run()
        defer { run.engine.stopAndWait() }
        let engine = run.engine
        engine.setSceneMix(.channels)
        engine.play(PlayableItem(url: first))
        try #require(run.reached { (s: EngineSnapshot) -> Bool in
            s.state == .playing && s.signalPath?.sceneMix == .channels && s.signalPath?.sceneMixPending == false
        })
        // Far enough in that the output has read more of this song than the next one reaches in the time allowed below.
        try #require(run.reached { (s: EngineSnapshot) -> Bool in s.position > 6 })

        // As in the hand test: Automatic, and within a second another song.
        engine.setSceneMix(.off)
        Thread.sleep(forTimeInterval: 0.3)
        let next = PlayableItem(url: second)
        engine.play(next)
        try #require(run.reached { (s: EngineSnapshot) -> Bool in s.item?.id == next.id && s.state == .playing && s.position > 0.2 })
        #expect(run.reached(2) { (s: EngineSnapshot) -> Bool in s.signalPath?.sceneMix == .off && s.signalPath?.sceneMixPending == false },
                "the choice made on the song before is still shown as waiting \(engine.snapshot.position) s into the next one")

        // A choice, then at once a seek: the song starts again at the new place with the choice.
        try #require(run.reached { (s: EngineSnapshot) -> Bool in s.position > 6 })
        engine.setSceneMix(.channels)
        engine.seek(to: 1)
        try #require(run.reached { (s: EngineSnapshot) -> Bool in s.state == .playing && s.position > 1.2 && s.position < 4 })
        #expect(run.reached(2) { (s: EngineSnapshot) -> Bool in s.signalPath?.sceneMix == .channels && s.signalPath?.sceneMixPending == false },
                "the choice made before the seek is still shown as waiting at \(engine.snapshot.position) s")
    }
}
