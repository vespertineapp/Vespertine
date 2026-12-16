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

// MARK: The key the listener enters

private final class MemoryKeyStore: LastFMKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var config: LastFMConfig?
    var refuses = false
    init(_ config: LastFMConfig? = nil) { self.config = config }
    var current: LastFMConfig? { lock.withLock { config } }
    func load() -> LastFMConfig? { current }
    func save(_ config: LastFMConfig?) -> Bool { lock.withLock { if !refuses { self.config = config }; return !refuses } }
}

private final class MemorySession: LastFMCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var session: LastFMSession?
    init(_ session: LastFMSession? = nil) { self.session = session }
    var current: LastFMSession? { lock.withLock { session } }
    func load() -> LastFMSession? { current }
    func save(_ session: LastFMSession?) -> Bool { lock.withLock { self.session = session }; return true }
}

/// Answers every call with the same thing, and keeps what it was asked.
private final class FixedLastFM: LastFMTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Result<(String, Int), URLError>
    private var bodies: [String] = []
    init(_ text: String = #"{"token":"tok"}"#, status: Int = 200) { answer = .success((text, status)) }
    static func error(_ code: Int) -> FixedLastFM { FixedLastFM(#"{"error":\#(code),"message":"no"}"#, status: 403) }
    static var offline: FixedLastFM { let t = FixedLastFM(); t.lock.withLock { t.answer = .failure(URLError(.notConnectedToInternet)) }; return t }
    var requests: [String] { lock.withLock { bodies } }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        lock.withLock { bodies.append(String(decoding: request.httpBody ?? Data(), as: UTF8.self)) }
        switch lock.withLock({ answer }) {
        case .success(let (text, status)): return (Data(text.utf8), status)
        case .failure(let error): throw error
        }
    }
}

@MainActor
@Suite struct LastFMKeyModelTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-lastfm-key-\(UUID())")
    private let build = LastFMConfig(apiKey: "build-key", secret: "build-secret")
    private let own = LastFMConfig(apiKey: "own-key", secret: "own-secret")

    private func model(build: LastFMConfig? = nil, store: MemoryKeyStore = MemoryKeyStore(), session: MemorySession = MemorySession(),
                       transport: FixedLastFM = FixedLastFM()) throws -> LastFMModel {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = root.appendingPathComponent("defaults.plist").path
        let settings = AppSettings(defaults: try #require(UserDefaults(suiteName: suite)), dataDirectory: root)
        return LastFMModel(settings: settings, buildConfig: build, keyStore: store, credentials: session, transport: transport)
    }

    @Test func withoutAnyKeyThereIsNoAccountToConnectAndNothingIsSent() async throws {
        let transport = FixedLastFM()
        let lastFM = try model(transport: transport)
        lastFM.start()
        await lastFM.waitUntilReady()
        #expect(lastFM.ready && lastFM.keySource == .none && !lastFM.hasKey)
        lastFM.connect()
        #expect(lastFM.status.account == .signedOut && transport.requests.isEmpty)
    }

    @Test func aBuildKeyAloneStillWorksAsBefore() async throws {
        let lastFM = try model(build: build)
        lastFM.start()
        await lastFM.waitUntilReady()
        #expect(lastFM.keySource == .build && lastFM.hasKey)
    }

    @Test func aSavedKeyIsLoadedAtLaunchAndOverridesTheBuilds() async throws {
        let lastFM = try model(build: build, store: MemoryKeyStore(own))
        lastFM.start()
        await lastFM.waitUntilReady()
        #expect(lastFM.keySource == .own && lastFM.activeKey == own)
    }

    @Test func aKeyLastFmAcceptsIsSavedAndUsed() async throws {
        let store = MemoryKeyStore(), transport = FixedLastFM()
        let lastFM = try model(store: store, transport: transport)
        lastFM.start()
        await lastFM.waitUntilReady()
        let saved = await lastFM.saveKey(apiKey: " own-key ", secret: "own-secret\n")
        #expect(saved && store.current == own && lastFM.keySource == .own && lastFM.keyEntry == .idle)
        #expect(transport.requests.count == 1 && transport.requests[0].contains("method=auth.getToken") && transport.requests[0].contains("api_key=own-key"))
    }

    @Test(arguments: [(10, LastFMKeyCheck.invalidKey), (13, .invalidSecret), (26, .suspended)])
    func aKeyLastFmRefusesIsNotSaved(code: Int, expected: LastFMKeyCheck) async throws {
        let store = MemoryKeyStore()
        let lastFM = try model(store: store, transport: .error(code))
        lastFM.start()
        await lastFM.waitUntilReady()
        let saved = await lastFM.saveKey(apiKey: "own-key", secret: "own-secret")
        #expect(!saved && store.current == nil && lastFM.keySource == .none && lastFM.keyEntry == .rejected(expected))
    }

    @Test func whenLastFmCannotBeReachedTheKeyIsNotSavedAndTheListenerIsToldSo() async throws {
        let store = MemoryKeyStore()
        let lastFM = try model(store: store, transport: .offline)
        lastFM.start()
        await lastFM.waitUntilReady()
        #expect(await lastFM.saveKey(apiKey: "own-key", secret: "own-secret") == false)
        #expect(store.current == nil && lastFM.keyEntry == .rejected(.unreachable))
    }

    @Test func halfAKeyIsToldApartWithoutAskingLastFm() async throws {
        let transport = FixedLastFM()
        let lastFM = try model(transport: transport)
        lastFM.start()
        await lastFM.waitUntilReady()
        #expect(await lastFM.saveKey(apiKey: "own-key", secret: "  ") == false)
        #expect(lastFM.keyEntry == .notEntered && transport.requests.isEmpty)
    }

    @Test func aKeychainThatRefusesTheKeyLeavesItUnsaved() async throws {
        let store = MemoryKeyStore()
        store.refuses = true
        let lastFM = try model(store: store)
        lastFM.start()
        await lastFM.waitUntilReady()
        #expect(await lastFM.saveKey(apiKey: "own-key", secret: "own-secret") == false)
        #expect(lastFM.keyEntry == .notSaved && lastFM.keySource == .none)
    }

    @Test func aDifferentKeySignsOutTheOldSession() async throws {
        let session = MemorySession(LastFMSession(key: "sk", user: "alex"))
        let lastFM = try model(build: build, session: session)
        lastFM.start()
        await lastFM.waitUntilReady()
        #expect(lastFM.status.user == "alex")
        #expect(await lastFM.saveKey(apiKey: "own-key", secret: "own-secret"))
        #expect(session.current == nil && lastFM.status.user == nil && lastFM.keySource == .own)
    }

    @Test func removingTheOwnKeyFallsBackToTheBuildsOrToNone() async throws {
        let store = MemoryKeyStore(own), session = MemorySession(LastFMSession(key: "sk", user: "alex"))
        let withBuild = try model(build: build, store: store, session: session)
        withBuild.start()
        await withBuild.waitUntilReady()
        await withBuild.removeKey()
        #expect(store.current == nil && session.current == nil && withBuild.keySource == .build && withBuild.status.user == nil)

        let alone = try model(store: MemoryKeyStore(own))
        alone.start()
        await alone.waitUntilReady()
        await alone.removeKey()
        #expect(alone.keySource == .none && !alone.hasKey)
    }

    @Test func aKeyLastFmRefusesAtSignInIsSaidToBeTheKeys() async throws {
        let lastFM = try model(build: build, transport: .error(10))
        lastFM.start()
        await lastFM.waitUntilReady()
        await lastFM.connectAndWait()
        #expect(lastFM.signInFailed && lastFM.signInKeyProblem == .invalidKey)
    }
}
