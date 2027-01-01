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
        // 1…5 are stars in every tag: some taggers write them into Vorbis comments, and a POPM byte of 1 is one star.
        guard value > 5 else { return max(0, value) }
        // Old libraries only have a raw number until the file is read again.
        let legacyID3 = scale == nil && TagWriter.usesID3v2(URL(fileURLWithPath: path, isDirectory: false))
        switch scale {
        case .popm: return popm(value)
        case .percent: return value > 100 ? count(value) : max(1, (value + 10) / 20)
        case .stars: return count(value)
        case nil: return legacyID3 ? popm(value) : count(value)
        }
    }

    /// The byte most taggers and Windows write: 1, 64, 128, 196 and 255 for one to five stars, with half stars between them.
    /// Others count 51 a star; only their 51 and 102 fall into another star's range.
    private static func popm(_ byte: Int) -> Int {
        switch byte {
        case ...31, 51: 1
        case ...95, 102: 2
        case ...159: 3
        case ...223: 4
        default: 5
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
