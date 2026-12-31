// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VespertineAudio

/// From the moment a seek is asked for, the engine says the song is where it goes: a seek can take a while (a share that
/// has gone quiet, a song rendered up to the new place), and the old position must not come back meanwhile.
@Suite("The position while a seek is under way", .serialized)
struct SeekTargetTests {
    @Test("While a seek waits on a share that has gone quiet, the position said is where it goes, never where the song was")
    func targetWhileWaiting() async throws {
        let rig = try PlayPauseRig()
        rig.share.goQuiet(from: 10 << 20)      // about 16 s in
        defer { rig.share.goQuiet(from: nil) }
        rig.engine.play(rig.item())
        let playing = await rig.wait(timeout: 60) { $0.state == .playing && $0.position > 0.5 }
        try #require(playing, "the song played from its prefix")
        let before = rig.engine.snapshot.position
        rig.engine.seek(to: 20)
        var shown: [Double] = []
        for _ in 0..<40 {
            shown.append(rig.engine.snapshot.position)
            await rig.sleep(ms: 25)
        }
        let waiting = rig.share.readsWaiting > 0
        rig.engine.stop()
        _ = await rig.wait(timeout: 30) { $0.state == .stopped }
        #expect(waiting, "the seek was still waiting on the share")
        let wrong = shown.filter { abs($0 - 20) > 0.5 }
        #expect(wrong.isEmpty, "from \(String(format: "%.2f", before)) s, a seek to 20 s showed \(wrong.count) of \(shown.count) positions elsewhere: \(wrong.prefix(5))")
    }

    @Test("The channel mix that plays while the objects catch up is said to play from the seek until the objects are back")
    func catchingUp() {
        var handoffs = SceneHandoffs()
        #expect(!handoffs.catchingUp(at: 10))
        handoffs.catchUpStart = 480_000
        #expect(!handoffs.catchingUp(at: 9.99))
        #expect(handoffs.catchingUp(at: 10))
        #expect(handoffs.catchingUp(at: 600))
        #expect(!handoffs.onBed(at: 20), "not damage")
        handoffs.catchUpEnd = 960_000
        // The objects are faded in over five milliseconds from there.
        #expect(handoffs.catchingUp(at: 20))
        #expect(!handoffs.catchingUp(at: 20.006))
        #expect(handoffs.trimmed(by: 48_000).catchUpStart == 432_000)
    }
}
