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
        let queue = try LibraryDatabase.inMemory().writer
        let values: [Int] = Array(-3...300) + [1_000, 100_000, .max]
        for scale: RatingScale? in [.stars, .percent, .popm, nil] {
            let fromSQL = try queue.read { db -> [Int?] in
                try values.map {
                    try Int.fetchOne(db, sql: "SELECT vesperStars(?, ?, 'a.flac')", arguments: [$0, scale?.rawValue])
                }
            }
            #expect(fromSQL == values.map { RatingStars.count($0, scale: scale, path: "a.flac") })
        }
        #expect(try queue.read { try Int.fetchOne($0, sql: "SELECT vesperStars(NULL, 255, 'a.mp3')") } == nil)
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

    @Test("An ID3 byte stays on the same scale below 100")
    func popm() throws {
        let db = try LibraryDatabase.inMemory()
        try db.writer.write { db in
            for i in 1...5 {
                var t = Track.stub(path: "/m/\(i).mp3")
                t.rating = i * 51
                try t.insert(db)
                #expect(t.ratingStarCount == i)
            }
        }
        let rules = SmartRules(rules: [SmartRule(field: .rating, op: .greaterOrEqual, value: "3")])
        let hits = try db.tracks(in: Playlist(name: "t", smartRules: rules))
        #expect(hits.compactMap(\.rating).sorted() == [153, 204, 255])
    }

    @Test("POPM bytes as Windows, Mp3tag and MusicBee write them, and 51 a star, show the stars that were meant")
    func popmConventions() {
        func stars(_ byte: Int) -> Int { RatingStars.count(byte, scale: .popm, path: "a.mp3") }
        #expect([1, 64, 128, 196, 255].map(stars) == [1, 2, 3, 4, 5])
        #expect([51, 102, 153, 204, 255].map(stars) == [1, 2, 3, 4, 5])
        #expect([54, 118, 186, 242].map(stars) == [2, 3, 4, 5])
        for scale: RatingScale? in [.stars, .percent, .popm, nil] {
            #expect((0...5).map { RatingStars.count($0, scale: scale, path: "a.mp3") } == [0, 1, 2, 3, 4, 5])
        }
    }

    @Test("Read the rating's tag type and leave its raw value intact")
    func ratingTags() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let flac = dir.appendingPathComponent("song.flac")
        try FileManager.default.copyItem(at: ContainerLibraryTests.fixture("stereo24.flac"), to: flac)
        try MultiValueGenreTests.setValues("RATING", ["20"], of: flac)
        let percent = try MetadataReader.read(url: flac, artwork: nil)
        #expect(percent.rating == 20 && percent.ratingStarCount == 1)
        // Some players write plain stars into the same field.
        try MultiValueGenreTests.setValues("RATING", ["4"], of: flac)
        #expect(try MetadataReader.read(url: flac, artwork: nil).ratingStarCount == 4)
        let mp3 = dir.appendingPathComponent("song.mp3")
        var audio = try Data(contentsOf: ContainerLibraryTests.fixture("gapless.mp3"))
        if audio.starts(with: "ID3".utf8) {
            let size = audio[6..<10].reduce(0) { $0 * 128 + Int($1) }
            audio.removeFirst(10 + size)
        }
        let db = try LibraryDatabase.inMemory()
        try db.writer.write { db in
            var p = percent
            try p.insert(db)
            for byte in [51, 102, 153, 204, 255] {
                let body: [UInt8] = [120, 0, UInt8(byte), 0, 0, 0, 1]
                var tag = Data("ID3".utf8) + Data([3, 0, 0, 0, 0, 0, 17]) + Data("POPM".utf8)
                tag += Data([0, 0, 0, 7, 0, 0]) + Data(body)
                try (tag + audio).write(to: mp3)
                var t = try MetadataReader.read(url: mp3, artwork: nil)
                #expect(t.rating == byte && t.ratingStarCount == byte / 51)
                t.location += "-\(byte)"
                try t.insert(db)
            }
        }
        let rules = SmartRules(rules: [SmartRule(field: .rating, op: .equals, value: "1")])
        #expect(try db.tracks(in: Playlist(name: "one", smartRules: rules)).compactMap(\.rating).sorted() == [20, 51])
    }
}
