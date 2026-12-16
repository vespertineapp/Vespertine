//
// Vespertine: a pretend Last.fm for the tests: scripted answers, every request kept, a clock that only moves when told.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import VespertineLastFM

/// One request as Last.fm would see it, form decoded.
struct SentCall {
    var method: String
    var fields: [String: String]
    var body: String
}

final class MockLastFM: LastFMTransport, @unchecked Sendable {
    enum Answer {
        case json(String, status: Int = 200)
        case failure
    }

    private let lock = NSLock()
    private var script: [Answer] = []
    private var fallback: Answer = .json(#"{}"#)
    private var sent: [SentCall] = []

    func enqueue(_ answers: Answer...) { lock.withLock { script.append(contentsOf: answers) } }
    func alwaysAnswer(_ answer: Answer) { lock.withLock { fallback = answer } }
    var calls: [SentCall] { lock.withLock { sent } }
    func calls(_ method: String) -> [SentCall] { calls.filter { $0.method == method } }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        var fields: [String: String] = [:]
        for pair in body.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            fields[String(parts[0]).removingPercentEncoding ?? ""] = String(parts[1]).removingPercentEncoding ?? ""
        }
        let answer: Answer = lock.withLock {
            sent.append(SentCall(method: fields["method"] ?? "", fields: fields, body: body))
            return script.isEmpty ? fallback : script.removeFirst()
        }
        switch answer {
        case .failure: throw URLError(.notConnectedToInternet)
        case .json(let text, let status): return (Data(text.utf8), status)
        }
    }

    static func error(_ code: Int, _ message: String = "x") -> Answer { .json(#"{"error":\#(code),"message":"\#(message)"}"#, status: 403) }

    /// What track.scrobble answers: one entry per play, the ignored ones with their code.
    static func scrobbled(_ count: Int, ignored: [Int: Int] = [:]) -> Answer {
        let entries = (0..<count).map { index in
            let code = ignored[index] ?? 0
            return ##"{"artist":{"corrected":"0","#text":"A"},"track":{"corrected":"0","#text":"T"},"ignoredMessage":{"code":"\##(code)","#text":"\##(code == 0 ? "" : "refused")"},"timestamp":"1"}"##
        }
        let body = count == 1 ? entries[0] : "[" + entries.joined(separator: ",") + "]"
        return .json(#"{"scrobbles":{"scrobble":\#(body),"@attr":{"accepted":\#(count - ignored.count),"ignored":\#(ignored.count)}}}"#)
    }
}

final class MemoryCredentials: LastFMCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var session: LastFMSession?
    var refuses = false
    init(_ session: LastFMSession? = nil) { self.session = session }
    var current: LastFMSession? { lock.withLock { session } }
    func load() -> LastFMSession? { current }
    func save(_ session: LastFMSession?) -> Bool {
        lock.withLock { if !refuses { self.session = session }; return !refuses }
    }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date = Date(timeIntervalSince1970: 1_800_000_000)) { self.date = date }
    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date = date.addingTimeInterval(seconds) } }
}

final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

let testConfig = LastFMConfig(apiKey: "key123", secret: "secret456")
let signedIn = LastFMSession(key: "sk-abc", user: "alex")

func uniqueQueueURL() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("vt-lastfm-\(UUID().uuidString)/queue.json")
}

func song(_ title: String = "Song", artist: String = "Artist", duration: Int? = 200) -> LastFMTrack {
    LastFMTrack(artist: artist, title: title, album: "Album", albumArtist: "Album Artist", trackNumber: 3, duration: duration,
                mbid: "b1a9c0e9-d987-4042-ae91-78d6a3267d69")
}

struct Rig {
    let service: LastFMService
    let mock: MockLastFM
    let credentials: MemoryCredentials
    let clock: Clock
    let log: Log
    let queueURL: URL
}

func makeRig(session: LastFMSession? = signedIn, queueURL: URL = uniqueQueueURL(), mock: MockLastFM = MockLastFM(), clock: Clock = Clock()) -> Rig {
    let credentials = MemoryCredentials(session)
    let log = Log()
    let service = LastFMService(config: testConfig, transport: mock, credentials: credentials, queueURL: queueURL,
                                now: { clock.now }, sleep: { _ in }, autoRetry: false, log: { log.add($0) })
    return Rig(service: service, mock: mock, credentials: credentials, clock: clock, log: log, queueURL: queueURL)
}
