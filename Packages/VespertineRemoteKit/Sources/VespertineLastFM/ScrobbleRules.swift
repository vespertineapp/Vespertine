//
// Vespertine: when a song counts as a Last.fm scrobble (https://www.last.fm/api/scrobbling): it is longer than 30 seconds,
// and it has been listened to for half its length or four minutes, whichever comes first.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation

public enum ScrobbleRules {
    /// A song this long or shorter is never scrobbled.
    public static let shortestSong: TimeInterval = 30
    /// Listening this long always counts, however long the song.
    public static let longestWait: TimeInterval = 240

    /// How long a song of `duration` has to be listened to, or nil when it is too short to count at all (or its length
    /// isn't known: a stream that reports none has no half to measure).
    public static func listeningNeeded(duration: TimeInterval) -> TimeInterval? {
        guard duration.isFinite, duration > shortestSong else { return nil }
        return min(duration / 2, longestWait)
    }

    public static func isDue(listened: TimeInterval, duration: TimeInterval) -> Bool {
        guard let needed = listeningNeeded(duration: duration) else { return false }
        return listened >= needed
    }
}

/// Follows what is playing and says when a play counts. Fed the same two things the player knows: a song started, and,
/// every moment, whether music is being heard. Only listening adds up, so a pause adds nothing, and a seek neither adds
/// nor takes away (jumping to the middle is not a listen). A song started again, by repeat or by choosing it again, is a
/// new play with its own time. Each song of a gapless run, and each track of a CUE sheet's one file, is started on its own.
public struct ScrobbleTracker: Sendable {
    private struct Playing {
        var track: LastFMTrack
        var startedAt: Date
        var listened: TimeInterval = 0
        var counted = false
    }

    private var playing: Playing?
    private var lastTick: Date?
    /// The most one tick adds, so a stalled poll (the Mac asleep, the app suspended) is not a listen.
    public static let longestTick: TimeInterval = 1

    public init() {}

    public var listened: TimeInterval { playing?.listened ?? 0 }
    public var isCounted: Bool { playing?.counted ?? false }

    /// A song started (or started over).
    public mutating func start(_ track: LastFMTrack, at date: Date) {
        playing = Playing(track: track, startedAt: date)
        lastTick = nil
    }

    /// Nothing is playing any more.
    public mutating func stop() {
        playing = nil
        lastTick = nil
    }

    /// Called often (once a second is enough) with whether music is being heard right now. Returns the play the moment it
    /// counts, once.
    public mutating func tick(now: Date, listening: Bool) -> LastFMPlay? {
        defer { lastTick = listening ? now : nil }
        guard var song = playing else { return nil }
        if listening, let last = lastTick { song.listened += max(0, min(now.timeIntervalSince(last), Self.longestTick)) }
        var due: LastFMPlay?
        if !song.counted, ScrobbleRules.isDue(listened: song.listened, duration: TimeInterval(song.track.duration ?? 0)) {
            song.counted = true
            due = LastFMPlay(track: song.track, timestamp: Int(song.startedAt.timeIntervalSince1970))
        }
        playing = song
        return due
    }
}
