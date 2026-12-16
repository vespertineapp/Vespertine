//
// Vespertine: the plays that haven't reached Last.fm yet, kept in a file so they survive a quit, a crash and no network.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation

public struct LastFMQueueStore: Sendable {
    struct Contents: Codable, Equatable {
        var version = 1
        /// Whose plays these are. Plays are never sent to another account.
        var user: String?
        var plays: [LastFMPlay] = []
    }

    public let url: URL

    public init(url: URL) { self.url = url }

    /// What the file holds; empty when there's no file or it can't be read (the unreadable file is set aside, not lost).
    func load(log: (String) -> Void = { _ in }) -> Contents {
        guard let data = try? Data(contentsOf: url) else { return Contents() }
        do {
            return try JSONDecoder().decode(Contents.self, from: data)
        } catch {
            let aside = url.deletingPathExtension().appendingPathExtension("unreadable.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: url, to: aside)
            log("The Last.fm queue couldn't be read (\(error.localizedDescription)); kept as \(aside.lastPathComponent)")
            return Contents()
        }
    }

    /// Writes the whole file at once (a crash leaves the old one or the new one). An empty queue removes it.
    func save(_ contents: Contents) throws {
        if contents.plays.isEmpty, contents.user == nil {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(contents).write(to: url, options: .atomic)
    }
}
