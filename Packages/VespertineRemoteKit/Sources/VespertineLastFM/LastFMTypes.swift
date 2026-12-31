//
// Vespertine: what Last.fm is sent and what it answers: songs, plays, sessions, errors.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation

/// The API key and shared secret Vespertine signs its Last.fm calls with. They are the listener's own (typed into Settings,
/// kept in the Keychain) or, optionally, the ones a build carries (never from the source: docs/LASTFM.md). With neither,
/// Settings asks for a key and nothing is sent.
public struct LastFMConfig: Equatable, Sendable {
    public var apiKey: String
    public var secret: String

    public init(apiKey: String, secret: String) {
        self.apiKey = apiKey
        self.secret = secret
    }

    /// The configuration a build carries in its Info.plist values, or nil when either is missing, still the placeholder, or
    /// an unexpanded `$(LASTFM_API_KEY)`.
    public static func fromBuild(apiKey: Any?, secret: Any?) -> LastFMConfig? {
        func clean(_ value: Any?) -> String? {
            guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  !text.hasPrefix("$("), !text.uppercased().hasPrefix("YOUR_") else { return nil }
            return text
        }
        guard let key = clean(apiKey), let secret = clean(secret) else { return nil }
        return LastFMConfig(apiKey: key, secret: secret)
    }

    /// What a listener typed or pasted: trimmed, and nil when either part is empty or has a space inside (a key is one
    /// unbroken string, so a space means it was not copied whole).
    public static func entered(apiKey: String, secret: String) -> LastFMConfig? {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        func whole(_ text: String) -> Bool { !text.isEmpty && text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil }
        guard whole(key), whole(secret) else { return nil }
        return LastFMConfig(apiKey: key, secret: secret)
    }

    /// Where the key in use came from.
    public enum Source: Equatable, Sendable {
        /// The listener's own, from Settings.
        case own
        /// The one the build carries.
        case build
        case none
    }

    public struct Choice: Equatable, Sendable {
        public var config: LastFMConfig?
        public var source: Source

        public init(config: LastFMConfig?, source: Source) {
            self.config = config
            self.source = source
        }
    }

    /// The listener's own key wins over the build's.
    public static func choose(own: LastFMConfig?, build: LastFMConfig?) -> Choice {
        if let own { return Choice(config: own, source: .own) }
        if let build { return Choice(config: build, source: .build) }
        return Choice(config: nil, source: .none)
    }

    /// The key for showing: the first and last four characters, which tell two keys apart without giving it away.
    public var maskedKey: String {
        apiKey.count >= 16 ? "\(apiKey.prefix(4))…\(apiKey.suffix(4))" : "••••"
    }
}

/// Where the listener's own key and secret are kept (the Keychain, in the app).
public protocol LastFMKeyStore: Sendable {
    func load() -> LastFMConfig?
    /// Saves the key, or removes it when nil. Returns whether it worked.
    @discardableResult func save(_ config: LastFMConfig?) -> Bool
}

/// What Last.fm said to a key and secret that were tried (auth.getToken).
public enum LastFMKeyCheck: Equatable, Sendable {
    case valid
    /// Error 10: Last.fm doesn't know the API key.
    case invalidKey
    /// Error 13: the signature didn't match, which with a known key means the shared secret is wrong.
    case invalidSecret
    /// Error 26: Last.fm has suspended the key.
    case suspended
    /// Error 29: too many calls just now.
    case busy
    /// No answer, or one that wasn't Last.fm's: nothing is known about the key.
    case unreachable
    /// Anything else Last.fm said, in its words.
    case refused(String)

    /// What a failed call says about the key.
    public init(_ error: LastFMError) {
        switch error {
        case .network: self = .unreachable
        case .api(let code, _):
            switch code {
            case 10: self = .invalidKey
            case 13: self = .invalidSecret
            case 26: self = .suspended
            case 29: self = .busy
            case 8, 11, 16: self = .unreachable
            default: self = .refused(error.message)
            }
        }
    }

    /// The key or the secret is what Last.fm refused.
    public var isKeyProblem: Bool { self == .invalidKey || self == .invalidSecret || self == .suspended }
}

/// A song as Last.fm wants it described.
public struct LastFMTrack: Codable, Equatable, Hashable, Sendable {
    public var artist: String
    public var title: String
    public var album: String?
    public var albumArtist: String?
    public var trackNumber: Int?
    /// Seconds.
    public var duration: Int?
    /// The MusicBrainz recording ID.
    public var mbid: String?

    public init(artist: String, title: String, album: String? = nil, albumArtist: String? = nil, trackNumber: Int? = nil,
                duration: Int? = nil, mbid: String? = nil) {
        self.artist = artist
        self.title = title
        self.album = album
        self.albumArtist = albumArtist
        self.trackNumber = trackNumber
        self.duration = duration
        self.mbid = mbid
    }

    /// The parameters that describe the song, under `suffix` (`""` for one song, `"[0]"` for the first of a batch).
    /// What isn't known is left out, which Last.fm requires: an empty album is not "no album".
    func parameters(suffix: String = "") -> [String: String] {
        var out = ["artist\(suffix)": artist, "track\(suffix)": title]
        if let album = album?.nonEmpty { out["album\(suffix)"] = album }
        if let albumArtist = albumArtist?.nonEmpty { out["albumArtist\(suffix)"] = albumArtist }
        if let trackNumber, trackNumber > 0 { out["trackNumber\(suffix)"] = String(trackNumber) }
        if let duration, duration > 0 { out["duration\(suffix)"] = String(duration) }
        if let mbid = mbid?.nonEmpty { out["mbid\(suffix)"] = mbid }
        return out
    }
}

extension String {
    var nonEmpty: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}

/// A play that counted: the song and when it started (Unix seconds, UTC), which is the time Last.fm files it under.
public struct LastFMPlay: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var track: LastFMTrack
    public var timestamp: Int

    public init(id: UUID = UUID(), track: LastFMTrack, timestamp: Int) {
        self.id = id
        self.track = track
        self.timestamp = timestamp
    }
}

/// The signed-in account.
public struct LastFMSession: Equatable, Sendable {
    public var key: String
    public var user: String

    public init(key: String, user: String) {
        self.key = key
        self.user = user
    }
}

/// What Last.fm said about one scrobble it did not take.
public struct LastFMIgnored: Equatable, Sendable {
    public var play: LastFMPlay
    public var code: Int
    public var message: String
}

/// How a batch of scrobbles went.
public struct LastFMScrobbleResult: Equatable, Sendable {
    public var accepted: Int
    public var ignored: [LastFMIgnored]
}

/// Why a call failed, sorted by what to do about it.
public enum LastFMError: Error, Equatable, Sendable {
    /// Last.fm answered with an error code (https://www.last.fm/api/errorcodes).
    case api(code: Int, message: String)
    /// No answer: offline, timed out, or an answer that wasn't Last.fm's.
    case network(String)

    public enum Action: Equatable, Sendable {
        /// 9: the session was revoked or is no good. Sign out and ask to connect again.
        case signOut
        /// 8, 11, 16 and anything that isn't an answer: try again later.
        case retry
        /// 29: too many calls. Try again later, and not soon.
        case backOff
        /// 14: the token has not been approved in the browser yet.
        case notApprovedYet
        /// 4, 15: the token is wrong or expired.
        case tokenGone
        /// 10, 13, 26: something is wrong with the application's key, not with the data. 33: the method needs a Last.fm Pro
        /// subscription, which is not the data's fault either. Keep everything, try again much later.
        case applicationRejected
        /// Anything else: this data is what Last.fm refuses.
        case rejected
    }

    public var action: Action {
        switch self {
        case .network: .retry
        case .api(let code, _):
            switch code {
            case 9: .signOut
            case 8, 11, 16: .retry
            case 29: .backOff
            case 14: .notApprovedYet
            case 4, 15: .tokenGone
            case 10, 13, 26, 33: .applicationRejected
            default: .rejected
            }
        }
    }

    public var message: String {
        switch self {
        case .api(let code, let message): "Last.fm error \(code): \(message)"
        case .network(let message): message
        }
    }
}
