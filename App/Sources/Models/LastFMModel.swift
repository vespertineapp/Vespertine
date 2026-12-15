//
// Vespertine: Last.fm scrobbling: the account, what is sent as songs play, and what Settings shows of it.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import Foundation
import Observation
import os
import VespertineLastFM
import VespertineLibrary

private nonisolated let lastFMLog = Logger(subsystem: "org.szeremeta.vespertine.player", category: "lastfm")

/// The session key and the account name, in the keychain beside the ListenBrainz token. Read once: a read can put up
/// macOS's keychain prompt, so it happens off the main thread, when the service is made.
struct LastFMKeychain: LastFMCredentialStore {
    static let keyAccount = "lastfm-session-key"
    static let userAccount = "lastfm-user"

    func load() -> LastFMSession? {
        guard let key = Keychain.read(Self.keyAccount).value, !key.isEmpty,
              let user = Keychain.read(Self.userAccount).value, !user.isEmpty else { return nil }
        return LastFMSession(key: key, user: user)
    }

    func save(_ session: LastFMSession?) -> Bool {
        let key = Keychain.write(session?.key, account: Self.keyAccount)
        let user = Keychain.write(session?.user, account: Self.userAccount)
        return key == errSecSuccess && user == errSecSuccess
    }
}

/// The listener's own API key and shared secret, in the keychain beside the ListenBrainz token. Read once, off the main
/// thread (a read can put up macOS's keychain prompt).
struct LastFMKeyKeychain: LastFMKeyStore {
    static let keyAccount = "lastfm-api-key"
    static let secretAccount = "lastfm-api-secret"

    func load() -> LastFMConfig? {
        LastFMConfig.entered(apiKey: Keychain.read(Self.keyAccount).value ?? "", secret: Keychain.read(Self.secretAccount).value ?? "")
    }

    func save(_ config: LastFMConfig?) -> Bool {
        let key = Keychain.write(config?.apiKey, account: Self.keyAccount)
        let secret = Keychain.write(config?.secret, account: Self.secretAccount)
        return key == errSecSuccess && secret == errSecSuccess
    }
}

extension LastFMTrack {
    /// The song as Last.fm should hear of it, or nil when there's nothing to say: a song without an artist or a title is
    /// not scrobbled (Last.fm would refuse it, and "Unknown Artist" is not one).
    init?(_ track: Track) {
        let artist = (track.artist ?? track.albumArtist)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !artist.isEmpty, !title.isEmpty, artist != "Unknown Artist" else { return nil }
        let album = track.album?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(artist: artist, title: title,
                  album: album.flatMap { $0.isEmpty || $0 == "Unknown Album" ? nil : $0 },
                  albumArtist: track.albumArtist?.nonEmptyTrimmed,
                  trackNumber: track.trackNumber.flatMap { $0 > 0 ? $0 : nil },
                  duration: track.duration.isFinite && track.duration >= 1 ? Int(track.duration.rounded()) : nil,
                  mbid: track.musicBrainzRecordingID?.nonEmptyTrimmed)
    }
}

private extension String {
    var nonEmptyTrimmed: String? {
        let text = trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// Where the key typed into Settings stands.
enum LastFMKeyEntry: Equatable {
    case idle
    /// Last.fm is being asked whether the key works.
    case checking
    /// A part is empty, or has a space in it: nothing was sent.
    case notEntered
    /// The key works but the keychain wouldn't keep it.
    case notSaved
    /// Last.fm's answer, when it wasn't a yes.
    case rejected(LastFMKeyCheck)
}

@Observable
@MainActor
final class LastFMModel {
    /// The key and secret the build carries, if it does (App/Config/LastFM.xcconfig). Optional: the listener's own key,
    /// typed into Settings, overrides it, and without either Settings asks for one.
    nonisolated static let buildConfig: LastFMConfig? = LastFMConfig.fromBuild(
        apiKey: Bundle.main.object(forInfoDictionaryKey: "VespertineLastFMAPIKey"),
        secret: Bundle.main.object(forInfoDictionaryKey: "VespertineLastFMSharedSecret"))

    private(set) var status = LastFMStatus()
    /// The last sign-in attempt ended without a connection (the page was not approved in time, or Last.fm said no).
    private(set) var signInFailed = false
    /// Last.fm refused the key itself when the sign-in began.
    private(set) var signInKeyProblem: LastFMKeyCheck?
    /// Said once the key and the account have been read from the keychain.
    private(set) var ready = false
    private(set) var keySource: LastFMConfig.Source = .none
    private(set) var activeKey: LastFMConfig?
    private(set) var keyEntry: LastFMKeyEntry = .idle

    var hasKey: Bool { activeKey != nil }
    var isSigningIn: Bool { status.account == .awaitingApproval }

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let queueURL: URL
    @ObservationIgnored private let buildConfig: LastFMConfig?
    @ObservationIgnored private let keyStore: any LastFMKeyStore
    @ObservationIgnored private let credentials: any LastFMCredentialStore
    @ObservationIgnored private let transport: any LastFMTransport
    @ObservationIgnored private var ownKey: LastFMConfig?
    @ObservationIgnored private var service: LastFMService?
    @ObservationIgnored private var tracker = ScrobbleTracker()
    @ObservationIgnored private var signIn: Task<Void, Never>?
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var previewing = false

    init(settings: AppSettings, buildConfig: LastFMConfig? = LastFMModel.buildConfig, keyStore: any LastFMKeyStore = LastFMKeyKeychain(),
         credentials: any LastFMCredentialStore = LastFMKeychain(), transport: any LastFMTransport = LastFMURLSessionTransport()) {
        self.settings = settings
        self.buildConfig = buildConfig
        self.keyStore = keyStore
        self.credentials = credentials
        self.transport = transport
        queueURL = settings.dataDirectory.appendingPathComponent("LastFM", isDirectory: true).appendingPathComponent("queue.json")
        activeKey = buildConfig
        keySource = buildConfig == nil ? .none : .build
    }

    /// Reads the key and the account from the keychain and sends what a last run left in the queue. Safe to call again.
    func start() {
        guard starting == nil else { return }
        let keyStore = keyStore
        starting = Task { [weak self] in
            // The keychain read can prompt: off the main thread.
            let own = await Task.detached(priority: .utility) { keyStore.load() }.value
            guard let self else { return }
            self.ownKey = own
            await self.openService(clearingSession: false)
            self.ready = true
        }
    }

    /// Returns once `start()` has read the keychain and opened the account.
    func waitUntilReady() async { await starting?.value }

    /// Applies the key now in force: retires the service made for the last key and opens one for this one.
    private func openService(clearingSession: Bool) async {
        // A QA preview shows a made-up state: the real account and key stay out of it.
        guard !previewing else { return }
        let choice = LastFMConfig.choose(own: ownKey, build: buildConfig)
        activeKey = choice.config
        keySource = choice.source
        if let old = service {
            service = nil
            await old.stop()
        }
        if !previewing { status = LastFMStatus() }
        if clearingSession {
            // A session belongs to the key that asked for it.
            let credentials = credentials
            await Task.detached(priority: .utility) { credentials.save(nil) }.value
        }
        guard let config = choice.config else { return }
        let url = queueURL, credentials = credentials, transport = transport
        let service = await Task.detached(priority: .utility) {
            LastFMService(config: config, transport: transport, credentials: credentials, queueURL: url,
                          log: { lastFMLog.info("\($0, privacy: .public)") })
        }.value
        self.service = service
        await service.observe { [weak self] status in Task { @MainActor in if self?.previewing == false { self?.status = status } } }
        await service.resume()
    }

    // MARK: The key

    /// Checks the key and secret with Last.fm and, if it accepts them, keeps them in the keychain and uses them from now on.
    /// A key Last.fm refuses, or can't be asked about, is not kept. Returns whether it was.
    @discardableResult
    func saveKey(apiKey: String, secret: String) async -> Bool {
        guard keyEntry != .checking else { return false }
        guard let config = LastFMConfig.entered(apiKey: apiKey, secret: secret) else { keyEntry = .notEntered; return false }
        keyEntry = .checking
        let check = await LastFMAPI(config: config, transport: transport).checkKey()
        guard check == .valid else { keyEntry = .rejected(check); return false }
        let keyStore = keyStore
        let saved = await Task.detached(priority: .utility) { keyStore.save(config) }.value
        guard saved else { keyEntry = .notSaved; return false }
        cancelConnect()
        let changed = config != activeKey
        ownKey = config
        keyEntry = .idle
        signInKeyProblem = nil
        await openService(clearingSession: changed)
        return true
    }

    /// Forgets the listener's own key (and signs out, as the account belongs to it). The build's key, if there is one, takes over.
    func removeKey() async {
        cancelConnect()
        let keyStore = keyStore
        await Task.detached(priority: .utility) { keyStore.save(nil) }.value
        ownKey = nil
        keyEntry = .idle
        signInKeyProblem = nil
        await openService(clearingSession: true)
    }

    func dismissKeyProblem() { if keyEntry != .checking { keyEntry = .idle } }

    // MARK: Account

    func connect() {
        guard signIn == nil, service != nil else { return }
        signIn = Task { [weak self] in
            await self?.signInNow(openingPage: true)
            self?.signIn = nil
        }
    }

    /// The sign-in, run to its end, for the tests (no browser).
    func connectAndWait() async { await signInNow(openingPage: false) }

    private func signInNow(openingPage: Bool) async {
        guard let service else { return }
        signInFailed = false
        signInKeyProblem = nil
        do {
            let url = try await service.beginSignIn()
            if openingPage { NSWorkspace.shared.open(url) }
            let result = await service.awaitApproval()
            if case .connected = result {} else if !Task.isCancelled { signInFailed = true }
        } catch {
            lastFMLog.error("Last.fm sign-in couldn't start: \(String(describing: error), privacy: .public)")
            signInFailed = true
            if let error = error as? LastFMError {
                let check = LastFMKeyCheck(error)
                if check.isKeyProblem { signInKeyProblem = check }
            }
        }
    }

    /// Gives up waiting for the approval in the browser.
    func cancelConnect() {
        signIn?.cancel()
        signIn = nil
        signInFailed = false
        signInKeyProblem = nil
        guard let service else { return }
        Task { await service.cancelSignIn() }
    }

    func disconnect() {
        tracker.stop()
        guard let service else { return }
        Task { await service.signOut() }
    }

    var profileURL: URL? {
        guard let user = status.user else { return nil }
        return URL(string: "https://www.last.fm/user/" + (user.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? user))
    }

    /// QA ONLY (`-VespertineLastFMPreview`): a made-up state for the Settings section, held in memory. It never reaches Last.fm.
    func previewForQA(_ state: String) {
        var shown = LastFMStatus()
        previewing = true
        ready = true
        signInFailed = state == "failed" || state == "badKey"
        signInKeyProblem = state == "badKey" ? .invalidKey : nil
        keyEntry = switch state {
        case "keyChecking": .checking
        case "keyInvalid": .rejected(.invalidKey)
        case "keySecret": .rejected(.invalidSecret)
        case "keyOffline": .rejected(.unreachable)
        case "keyIncomplete": .notEntered
        default: .idle
        }
        let own = LastFMConfig(apiKey: "0f3a9c27d41b86e5a2c07d9e5b1f4a68", secret: "preview")
        switch state {
        case "noKey", "keyChecking", "keyInvalid", "keySecret", "keyOffline", "keyIncomplete": activeKey = nil; keySource = .none
        case "buildKey": activeKey = own; keySource = .build
        default: activeKey = own; keySource = .own
        }
        switch state {
        case "waiting": shown.account = .awaitingApproval
        case "connected": shown.account = .connected(user: "vespertine_listener")
        case "queued": shown.account = .connected(user: "vespertine_listener"); shown.queued = 7; shown.problem = .unreachable
        case "unreachable": shown.account = .connected(user: "vespertine_listener"); shown.queued = 3; shown.problem = .unreachable
        case "slow": shown.account = .connected(user: "vespertine_listener"); shown.queued = 12; shown.problem = .rateLimited
        case "rejected": shown.account = .connected(user: "vespertine_listener"); shown.queued = 2; shown.problem = .applicationRejected
        case "expired": shown.problem = .sessionExpired
        default: break
        }
        status = shown
    }

    // MARK: Playback

    /// A song started (or started over): tell Last.fm what's playing, and begin counting its listening.
    func songStarted(_ track: Track, at date: Date) {
        guard status.user != nil, let song = LastFMTrack(track) else { tracker.stop(); return }
        if settings.lastFMScrobble { tracker.start(song, at: date) } else { tracker.stop() }
        if settings.lastFMNowPlaying, settings.lastFMScrobble, let service { Task { await service.nowPlaying(song) } }
    }

    /// Called as the player polls: whether a song is being heard right now.
    func tick(now: Date, listening: Bool) {
        guard settings.lastFMScrobble, status.user != nil else { return }
        if let play = tracker.tick(now: now, listening: listening), let service { Task { await service.add(play) } }
    }

    func playbackEnded() { tracker.stop() }

    /// Love or unlove the song. Returns whether Last.fm took it.
    func love(_ track: Track, loved: Bool) async -> Bool {
        guard let service, let song = LastFMTrack(track) else { return false }
        return await service.love(song, loved: loved)
    }
}
