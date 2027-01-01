//
// Vespertine: the smart playlist "Rating" rule counts stars, whatever scale the tag used.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB
import Testing
@testable import VespertineLibrary

@Suite("Smart playlist rating rule")
struct SmartRatingTests {
    /// Songs by what their file says (the name) and the stars that is worth: 0–5 as it is, 0–100 (RATING) in fifths, 0–255
    /// (ID3 POPM) in 51s. `nil` is a song nobody rated.
    static let songs: [(name: String, raw: Int?, stars: Int?)] = [
        ("none", nil, nil), ("zero", 0, 0),
        ("s1", 1, 1), ("s3", 3, 3), ("s5", 5, 5),
        ("p20", 20, 1), ("p60", 60, 3), ("p70", 70, 4), ("p80", 80, 4), ("p100", 100, 5),
        ("b64", 64, 3), ("b128", 128, 3), ("b153", 153, 3), ("b204", 204, 4), ("b255", 255, 5),
    ]

    func library() throws -> LibraryDatabase {
        let db = try LibraryDatabase.inMemory()
        let source = try db.addSource(LibrarySource(path: "/m", mode: .reference))
        try db.writer.write { db in
            for song in Self.songs {
                var t = Track.stub(path: "/m/\(song.name).flac")
                t.sourceId = source.id
                t.rating = song.raw
                try t.insert(db)
            }
        }
        return db
    }

    func names(_ db: LibraryDatabase, _ op: SmartRule.Operator, _ value: String) throws -> [String] {
        let rules = SmartRules(rules: [SmartRule(field: .rating, op: op, value: value)])
        return try db.tracks(in: Playlist(name: "t", smartRules: rules)).map { ($0.filePath as NSString).lastPathComponent.replacingOccurrences(of: ".flac", with: "") }.sorted()
    }

    @Test("Rating rules compare stars: every operator, every star, for 0–5, 0–100 and 0–255 files alike")
    func everyOperator() throws {
        let db = try library()
        for wanted in 0...5 {
            let value = "\(wanted)"
            // What a song with these stars does with each operator. An unrated song (no rating at all) is never "is", "≥" or
            // "≤" anything, and is not any number of stars: it is in "is not". That is what the rule did before stars.
            func expected(_ keep: (Int) -> Bool, unrated: Bool = false) -> [String] {
                Self.songs.filter { $0.stars.map(keep) ?? unrated }.map(\.name).sorted()
            }
            #expect(try names(db, .equals, value) == expected { $0 == wanted }, "is \(wanted)")
            #expect(try names(db, .notEquals, value) == expected({ $0 != wanted }, unrated: true), "is not \(wanted)")
            #expect(try names(db, .greaterOrEqual, value) == expected { $0 >= wanted }, "≥ \(wanted)")
            #expect(try names(db, .lessOrEqual, value) == expected { $0 <= wanted }, "≤ \(wanted)")
        }
    }

    @Test("The SQL and the Swift conversion to stars agree on every stored value, 0…255 and beyond, and on none")
    func sqlMatchesSwift() throws {
        let queue = try DatabaseQueue()
        let values: [Int] = Array(-3...300) + [1_000, 100_000]
        let fromSQL = try queue.read { db -> [Int?] in
            try values.map { try Int.fetchOne(db, sql: "SELECT \(RatingStars.sql("rating")) FROM (SELECT ? AS rating)", arguments: [$0]) }
        }
        #expect(fromSQL == values.map { RatingStars.count($0) })
        #expect(try queue.read { try Row.fetchOne($0, sql: "SELECT \(RatingStars.sql("rating")) AS stars FROM (SELECT NULL AS rating)") }?["stars"] == DatabaseValue.null)
    }

    @Test("Stars: what the song list showed before for 0…255 is unchanged, and within each scale more rating never means fewer stars")
    func stars() {
        func shownBefore(_ rating: Int) -> Int {
            guard rating > 0 else { return 0 }
            let stars = rating <= 5 ? rating : rating <= 100 ? Int((Double(rating) / 20).rounded()) : Int((Double(rating) / 51).rounded())
            return max(1, min(5, stars))
        }
        for rating in -3...255 { #expect(RatingStars.count(rating) == shownBefore(rating), "\(rating)") }
        #expect(RatingStars.count(100_000) == 5)
        // (Not across scales: 5 is five stars of 0–5, 6 is one star of 0–100, 101 is two stars of 0–255.)
        for rating in Array(7...100) + Array(102...255) { #expect(RatingStars.count(rating) >= RatingStars.count(rating - 1), "\(rating)") }
        var track = Track.stub(path: "/m/a.flac")
        #expect(track.ratingStarCount == nil)
        track.rating = 128
        #expect(track.ratingStarCount == 3)
    }

    @Test("The cases from the bug: a 3-star MP3 is 3, and ≥ 5 is only the five-star songs")
    func theReport() throws {
        let db = try library()
        #expect(try names(db, .equals, "3") == ["b128", "b153", "b64", "p60", "s3"])
        #expect(try names(db, .greaterOrEqual, "5") == ["b255", "p100", "s5"])
        #expect(try names(db, .lessOrEqual, "0") == ["zero"])
    }

    @Test("A saved rule above five compares raw ratings")
    func rawThreshold() throws {
        let db = try library()
        #expect(try names(db, .greaterOrEqual, "80") == Self.songs.filter { ($0.raw ?? 0) >= 80 }.map(\.name).sorted())
        #expect(try names(db, .lessOrEqual, "80") == Self.songs.filter { ($0.raw ?? 999) <= 80 }.map(\.name).sorted())
    }
}
