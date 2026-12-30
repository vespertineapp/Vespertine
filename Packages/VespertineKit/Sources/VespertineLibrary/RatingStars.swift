//
// Vespertine: a stored rating as stars, for what is shown, sorted and matched by smart playlist rules.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation

/// A song's `rating` is whatever its file held: 0–5, 0–100 (as most taggers write RATING in Vorbis and APE tags) or 0–255
/// (ID3's POPM byte, which SFBAudioEngine hands over unchanged). Stored values are never rewritten; this turns one into
/// stars, 0 to 5, wherever stars are wanted.
public enum RatingStars {
    /// 1…5 are stars already, 6…100 count in fifths and 101 and up in 51sts, rounded to the nearest star (halves up) and held
    /// to 1…5 (a rating of 6 to 9 is still one star, a large one is five). 0 and below is no stars.
    public static func count(_ rating: Int) -> Int {
        if rating <= 0 { return 0 }
        if rating <= 5 { return rating }
        if rating <= 100 { return max(1, (rating + 10) / 20) }
        return min(5, (2 * rating + 51) / 102)
    }

    /// The same as `count(_:)`, as SQL on `column`, with the same whole-number arithmetic so the two agree on every value. No
    /// rating (NULL) stays NULL, so a rule never mistakes an unrated song for a rated one.
    static func sql(_ column: String = "rating") -> String {
        "(CASE WHEN \(column) IS NULL THEN NULL WHEN \(column) <= 0 THEN 0 WHEN \(column) <= 5 THEN \(column) "
            + "WHEN \(column) <= 100 THEN MAX(1, (\(column) + 10) / 20) ELSE MIN(5, (2 * \(column) + 51) / 102) END)"
    }
}

extension Track {
    /// The rating as 0…5 stars, or nil for a song with none.
    public var ratingStarCount: Int? { rating.map(RatingStars.count) }
}
