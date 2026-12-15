//
// Vespertine: the Last.fm calls Vespertine makes, over a transport the tests replace: the sign-in (token, session), now
// playing, scrobbling in batches, and love.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends a request and returns the body and the HTTP status. Throws only when there was no answer at all.
public protocol LastFMTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

/// The real thing: an ephemeral URLSession with timeouts that suit a call made in the background.
public struct LastFMURLSessionTransport: LastFMTransport {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

public struct LastFMAPI: Sendable {
    public static let endpoint = URL(string: "https://ws.audioscrobbler.com/2.0/")!
    /// Last.fm takes at most this many scrobbles in one track.scrobble call.
    public static let batchLimit = 50

    public let config: LastFMConfig
    private let transport: any LastFMTransport

    public init(config: LastFMConfig, transport: any LastFMTransport = LastFMURLSessionTransport()) {
        self.config = config
        self.transport = transport
    }

    // MARK: Sign-in

    /// auth.getToken: a token to have approved in the browser.
    public func requestToken() async throws -> String {
        let json = try await call("auth.getToken", [:], session: nil)
        guard let token = json["token"] as? String, !token.isEmpty else { throw LastFMError.network("No token in Last.fm's answer") }
        return token
    }

    /// Whether Last.fm accepts this key and secret: asks for a token, which needs both (the call is signed). Nothing is
    /// kept and nothing is changed on the account.
    public func checkKey() async -> LastFMKeyCheck {
        do {
            _ = try await requestToken()
            return .valid
        } catch let error as LastFMError {
            switch error {
            case .network: return .unreachable
            case .api(let code, _):
                switch code {
                case 10: return .invalidKey
                case 13: return .invalidSecret
                case 26: return .suspended
                case 29: return .busy
                case 8, 11, 16: return .unreachable
                default: return .refused(error.message)
                }
            }
        } catch { return .unreachable }
    }

    /// The page where the listener approves the token.
    public func authorizationURL(token: String) -> URL {
        var components = URLComponents(string: "https://www.last.fm/api/auth/")!
        components.queryItems = [URLQueryItem(name: "api_key", value: config.apiKey), URLQueryItem(name: "token", value: token)]
        return components.url!
    }

    /// auth.getSession: the session key for an approved token. Error 14 means it is not approved yet.
    public func session(token: String) async throws -> LastFMSession {
        let json = try await call("auth.getSession", ["token": token], session: nil)
        guard let session = json["session"] as? [String: Any], let key = session["key"] as? String, !key.isEmpty,
              let name = session["name"] as? String else { throw LastFMError.network("No session in Last.fm's answer") }
        return LastFMSession(key: key, user: name)
    }

    // MARK: Scrobbling

    public func updateNowPlaying(_ track: LastFMTrack, sessionKey: String) async throws {
        _ = try await call("track.updateNowPlaying", track.parameters(), session: sessionKey)
    }

    /// track.scrobble for up to 50 plays. Plays Last.fm ignores come back with its reason; the others were taken.
    public func scrobble(_ plays: [LastFMPlay], sessionKey: String) async throws -> LastFMScrobbleResult {
        precondition(plays.count <= Self.batchLimit, "Last.fm takes at most \(Self.batchLimit) scrobbles in one call")
        guard !plays.isEmpty else { return LastFMScrobbleResult(accepted: 0, ignored: []) }
        var parameters: [String: String] = [:]
        for (index, play) in plays.enumerated() {
            parameters.merge(play.track.parameters(suffix: "[\(index)]")) { $1 }
            parameters["timestamp[\(index)]"] = String(play.timestamp)
            // Played from the listener's own music, not a radio: Last.fm's "chosenByUser".
            parameters["chosenByUser[\(index)]"] = "1"
        }
        let json = try await call("track.scrobble", parameters, session: sessionKey)
        return Self.scrobbleResult(json, for: plays)
    }

    public func love(_ track: LastFMTrack, loved: Bool, sessionKey: String) async throws {
        _ = try await call(loved ? "track.love" : "track.unlove", ["artist": track.artist, "track": track.title], session: sessionKey)
    }

    /// Reads track.scrobble's answer. Its entries come in the order the plays were sent; one scrobble is an object where
    /// several are an array.
    static func scrobbleResult(_ json: [String: Any], for plays: [LastFMPlay]) -> LastFMScrobbleResult {
        guard let scrobbles = json["scrobbles"] as? [String: Any] else { return LastFMScrobbleResult(accepted: plays.count, ignored: []) }
        let entries: [[String: Any]]
        if let list = scrobbles["scrobble"] as? [[String: Any]] { entries = list }
        else if let one = scrobbles["scrobble"] as? [String: Any] { entries = [one] }
        else { entries = [] }
        var ignored: [LastFMIgnored] = []
        if entries.count == plays.count {
            for (play, entry) in zip(plays, entries) {
                guard let note = entry["ignoredMessage"] as? [String: Any], let code = Self.int(note["code"]), code != 0 else { continue }
                ignored.append(LastFMIgnored(play: play, code: code, message: note["#text"] as? String ?? ""))
            }
        }
        let attributes = scrobbles["@attr"] as? [String: Any]
        let accepted = Self.int(attributes?["accepted"]) ?? (plays.count - ignored.count)
        return LastFMScrobbleResult(accepted: accepted, ignored: ignored)
    }

    private static func int(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let text = value as? String { return Int(text) }
        return nil
    }

    // MARK: The call

    /// The signed POST for a method. `format=json` is added after signing, as the signature leaves it out.
    func request(method: String, _ parameters: [String: String], session: String?) -> URLRequest {
        var all = parameters
        all["method"] = method
        all["api_key"] = config.apiKey
        if let session { all["sk"] = session }
        all["api_sig"] = LastFMSignature.signature(for: all, secret: config.secret)
        all["format"] = "json"
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("Vespertine", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(Self.formEncoded(all).utf8)
        return request
    }

    static func formEncoded(_ parameters: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func escape(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text }
        return parameters.keys.sorted().map { escape($0) + "=" + escape(parameters[$0]!) }.joined(separator: "&")
    }

    private func call(_ method: String, _ parameters: [String: String], session: String?) async throws -> [String: Any] {
        let data: Data, status: Int
        do {
            (data, status) = try await transport.send(request(method: method, parameters, session: session))
        } catch {
            throw LastFMError.network(error.localizedDescription)
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        // Last.fm reports its errors in the body, with an HTTP status that varies (400, 403, 500…).
        if let code = json?["error"] as? Int ?? (json?["error"] as? String).flatMap(Int.init) {
            throw LastFMError.api(code: code, message: json?["message"] as? String ?? "")
        }
        guard (200..<300).contains(status), let json else { throw LastFMError.network("Last.fm answered HTTP \(status)") }
        return json
    }
}
