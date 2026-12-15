import Foundation
import Testing
import VespertineLastFM
import VespertineLibrary
@testable import Vespertine

/// What the app tells Last.fm about a song, and the Last.fm settings. The scrobble rules, the signing and the queue are
/// tested in VespertineRemoteKit (VespertineLastFMTests).
@MainActor
@Suite struct LastFMAppTests {
    private func track(_ fields: [String: Any] = [:]) throws -> Track {
        var json: [String: Any] = [
            "location": "/m/a.flac", "filePath": "/m/a.flac", "fileSize": 1, "modifiedAt": 0, "addedAt": 0, "codec": "FLAC",
            "isLossless": true, "isDSD": false, "sampleRate": 44_100, "channels": 2, "duration": 215.4, "title": "Song",
            "compilation": false, "extraTags": [String: String](), "playCount": 0, "isMissing": false,
        ]
        json.merge(fields) { $1 }
        return try JSONDecoder().decode(Track.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func aSongIsDescribedWithEverythingTheLibraryKnows() throws {
        let song = try #require(LastFMTrack(track([
            "artist": "Artist", "album": "Album", "albumArtist": "Album Artist", "trackNumber": 4,
            "musicBrainzRecordingID": "b1a9c0e9-d987-4042-ae91-78d6a3267d69"])))
        #expect(song == LastFMTrack(artist: "Artist", title: "Song", album: "Album", albumArtist: "Album Artist", trackNumber: 4,
                                    duration: 215, mbid: "b1a9c0e9-d987-4042-ae91-78d6a3267d69"))
    }

    @Test func theAlbumArtistStandsInForAMissingArtistAndUnknownThingsAreLeftOut() throws {
        let song = try #require(LastFMTrack(track(["albumArtist": "Band", "album": "Unknown Album", "trackNumber": 0, "duration": 0.2])))
        #expect(song.artist == "Band" && song.album == nil && song.trackNumber == nil && song.duration == nil && song.mbid == nil)
    }

    @Test func aSongWithoutAnArtistOrATitleIsNotSent() throws {
        #expect(LastFMTrack(try track()) == nil)
        #expect(LastFMTrack(try track(["artist": "  "])) == nil)
        #expect(LastFMTrack(try track(["artist": "Unknown Artist"])) == nil)
        #expect(LastFMTrack(try track(["artist": "A", "title": " "])) == nil)
    }

    @Test func aCueTrackIsItsOwnSongWithItsOwnLength() throws {
        let cue = try #require(LastFMTrack(track(["artist": "Band", "location": "/m/Live.flac#2", "title": "Second", "trackNumber": 2,
                                                  "cueStartFrame": 9_000, "cueFrameLength": 18_000, "duration": 240])))
        #expect(cue.title == "Second" && cue.trackNumber == 2 && cue.duration == 240)
    }

    @Test func theSettingsStartOnButNothingIsSentUntilAccountIsConnected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-lastfm-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = root.appendingPathComponent("defaults.plist").path
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let settings = AppSettings(defaults: defaults, dataDirectory: root)
        #expect(settings.lastFMScrobble && settings.lastFMNowPlaying)
        let lastFM = LastFMModel(settings: settings)
        // No account yet: a song starting, and ticks, leave nothing to send.
        lastFM.songStarted(try track(["artist": "A"]), at: .now)
        lastFM.tick(now: .now, listening: true)
        #expect(lastFM.status.user == nil && lastFM.status.queued == 0)
        #expect(lastFM.profileURL == nil)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("LastFM").path))
    }
}
