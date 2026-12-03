//
// Vespertine: lyrics from LRCLIB (lrclib.net), for a song that has none of its own. Off until switched on.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation

/// What LRCLIB is asked for a song.
public struct LRCLIBQuery: Hashable, Sendable {
    public var artist: String
    public var title: String
    public var album: String?
    public var duration: Int?

    public init?(track: Track) { return nil }

    public var url: URL { URL(string: "https://lrclib.net/api/get")! }
}

public actor LRCLIBClient {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static let defaultBackOff: TimeInterval = 60

    public static func userAgent(version: String) -> String { "" }

    public init(cacheDirectory: URL, version: String? = nil, timeout: TimeInterval = 8,
                now: @escaping @Sendable () -> Date = { Date() }, transport: Transport? = nil) {}

    public func lyrics(for track: Track, enabled: Bool) async -> Lyrics? { nil }
}
