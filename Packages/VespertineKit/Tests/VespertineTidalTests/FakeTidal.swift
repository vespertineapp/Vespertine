//
// Vespertine: a fake TIDAL on 127.0.0.1 for the TIDAL tests. It answers the OAuth endpoints (device authorization, the token
// endpoint for codes, device codes and refreshes), the sign-in page's redirect, and the private API's endpoints the provider
// uses, the way open-source TIDAL clients describe them, with a fictional account and catalogue. It notes everything it was
// asked. Nothing in it is TIDAL's: the client ids are made up.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CryptoKit
import Foundation
@testable import VespertineTidal
@testable import VespertineUPnP

final class FakeTidal: @unchecked Sendable {
    static let deviceClient = TidalClientCredentials.Client(id: "fixture-device", secret: "fixture-device-secret")
    static let pkceClient = TidalClientCredentials.Client(id: "fixture-pkce", secret: "fixture-pkce-secret")
    static let credentials = TidalClientCredentials(deviceCode: deviceClient, pkce: pkceClient)

    struct Request: Equatable {
        var method: String
        var path: String
        var query: [String: String]
        var form: [String: String]
        var authorization: String?
    }

    enum Mood: Equatable { case fine, tooMany(retryAfter: Int?), broken }

    /// How a device code answers when it is polled: in order, then the last one forever.
    enum Poll: Equatable { case pending, slowDown, approved, expired, denied }

    struct Device {
        var userCode: String
        var polls: [Poll]
        var asked = 0
    }

    struct State {
        var mood = Mood.fine
        var tokenMood = Mood.fine
        var devices: [String: Device] = [:]
        var nextPolls: [Poll] = [.pending, .approved]
        /// Codes the sign-in page handed out: code → (challenge, unique key).
        var codes: [String: (challenge: String, uniqueKey: String)] = [:]
        /// Access tokens TIDAL takes.
        var accessTokens: Set<String> = []
        /// Refresh tokens TIDAL takes.
        var refreshTokens: Set<String> = []
        /// A refresh is held until this is false (tests of two refreshes meeting).
        var holdRefresh = false
        /// The answer to a refresh when it isn't a new token: a status and an OAuth error.
        var refreshRefusal: (status: Int, error: String)?
        var issued = 0
        /// The token answer names the user and their country (as the device flow's does); off, the sessions endpoint is asked.
        var tokenNamesUser = true
        var requests: [Request] = []
        var released = false
    }

    private let lock = NSLock()
    private var state = State()
    private var server: HTTPServer!
    private(set) var port: UInt16 = 0

    init() async throws {
        server = HTTPServer(maximumConnections: 64, admits: { $0 == "127.0.0.1" || $0 == "::1" }) { [weak self] request in
            await self?.handle(request) ?? .status(503)
        }
        port = try await server.start()
    }

    func stop() {
        lock.withLock { state.released = true }
        server.stop()
    }

    var base: URL { URL(string: "http://127.0.0.1:\(port)")! }
    var endpoints: TidalEndpoints { .local(base) }

    func change(_ body: (inout State) -> Void) { lock.withLock { body(&state) } }
    func read<T>(_ body: (State) -> T) -> T { lock.withLock { body(state) } }
    var requests: [Request] { read(\.requests) }
    func requests(_ path: String) -> [Request] { requests.filter { $0.path == path } }

    /// Makes a token pair TIDAL takes, as a sign-in would have.
    func issue() -> (access: String, refresh: String) {
        lock.withLock {
            state.issued += 1
            let pair = ("access-\(state.issued)", "refresh-\(state.issued)")
            state.accessTokens.insert(pair.0)
            state.refreshTokens.insert(pair.1)
            return pair
        }
    }

    /// What TIDAL's page does once the listener has signed in: sends the browser to the redirect with a code for this
    /// challenge. `echoState`: whether the redirect carries the sign-in's state back.
    func approve(_ page: URL, echoState: Bool = true, state stateOverride: String? = nil) -> URL {
        var items: [String: String] = [:]
        for item in URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems ?? [] { items[item.name] = item.value ?? "" }
        let code = "code-\(UUID().uuidString.prefix(8))"
        lock.withLock { state.codes[code] = (items["code_challenge"] ?? "", items["client_unique_key"] ?? "") }
        var answer = URLComponents(string: items["redirect_uri"] ?? "")!
        answer.queryItems = [URLQueryItem(name: "code", value: code), URLQueryItem(name: "client_unique_key", value: items["client_unique_key"])]
        if echoState { answer.queryItems?.append(URLQueryItem(name: "state", value: stateOverride ?? items["state"])) }
        return answer.url!
    }

    // MARK: Answers

    static func json(_ object: Any, status: Int = 200, headers: [(String, String)] = []) -> HTTPResponse {
        let data = try! JSONSerialization.data(withJSONObject: object)
        return HTTPResponse(status: status, headers: [("Content-Type", "application/json"), ("Content-Length", "\(data.count)")] + headers, body: .data(data))
    }

    static func oauthError(_ error: String, status: Int = 400) -> HTTPResponse {
        json(["status": status, "error": error, "sub_status": 1002, "error_description": "Fake TIDAL says \(error)"], status: status)
    }

    static func form(_ body: Data) -> [String: String] {
        var fields: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            fields[parts[0]] = parts.count > 1 ? parts[1] : ""
        }
        return fields
    }

    private func tokens(access: String, refresh: String?, user: Bool) -> HTTPResponse {
        var answer: [String: Any] = ["access_token": access, "token_type": "Bearer", "expires_in": 604_800, "scope": "r_usr w_usr w_sub"]
        if let refresh { answer["refresh_token"] = refresh }
        if user {
            answer["user_id"] = 31_415_926
            answer["user"] = ["userId": 31_415_926, "countryCode": "NL", "username": "vesper.listener", "email": "listener@example.invalid"]
        }
        return Self.json(answer)
    }

    private func handle(_ request: HTTPRequest) async -> HTTPResponse {
        let form = request.method == "POST" ? Self.form(request.body) : [:]
        let noted = Request(method: request.method, path: request.path, query: request.query, form: form, authorization: request.headers["authorization"])
        let state = lock.withLock { () -> State in
            self.state.requests.append(noted)
            return self.state
        }
        let isToken = request.path.hasPrefix("/v1/oauth2/")
        switch isToken ? state.tokenMood : state.mood {
        case .fine: break
        case .tooMany(let retry): return HTTPResponse(status: 429, headers: [("Content-Length", "0")] + (retry.map { [("Retry-After", "\($0)")] } ?? []))
        case .broken: return .status(500)
        }
        switch request.path {
        case "/v1/oauth2/device_authorization":
            guard form["client_id"] == Self.deviceClient.id else { return Self.oauthError("invalid_client", status: 401) }
            let code = "device-\(UUID().uuidString.prefix(8))"
            lock.withLock { self.state.devices[code] = Device(userCode: "VSPR-QRTT", polls: self.state.nextPolls) }
            return Self.json(["deviceCode": code, "userCode": "VSPR-QRTT", "verificationUri": "link.tidal.com",
                              "verificationUriComplete": "link.tidal.com/VSPR-QRTT", "expiresIn": 300, "interval": 2])
        case "/v1/oauth2/token":
            return await token(form, state)
        case "/v1/sessions":
            guard let token = bearer(request), state.accessTokens.contains(token) else { return Self.json(["status": 401, "subStatus": 11002, "userMessage": "Token expired"], status: 401) }
            return Self.json(["sessionId": "session-1", "userId": 31_415_926, "countryCode": "NL", "channelId": 1, "partnerId": 1])
        default:
            return Self.json(["status": 404, "subStatus": 2001, "userMessage": "Not found"], status: 404)
        }
    }

    func bearer(_ request: HTTPRequest) -> String? {
        guard let value = request.headers["authorization"], value.hasPrefix("Bearer ") else { return nil }
        return String(value.dropFirst(7))
    }

    private func token(_ form: [String: String], _ state: State) async -> HTTPResponse {
        switch form["grant_type"] {
        case "urn:ietf:params:oauth:grant-type:device_code":
            guard form["client_id"] == Self.deviceClient.id, form["client_secret"] == Self.deviceClient.secret else { return Self.oauthError("invalid_client", status: 401) }
            guard let code = form["device_code"], let device = state.devices[code] else { return Self.oauthError("invalid_grant") }
            let poll = device.polls[min(device.asked, device.polls.count - 1)]
            lock.withLock { self.state.devices[code]?.asked += 1 }
            switch poll {
            case .pending: return Self.oauthError("authorization_pending")
            case .slowDown: return Self.oauthError("slow_down")
            case .expired: return Self.oauthError("expired_token")
            case .denied: return Self.oauthError("access_denied")
            case .approved:
                let pair = issue()
                return tokens(access: pair.access, refresh: pair.refresh, user: state.tokenNamesUser)
            }
        case "authorization_code":
            guard form["client_id"] == Self.pkceClient.id, let code = form["code"], let issued = state.codes[code] else { return Self.oauthError("invalid_grant") }
            let verifier = form["code_verifier"] ?? ""
            let expected = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            guard expected == issued.challenge, form["client_unique_key"] == issued.uniqueKey else { return Self.oauthError("invalid_grant") }
            lock.withLock { _ = self.state.codes.removeValue(forKey: code) }
            let pair = issue()
            return tokens(access: pair.access, refresh: pair.refresh, user: state.tokenNamesUser)
        case "refresh_token":
            while lock.withLock({ self.state.holdRefresh && !self.state.released }) { try? await Task.sleep(for: .milliseconds(5)) }
            if let refusal = read(\.refreshRefusal) { return Self.oauthError(refusal.error, status: refusal.status) }
            guard let refresh = form["refresh_token"], read({ $0.refreshTokens.contains(refresh) }) else { return Self.oauthError("invalid_grant") }
            let known = [Self.deviceClient, Self.pkceClient].first { $0.id == form["client_id"] }
            guard let known, form["client_secret"] == known.secret else { return Self.oauthError("invalid_client", status: 401) }
            let access = lock.withLock { () -> String in
                self.state.issued += 1
                let access = "access-\(self.state.issued)"
                self.state.accessTokens.insert(access)
                return access
            }
            // TIDAL answers a refresh with a new access token and no new refresh token.
            return tokens(access: access, refresh: nil, user: false)
        default:
            return Self.oauthError("unsupported_grant_type")
        }
    }
}
