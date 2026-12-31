//
// Vespertine: the order of an artist's albums, and the year beside an album's format.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation

/// How an artist's page orders the artist's albums. Albums without a year come last in both year orders.
public enum ArtistAlbumOrder: String, Sendable, CaseIterable {
    case newest, oldest, title

    public static let defaultsKey = "artistAlbumOrder"

    public func sorted(_ albums: [Album]) -> [Album] {
        albums.sorted { (a: Album, b: Album) -> Bool in
            inOrder(a, b)
        }
    }

    private func inOrder(_ a: Album, _ b: Album) -> Bool {
        switch self {
        case .newest, .oldest:
            if a.year != b.year {
                guard let x = a.year else { return false }
                guard let y = b.year else { return true }
                return self == .newest ? x > y : x < y
            }
            return byTitle(a, b)
        case .title:
            let titles = a.title.localizedStandardCompare(b.title)
            if titles != .orderedSame { return titles == .orderedAscending }
            // The same title twice (an original and its reissue): the older first, one without a year last.
            if a.year != b.year {
                guard let x = a.year else { return false }
                guard let y = b.year else { return true }
                return x < y
            }
            return a.key < b.key
        }
    }

    private func byTitle(_ a: Album, _ b: Album) -> Bool {
        let titles = a.title.localizedStandardCompare(b.title)
        return titles != .orderedSame ? titles == .orderedAscending : a.key < b.key
    }
}

public extension Album {
    /// " · 1999" to follow an album's format, or nothing when its year isn't known.
    static func yearSuffix(_ year: Int?) -> String {
        guard let year else { return "" }
        return " · " + String(year)
    }

    /// "FLAC 24/96 · 1999": the album's format, and its year when known.
    var formatAndYear: String { formatSummary + Album.yearSuffix(year) }
}
