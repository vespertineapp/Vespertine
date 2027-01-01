//
// Vespertine: a stored rating as stars, for what is shown, sorted and matched by smart playlist rules.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import CVespertineTags

enum RatingScale: Int, Codable, Sendable {
    case stars = 5, percent = 100, popm = 255

    static func read(from url: URL) -> RatingScale {
        // MP3 can also have APE tags. FLAC can also have ID3. Follow the same
        // precedence as the metadata reader when both kinds are present.
        switch url.pathExtension.lowercased() {
        case "mp3", "flac":
            return nvt_rating_is_popm(url.path) != 0 ? .popm : .percent
        case "ogg", "oga", "opus", "spx", "wv", "ape", "mpc": return .percent
        default: return TagWriter.usesID3v2(url) ? .popm : .stars
        }
    }
}

/// A song's `rating` is whatever its file held: 0–5, 0–100 (as most taggers write RATING in Vorbis and APE tags) or 0–255
/// (ID3's POPM byte, which SFBAudioEngine hands over unchanged). Stored values are never rewritten; this turns one into
/// stars, 0 to 5, wherever stars are wanted.
public enum RatingStars {
    static func count(_ value: Int, scale: RatingScale?, path: String) -> Int {
        guard value > 0 else { return 0 }
        // Old libraries only have a raw number until the file is read again.
        let legacyID3 = scale == nil && TagWriter.usesID3v2(URL(fileURLWithPath: path, isDirectory: false))
        switch scale {
        case .popm: return max(1, (min(value, 255) + 25) / 51)
        case .percent: return max(1, (min(value, 100) + 10) / 20)
        case .stars: return min(value, 5)
        case nil: return legacyID3 ? max(1, (min(value, 255) + 25) / 51) : count(value)
        }
    }

    /// For a rating with no recorded tag type, 1…5 are stars already, 6…100 count in fifths and 101 and up in 51sts, rounded to the nearest star (halves up) and held
    /// to 1…5 (a rating of 6 to 9 is still one star, a large one is five). 0 and below is no stars.
    public static func count(_ rating: Int) -> Int {
        if rating <= 0 { return 0 }
        if rating <= 5 { return rating }
        if rating <= 100 { return max(1, (rating + 10) / 20) }
        return (min(255, rating) + 25) / 51
    }
}

extension Track {
    /// The rating as 0…5 stars, or nil for a song with none.
    public var ratingStarCount: Int? { rating.map { RatingStars.count($0, scale: ratingScale, path: filePath) } }
}
