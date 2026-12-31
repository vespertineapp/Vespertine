//
// Vespertine: the Last.fm account and what it sends: sign-in, now playing, and scrobbles through a queue that is kept on
// disk, sent in batches of up to 50, and retried with a growing wait when Last.fm or the network doesn't answer.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation

/// Where the session key is kept (the Keychain, in the apps).
public protocol LastFMCredentialStore: Sendable {
    func load() -> LastFMSession?
    /// Saves the session, or removes it when nil. Returns whether it worked.
    @discardableResult func save(_ session: LastFMSession?) -> Bool
}

public struct LastFMStatus: Equatable, Sendable {
    public enum Account: Equatable, Sendable {
        case signedOut
        /// The browser page is open and Vespertine is waiting for the listener to approve it.
        case awaitingApproval
        case connected(user: String)
    }

    public enum Problem: Equatable, Sendable {
        /// Last.fm no longer accepts the session (error 9): the listener has to connect again.
        case sessionExpired
        /// Last.fm turned the application's key away (10, 13, 26), or wants Pro for the method (33).
        case applicationRejected
        /// Too many calls (29).
        case rateLimited
        /// Last.fm or the network isn't answering; the queue keeps trying.
        case unreachable
    }

    public var account: Account = .signedOut
    /// Plays waiting to be sent.
    public var queued = 0
    /// Plays Last.fm took since Vespertine started.
    public var sent = 0
    /// Plays Last.fm ignored since Vespertine started.
    public var ignored = 0
    public var problem: Problem?
    /// When the queue next tries, while it is waiting out a failure.
    public var retryAt: Date?

    public init(account: Account = .signedOut, queued: Int = 0, sent: Int = 0, ignored: Int = 0, problem: Problem? = nil, retryAt: Date? = nil) {
        self.account = account
        self.queued = queued
        self.sent = sent
        self.ignored = ignored
        self.problem = problem
        self.retryAt = retryAt
    }

    public var user: String? {
        if case .connected(let user) = account { return user }
        return nil
    }
}

public enum LastFMSignInResult: Equatable, Sendable {
    case connected(user: String)
    case notApprovedYet
    /// The token is gone (expired, or the page was not approved): start over.
    case failed
}

public actor LastFMService {
    /// Last.fm ignores a scrobble older than this (14 days), so the queue lets go of one that old.
    public static let oldestPlay: TimeInterval = 14 * 24 * 3600
    /// The most plays kept for a long stretch without a connection: past this the oldest go.
    public static let queueLimit = 20_000

    private let api: LastFMAPI
    private let credentials: any LastFMCredentialStore
    private let store: LastFMQueueStore
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async -> Void
    private let log: @Sendable (String) -> Void
    private let autoRetry: Bool
    private var onChange: (@Sendable (LastFMStatus) -> Void)?

    private var session: LastFMSession?
    private var queue: LastFMQueueStore.Contents
    private var token: String?
    private var failures = 0
    private var flushing = false
    private var stopped = false
    private var retryTask: Task<Void, Never>?
    private(set) public var status = LastFMStatus()

    /// - Parameters:
    ///   - autoRetry: schedules the next try itself after a failure. The tests turn it off and call `flush()`.
    public init(config: LastFMConfig, transport: any LastFMTransport = LastFMURLSessionTransport(),
                credentials: any LastFMCredentialStore, queueURL: URL,
                now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
                autoRetry: Bool = true, log: @escaping @Sendable (String) -> Void = { _ in }) {
        api = LastFMAPI(config: config, transport: transport)
        self.credentials = credentials
        store = LastFMQueueStore(url: queueURL)
        self.now = now
        self.sleep = sleep
        self.autoRetry = autoRetry
        self.log = log
        queue = store.load(log: log)
        session = credentials.load()
        if let session { status.account = .connected(user: session.user) }
        status.queued = queue.plays.count
    }

    /// Told every time the status changes (on this actor: hop to the main actor to show it).
    public func observe(_ onChange: @escaping @Sendable (LastFMStatus) -> Void) {
        self.onChange = onChange
        onChange(status)
    }

    /// Starts the queue after a launch: plays left from last time are sent now.
    public func resume() async {
        if let session, queue.user != nil, queue.user != session.user {
            log("Dropped \(queue.plays.count) queued plays that belong to \(queue.user ?? "another account")")
            queue = .init(user: session.user)
            persist()
        }
        publish()
        await flush()
    }

    /// Retires this service, as when the listener changes the API key: nothing more is sent or retried, and the queue stays
    /// on disk for the service that replaces it.
    public func stop() {
        stopped = true
        retryTask?.cancel()
        token = nil
        onChange = nil
    }

    // MARK: Account

    /// Asks Last.fm for a token and returns the page where the listener approves it.
    public func beginSignIn() async throws -> URL {
        let token = try await api.requestToken()
        self.token = token
        status.account = .awaitingApproval
        status.problem = nil
        publish()
        return api.authorizationURL(token: token)
    }

    /// Asks once whether the listener has approved the token.
    public func completeSignIn() async -> LastFMSignInResult {
        guard let token else { return .failed }
        do {
            let session = try await api.session(token: token)
            self.token = nil
            guard credentials.save(session) else {
                log("The Last.fm session couldn't be saved to the keychain")
                status.account = .signedOut
                publish()
                return .failed
            }
            self.session = session
            // Plays queued for another account are not sent to this one.
            if let owner = queue.user, owner != session.user {
                log("Dropped \(queue.plays.count) queued plays that belong to \(owner)")
                queue.plays = []
            }
            queue.user = session.user
            persist()
            failures = 0
            status.account = .connected(user: session.user)
            status.problem = nil
            publish()
            Task { await self.flush() }
            return .connected(user: session.user)
        } catch let error as LastFMError {
            if error.action == .notApprovedYet { return .notApprovedYet }
            if error.action == .retry || error.action == .backOff { return .notApprovedYet }
            log("Last.fm sign-in failed: \(error.message)")
            self.token = nil
            status.account = .signedOut
            publish()
            return .failed
        } catch {
            return .failed
        }
    }

    /// Checks every `interval` seconds until the listener has approved the token, it expires, or `timeout` passes.
    public func awaitApproval(interval: TimeInterval = 2, timeout: TimeInterval = 600) async -> LastFMSignInResult {
        let deadline = now().addingTimeInterval(timeout)
        while now() < deadline, token != nil {
            if Task.isCancelled { return .failed }
            switch await completeSignIn() {
            case .connected(let user): return .connected(user: user)
            case .failed: return .failed
            case .notApprovedYet: await sleep(interval)
            }
        }
        cancelSignIn()
        return .failed
    }

    public func cancelSignIn() {
        token = nil
        if status.account == .awaitingApproval { status.account = .signedOut }
        publish()
    }

    /// The listener's own disconnect: the session and the plays still waiting go.
    public func signOut() {
        credentials.save(nil)
        session = nil
        token = nil
        queue = .init()
        persist()
        retryTask?.cancel()
        failures = 0
        status = LastFMStatus(sent: status.sent, ignored: status.ignored)
        publish()
    }

    /// Last.fm refused the session. The plays stay, for the same account to send once connected again.
    private func sessionExpired() {
        log("Last.fm refused the session key (error 9): signed out")
        credentials.save(nil)
        session = nil
        retryTask?.cancel()
        status.account = .signedOut
        status.problem = .sessionExpired
        status.retryAt = nil
        publish()
    }

    // MARK: Sending

    /// Tells Last.fm what is playing now. Nothing is kept if it fails: a late "now playing" is wrong.
    public func nowPlaying(_ track: LastFMTrack) async {
        guard !stopped, let key = session?.key else { return }
        do {
            try await api.updateNowPlaying(track, sessionKey: key)
        } catch let error as LastFMError {
            if error.action == .signOut { sessionExpired() } else { log("Now playing not sent: \(error.message)") }
        } catch {}
    }

    /// A play that counted: kept first, then sent.
    public func add(_ play: LastFMPlay) async {
        guard let session else { return }
        if queue.user == nil { queue.user = session.user }
        queue.plays.append(play)
        if queue.plays.count > Self.queueLimit {
            let extra = queue.plays.count - Self.queueLimit
            queue.plays.removeFirst(extra)
            log("The Last.fm queue is full: dropped the \(extra) oldest plays")
        }
        persist()
        publish()
        await flush()
    }

    /// Love or unlove. Returns whether Last.fm took it.
    public func love(_ track: LastFMTrack, loved: Bool) async -> Bool {
        guard !stopped, let key = session?.key else { return false }
        do {
            try await api.love(track, loved: loved, sessionKey: key)
            return true
        } catch let error as LastFMError {
            if error.action == .signOut { sessionExpired() } else { log("Love not sent: \(error.message)") }
            return false
        } catch { return false }
    }

    /// Sends what is queued, 50 plays a call, oldest first. Stops at the first failure and waits it out. Does nothing
    /// while a flush is under way or a failure's wait hasn't passed.
    public func flush() async {
        guard !stopped, !flushing, let session, !queue.plays.isEmpty else { publish(); return }
        if let retryAt = status.retryAt, now() < retryAt { return }
        flushing = true
        defer { flushing = false }
        dropOldPlays()
        while !queue.plays.isEmpty {
            guard !stopped, self.session?.key == session.key else { return }
            let batch = Array(queue.plays.sorted { $0.timestamp < $1.timestamp }.prefix(LastFMAPI.batchLimit))
            do {
                try await send(batch, sessionKey: session.key)
                failures = 0
                status.retryAt = nil
                status.problem = nil
            } catch let error as LastFMError {
                handleFailure(error)
                return
            } catch { return }
        }
        publish()
    }

    /// One batch. A batch Last.fm rejects as a whole is tried play by play, so one bad play can't hold the rest back; a
    /// single play that is rejected is dropped, and logged.
    private func send(_ batch: [LastFMPlay], sessionKey: String) async throws {
        do {
            let result = try await api.scrobble(batch, sessionKey: sessionKey)
            for ignored in result.ignored {
                log("Last.fm ignored “\(ignored.play.track.artist) – \(ignored.play.track.title)” (code \(ignored.code)\(ignored.message.isEmpty ? "" : ": \(ignored.message)"))")
            }
            status.sent += result.accepted
            status.ignored += result.ignored.count
            remove(batch)
        } catch let error as LastFMError where error.action == .rejected {
            if batch.count > 1 {
                for play in batch { try await send([play], sessionKey: sessionKey) }
            } else if let play = batch.first {
                log("Dropped “\(play.track.artist) – \(play.track.title)”, which Last.fm refuses: \(error.message)")
                status.ignored += 1
                remove(batch)
            }
        }
    }

    private func handleFailure(_ error: LastFMError) {
        let action = error.action
        if action == .signOut { sessionExpired(); return }
        failures += 1
        let delay = LastFMBackoff.delay(failures: failures, action: action)
        log("Last.fm \(action == .backOff ? "asked to slow down" : "didn't take the queue"): \(error.message). Trying again in \(Int(delay)) s")
        status.problem = switch action {
        case .backOff: .rateLimited
        case .applicationRejected: .applicationRejected
        default: .unreachable
        }
        status.retryAt = now().addingTimeInterval(delay)
        publish()
        scheduleRetry(after: delay)
    }

    private func scheduleRetry(after delay: TimeInterval) {
        guard autoRetry else { return }
        retryTask?.cancel()
        retryTask = Task { [weak self, sleep] in
            await sleep(delay)
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    private func dropOldPlays() {
        let cutoff = Int(now().addingTimeInterval(-Self.oldestPlay).timeIntervalSince1970)
        let old = queue.plays.filter { $0.timestamp < cutoff }
        guard !old.isEmpty else { return }
        for play in old { log("Dropped “\(play.track.artist) – \(play.track.title)”: older than 14 days, which Last.fm ignores") }
        status.ignored += old.count
        remove(old)
    }

    private func remove(_ plays: [LastFMPlay]) {
        let ids = Set(plays.map(\.id))
        queue.plays.removeAll { ids.contains($0.id) }
        persist()
        publish()
    }

    private func persist() {
        do { try store.save(queue) } catch { log("The Last.fm queue couldn't be saved: \(error.localizedDescription)") }
    }

    private func publish() {
        status.queued = queue.plays.count
        onChange?(status)
    }
}
