// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Network

public enum ReceiverState: Sendable, Equatable {
    case off, connecting, linked(ReceiverStatus, ReceiverVerdict), failed(ReceiverFailure)
}

@MainActor
protocol ReceiverSocket: AnyObject {
    func start(_ event: @escaping @MainActor @Sendable (SocketEvent) -> Void)
    func write(_ bytes: Data)
    func close()
}

enum SocketEvent: Sendable {
    case ready, bytes(Data), closed
}

@MainActor
final class ControlSocket: ReceiverSocket {
    private let connection: NWConnection

    init(host: String, port: UInt16) {
        let options = NWProtocolTCP.Options()
        options.enableKeepalive = true
        options.keepaliveIdle = 30
        options.keepaliveInterval = 5
        options.keepaliveCount = 3
        connection = NWConnection(host: .init(host), port: .init(rawValue: port)!,
                                  using: NWParameters(tls: nil, tcp: options))
    }

    func start(_ event: @escaping @MainActor @Sendable (SocketEvent) -> Void) {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .ready:
                    event(.ready)
                    self?.receive(event)
                case .failed, .waiting, .cancelled: event(.closed)
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    private func receive(_ event: @escaping @MainActor @Sendable (SocketEvent) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            MainActor.assumeIsolated {
                if let data { event(.bytes(data)) }
                if done || error != nil { event(.closed) } else { self?.receive(event) }
            }
        }
    }

    func write(_ bytes: Data) {
        connection.send(content: bytes, completion: .contentProcessed { [weak connection] error in
            if error != nil { connection?.cancel() }
        })
    }
    func close() { connection.cancel() }
    deinit { connection.cancel() }
}

/// One main-zone connection per active HDMI output. There is no background retry loop.
/// A route change or opt-out invalidates callbacks, pending gestures and partial frames.
@MainActor
public final class ReceiverLink {
    typealias Find = @MainActor (ReceiverFamily, String, String?) async throws -> ReceiverEndpoint
    typealias Connect = @MainActor (String, UInt16) -> any ReceiverSocket
    private let find: Find
    private let connect: Connect
    private let delay: Duration
    private let changed: @MainActor (ReceiverState) -> Void
    public private(set) var state: ReceiverState = .off
    private var socket: (any ReceiverSocket)?
    private var generation = UUID()
    private var discovery, timeout, snapshot, lock, volumeTimeout: Task<Void, Never>?
    private var replies = ReceiverReplies(.pioneer)
    private var stream = ReplyStream(.pioneer)
    private var expected = ""
    private var verified = false
    private var plan: ReceiverPlan?
    private var changedAt = ContinuousClock.now
    private var lastGesture: ContinuousClock.Instant?
    /// A drag belongs to a particular input, power and mute state, even before release.
    public private(set) var volumeSession = UUID()
    private var address: String?
    private var manualAddress: String?
    private var volumeTrusted = false
    private var pending: (session: UUID, input: String, start: Double, movement: Double, awaiting: ReceiverQuery)?
    private var waitingForVolume = false
    private var audioReady = false

    public convenience init(changed: @escaping @MainActor (ReceiverState) -> Void) {
        self.init(find: { try await ReceiverDiscovery.find($0, model: $1, address: $2) },
                  connect: { ControlSocket(host: $0, port: $1) }, changed: changed)
    }

    init(find: @escaping Find, connect: @escaping Connect, queryDelay: Duration = .milliseconds(150),
         changed: @escaping @MainActor (ReceiverState) -> Void) {
        self.find = find
        self.connect = connect
        self.delay = queryDelay
        self.changed = changed
    }

    public func configure(enabled: Bool, hdmiName: String, address: String? = nil, plan: ReceiverPlan? = nil) {
        stop()
        guard enabled else { return }
        guard let (family, model) = ReceiverFamily.identify(hdmiName) else { return fail(.unsupported) }
        self.plan = plan
        manualAddress = address
        expected = model
        changedAt = .now
        publish(.connecting)
        let token = generation
        discovery = Task { [weak self, find] in
            guard !Task.isCancelled else { return }
            do {
                let endpoint = try await find(family, model, address)
                guard let self, self.generation == token, !Task.isCancelled else { return }
                guard endpoint.advertisedModel == nil || endpoint.advertisedModel == model else { return self.fail(.wrongDevice) }
                self.open(family, endpoint, index: 0)
            } catch {
                if self?.generation == token { self?.fail(error as? ReceiverFailure ?? .unavailable) }
            }
        }
    }

    public func stop() {
        discovery?.cancel()
        discovery = nil
        disconnect()
        plan = nil
        manualAddress = nil
        expected = ""
        publish(.off)
    }

    private func disconnect() {
        generation = UUID()
        volumeSession = UUID()
        volumeTrusted = false
        address = nil
        lastGesture = nil
        timeout?.cancel()
        snapshot?.cancel()
        lock?.cancel()
        clearGesture()
        socket?.close()
        socket = nil
        verified = false
        audioReady = false
    }

    private func fail(_ reason: ReceiverFailure) {
        disconnect()
        publish(.failed(reason))
    }

    private func publish(_ value: ReceiverState) {
        guard state != value else { return }
        state = value
        changed(value)
    }

    private func open(_ family: ReceiverFamily, _ endpoint: ReceiverEndpoint, index: Int) {
        disconnect()
        let token = generation
        address = endpoint.host
        volumeTrusted = manualAddress == endpoint.host
        replies = ReceiverReplies(family)
        stream = ReplyStream(family)
        let client = connect(endpoint.host, family.ports[index])
        socket = client
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.unavailable(family, endpoint, index: index)
        }
        client.start { [weak self] event in
            guard let self, self.generation == token else { return }
            switch event {
            case .ready:
                self.query(.identity)
                // ECN already identified the replying host. Older models may omit NRI.
                if family == .onkyo, endpoint.advertisedModel == self.expected { self.beginSnapshot() }
            case .bytes(let bytes):
                do {
                    for line in try self.stream.feed(bytes) {
                        guard self.generation == token else { return }
                        try self.read(line)
                    }
                } catch { self.fail(error as? ReceiverFailure ?? .invalidReply) }
            case .closed:
                self.unavailable(family, endpoint, index: index)
            }
        }
    }

    private func unavailable(_ family: ReceiverFamily, _ endpoint: ReceiverEndpoint, index: Int) {
        if verified { fail(.disconnected) }
        else if family.ports.indices.contains(index + 1) { open(family, endpoint, index: index + 1) }
        else { fail(.unavailable) }
    }

    private func query(_ command: ReceiverQuery) {
        if let bytes = command.bytes(replies.family) { socket?.write(bytes) }
    }

    private func beginSnapshot() {
        verified = true
        snapshot?.cancel()
        snapshot = Task { [weak self, delay] in
            for command in [ReceiverQuery.power, .input, .mute, .volume, .video, .listeningMode] {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, self.replies.status.poweredOn != false else { return }
                self.query(command)
            }
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.audioReady = true
            self.scheduleAudio()
        }
    }

    private func read(_ line: String) throws {
        let old = replies.status
        guard let field = try replies.accept(line) else { return }
        if field == .identity {
            guard replies.status.model == expected else { throw ReceiverFailure.wrongDevice }
            if !verified { beginSnapshot() }
        }
        guard verified else { return }
        let status = replies.status
        if old.input != status.input || old.poweredOn != status.poweredOn || old.muted != status.muted {
            volumeSession = UUID()
            if pending != nil { clearGesture() }
        }
        if field == .power, let on = status.poweredOn {
            timeout?.cancel()
            if !on {
                clearGesture()
                snapshot?.cancel()
                lock?.cancel()
                audioReady = false
            } else if old.poweredOn == false {
                changedAt = .now
                beginSnapshot()
            }
        }
        if pending?.awaiting == field {
            switch field {
            case .input:
                pending?.awaiting = .mute
                query(.mute)
            case .mute:
                pending?.awaiting = .volume
                query(.volume)
            case .volume: volumeReadback()
            default: break
            }
        } else if field == .volume, waitingForVolume { clearGesture() }
        refresh()
    }

    private func refresh() {
        guard verified, replies.status.poweredOn != nil else { return }
        var report = replies.status
        if report.model == nil { report.model = expected }
        let elapsed = changedAt.duration(to: .now)
        let verdict = plan.map { ReceiverVerdict.compare($0, with: report, elapsed: elapsed) } ?? .unknown
        if verdict == .confirmed { volumeTrusted = true }
        report.volumeTrusted = volumeTrusted
        report.address = address
        publish(.linked(report, verdict))
    }

    public func formatChanged(_ next: ReceiverPlan?) {
        guard next != plan, state != .off else { return }
        plan = next
        changedAt = .now
        replies.invalidateAudio()
        lock?.cancel()
        refresh()
        if audioReady, next != nil { scheduleAudio() }
    }

    private func scheduleAudio() {
        lock?.cancel()
        guard plan != nil else { query(.audio); return }
        lock = Task { [weak self, changedAt] in
            try? await Task.sleep(until: changedAt + .seconds(1), clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.refresh()
            try? await Task.sleep(until: changedAt + .seconds(4), clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            // Discard transitional pushes. Only a post-lock report can establish a difference.
            self.replies.invalidateAudio()
            self.refresh()
            self.query(.audio)
        }
    }

    /// Re-read input, mute and level before a single write. Never queue repeats, replay a gesture
    /// after reconnecting, or send another adjustment without receiver feedback.
    public func adjustVolume(session: UUID, from start: Double, by movement: Double) {
        let now = ContinuousClock.now
        guard session == volumeSession, verified, audioReady, volumeTrusted, pending == nil, !waitingForVolume,
              let input = replies.status.input, replies.status.muted != nil, replies.status.poweredOn == true,
              lastGesture.map({ $0.duration(to: now) >= .milliseconds(250) }) ?? true,
              replies.scale?.adjustment(start: start, current: replies.status.volumeDB, movement: movement) != nil else { return }
        lastGesture = now
        pending = (session, input, start, movement, .input)
        volumeTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            // A missing acknowledgment leaves the actual level uncertain. Reconnect
            // explicitly for a fresh snapshot, without repeating the write.
            if self.waitingForVolume { self.fail(.disconnected) }
            else { self.clearGesture() }
        }
        query(.input)
    }

    private func volumeReadback() {
        guard let gesture = pending else { clearGesture(); return }
        pending = nil
        guard volumeTrusted, gesture.session == volumeSession, replies.status.poweredOn == true,
              gesture.input == replies.status.input, replies.status.muted != nil,
              let bytes = replies.scale?.adjustment(start: gesture.start, current: replies.status.volumeDB,
                                                    movement: gesture.movement) else { clearGesture(); return }
        waitingForVolume = true
        socket?.write(bytes)
    }

    private func clearGesture() {
        pending = nil
        waitingForVolume = false
        volumeTimeout?.cancel()
    }
}
