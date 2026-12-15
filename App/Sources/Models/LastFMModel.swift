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

@Observable
@MainActor
final class LastFMModel {
    /// The key and secret the build carries (App/Config/LastFM.xcconfig); nil without them, and then Settings shows no
    /// Last.fm and nothing is ever sent.
    nonisolated static let config: LastFMConfig? = LastFMConfig.fromBuild(
        apiKey: Bundle.main.object(forInfoDictionaryKey: "VespertineLastFMAPIKey"),
        secret: Bundle.main.object(forInfoDictionaryKey: "VespertineLastFMSharedSecret"))

    private(set) var status = LastFMStatus()
    /// The last sign-in attempt ended without a connection (the page was not approved in time, or Last.fm said no).
    private(set) var signInFailed = false
    /// Said once the account has been read from the keychain.
    private(set) var ready = false

    var isAvailable: Bool { Self.config != nil }
    var isSigningIn: Bool { status.account == .awaitingApproval }

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let queueURL: URL
    @ObservationIgnored private var service: LastFMService?
    @ObservationIgnored private var tracker = ScrobbleTracker()
    @ObservationIgnored private var signIn: Task<Void, Never>?
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var previewing = false

    init(settings: AppSettings) {
        self.settings = settings
        queueURL = settings.dataDirectory.appendingPathComponent("LastFM", isDirectory: true).appendingPathComponent("queue.json")
    }

    /// Opens the account and sends what a last run left in the queue. Safe to call again.
    func start() {
        guard let config = Self.config, starting == nil else { return }
        let url = queueURL
        starting = Task { [weak self] in
            // The keychain read can prompt: off the main thread.
            let service = await Task.detached(priority: .utility) {
                LastFMService(config: config, credentials: LastFMKeychain(), queueURL: url, log: { lastFMLog.info("\($0, privacy: .public)") })
            }.value
            guard let self else { return }
            self.service = service
            await service.observe { [weak self] status in Task { @MainActor in if self?.previewing == false { self?.status = status } } }
            self.ready = true
            await service.resume()
        }
    }

    // MARK: Account

    func connect() {
        guard let service, signIn == nil else { return }
        signInFailed = false
        signIn = Task { [weak self] in
            do {
                let url = try await service.beginSignIn()
                NSWorkspace.shared.open(url)
                let result = await service.awaitApproval()
                if case .connected = result {} else if !Task.isCancelled { self?.signInFailed = true }
            } catch {
                lastFMLog.error("Last.fm sign-in couldn't start: \(String(describing: error), privacy: .public)")
                self?.signInFailed = true
            }
            self?.signIn = nil
        }
    }

    /// Gives up waiting for the approval in the browser.
    func cancelConnect() {
        signIn?.cancel()
        signIn = nil
        signInFailed = false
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
        signInFailed = state == "failed"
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
