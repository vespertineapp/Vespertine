//
// Vespertine: when a play counts: the thresholds, and what a pause, a seek, a repeat and a gapless or CUE run do to them.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
import Testing
@testable import VespertineLastFM

@Suite struct ScrobbleRulesTests {
    @Test func aSongNeedsHalfItsLengthOrFourMinutesWhicheverIsLess() {
        #expect(ScrobbleRules.listeningNeeded(duration: 100) == 50)
        #expect(ScrobbleRules.listeningNeeded(duration: 479) == 239.5)
        #expect(ScrobbleRules.listeningNeeded(duration: 480) == 240)
        #expect(ScrobbleRules.listeningNeeded(duration: 3600) == 240)
    }

    @Test func aSongOfThirtySecondsOrLessNeverCounts() {
        #expect(ScrobbleRules.listeningNeeded(duration: 30) == nil)
        #expect(ScrobbleRules.listeningNeeded(duration: 12) == nil)
        #expect(ScrobbleRules.listeningNeeded(duration: 30.5) == 15.25)
        #expect(!ScrobbleRules.isDue(listened: 500, duration: 29))
        #expect(!ScrobbleRules.isDue(listened: 500, duration: 0))
        #expect(!ScrobbleRules.isDue(listened: 500, duration: .nan))
    }

    @Test func theThresholdIsInclusive() {
        #expect(!ScrobbleRules.isDue(listened: 99.9, duration: 200))
        #expect(ScrobbleRules.isDue(listened: 100, duration: 200))
        #expect(ScrobbleRules.isDue(listened: 240, duration: 1800))
        #expect(!ScrobbleRules.isDue(listened: 239, duration: 1800))
    }

    // MARK: The tracker

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// Plays `seconds` of listening in one-second ticks from `from`; returns the plays that came due and the time reached.
    private func listen(_ tracker: inout ScrobbleTracker, from: Date, seconds: Int, listening: Bool = true) -> (plays: [LastFMPlay], at: Date) {
        var plays: [LastFMPlay] = []
        var at = from
        for _ in 0..<seconds {
            at = at.addingTimeInterval(1)
            if let play = tracker.tick(now: at, listening: listening) { plays.append(play) }
        }
        return (plays, at)
    }

    @Test func aPlayCountsOnceAtTheThresholdWithTheTimeTheSongStarted() {
        var tracker = ScrobbleTracker()
        tracker.start(song(duration: 200), at: t0)
        _ = tracker.tick(now: t0, listening: true)
        let first = listen(&tracker, from: t0, seconds: 99)
        #expect(first.plays.isEmpty)
        let second = listen(&tracker, from: first.at, seconds: 120)
        #expect(second.plays.count == 1)
        #expect(second.plays.first?.timestamp == 1_800_000_000)
        #expect(second.plays.first?.track == song(duration: 200))
        #expect(tracker.isCounted)
    }

    @Test func pausedTimeIsNotListening() {
        var tracker = ScrobbleTracker()
        tracker.start(song(duration: 100), at: t0)
        _ = tracker.tick(now: t0, listening: true)
        var run = listen(&tracker, from: t0, seconds: 30)
        run = listen(&tracker, from: run.at, seconds: 600, listening: false)
        #expect(run.plays.isEmpty && tracker.listened == 30)
        // Playing again picks up where it left off, without counting the pause as a step.
        run = listen(&tracker, from: run.at, seconds: 19)
        #expect(run.plays.isEmpty)
        run = listen(&tracker, from: run.at, seconds: 2)
        #expect(run.plays.count == 1)
    }

    @Test func aStalledPollIsNotAListen() {
        var tracker = ScrobbleTracker()
        tracker.start(song(duration: 100), at: t0)
        _ = tracker.tick(now: t0, listening: true)
        // The Mac slept for an hour in the middle of the song.
        #expect(tracker.tick(now: t0.addingTimeInterval(3600), listening: true) == nil)
        #expect(tracker.listened == 1)
    }

    @Test func seekingForwardOrBackNeitherAddsNorTakesAway() {
        var tracker = ScrobbleTracker()
        tracker.start(song(duration: 240), at: t0)
        _ = tracker.tick(now: t0, listening: true)
        var run = listen(&tracker, from: t0, seconds: 60)
        // A seek is the player moving its position: the tracker isn't told, and listening goes on the same.
        run = listen(&tracker, from: run.at, seconds: 59)
        #expect(run.plays.isEmpty && tracker.listened == 119)
        run = listen(&tracker, from: run.at, seconds: 1)
        #expect(run.plays.count == 1)
    }

    @Test func jumpingStraightToTheEndIsNotAListen() {
        var tracker = ScrobbleTracker()
        tracker.start(song(duration: 200), at: t0)
        _ = tracker.tick(now: t0, listening: true)
        let run = listen(&tracker, from: t0, seconds: 5)
        #expect(run.plays.isEmpty)
        tracker.stop()
        #expect(tracker.tick(now: run.at.addingTimeInterval(1), listening: true) == nil)
    }

    @Test func aRepeatedSongIsANewPlayWithANewTime() {
        var tracker = ScrobbleTracker()
        let repeated = song(duration: 60)
        tracker.start(repeated, at: t0)
        _ = tracker.tick(now: t0, listening: true)
        let first = listen(&tracker, from: t0, seconds: 31)
        #expect(first.plays.count == 1 && first.plays[0].timestamp == 1_800_000_000)
        // Past the threshold the same pass counts no more.
        let rest = listen(&tracker, from: first.at, seconds: 29)
        #expect(rest.plays.isEmpty)
        // The song comes round again.
        tracker.start(repeated, at: rest.at)
        _ = tracker.tick(now: rest.at, listening: true)
        let second = listen(&tracker, from: rest.at, seconds: 31)
        #expect(second.plays.count == 1)
        #expect(second.plays[0].timestamp == 1_800_000_060)
        #expect(second.plays[0].id != first.plays[0].id)
    }

    @Test func aSongLeftBeforeTheThresholdLeavesNothingToTheNext() {
        var tracker = ScrobbleTracker()
        tracker.start(song("One", duration: 200), at: t0)
        _ = tracker.tick(now: t0, listening: true)
        var run = listen(&tracker, from: t0, seconds: 99)
        tracker.start(song("Two", duration: 200), at: run.at)
        #expect(tracker.listened == 0)
        _ = tracker.tick(now: run.at, listening: true)
        run = listen(&tracker, from: run.at, seconds: 100)
        #expect(run.plays.map(\.track.title) == ["Two"])
    }

    @Test func gaplessAndCueTracksCountAsSeparateSongs() {
        // Three tracks cut from one file, each started on its own with its own length and number.
        var tracker = ScrobbleTracker()
        var plays: [LastFMPlay] = []
        var at = t0
        for number in 1...3 {
            let cue = LastFMTrack(artist: "Band", title: "Track \(number)", album: "Live", albumArtist: "Band", trackNumber: number, duration: 120)
            tracker.start(cue, at: at)
            _ = tracker.tick(now: at, listening: true)
            let run = listen(&tracker, from: at, seconds: 120)
            plays += run.plays
            at = run.at
        }
        #expect(plays.map(\.track.title) == ["Track 1", "Track 2", "Track 3"])
        #expect(plays.map(\.track.trackNumber) == [1, 2, 3])
        #expect(plays.map(\.timestamp) == [1_800_000_000, 1_800_000_120, 1_800_000_240])
    }

    @Test func aCueTrackUnderThirtySecondsDoesNotCount() {
        var tracker = ScrobbleTracker()
        tracker.start(song(duration: 25), at: t0)
        _ = tracker.tick(now: t0, listening: true)
        #expect(listen(&tracker, from: t0, seconds: 25).plays.isEmpty)
    }
}
