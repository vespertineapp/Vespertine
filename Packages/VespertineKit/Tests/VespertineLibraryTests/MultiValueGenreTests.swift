//
// Vespertine: a song tagged with several genres counts under each of them, in every format that can hold several (#645).
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CVespertineTags
import Foundation
import GRDB
import Testing
@testable import VespertineLibrary

@Suite("Songs with several genre tags")
struct MultiValueGenreTests {
    /// Where the audio fixtures of the other test targets live (small real Ogg Vorbis, Opus and MP3 files).
    private static let formats = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("VespertineAudioTests/Fixtures/Formats", isDirectory: true)

    /// A real small file of the format in its own folder (so each is its own album), with `genres` as separate GENRE values.
    private static func song(_ ext: String, in root: URL, genres: [String]) throws -> URL {
        let folder = root.appendingPathComponent("Album \(ext)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("song.\(ext)")
        try? FileManager.default.removeItem(at: url)   // a test may make the same song twice, with other genres
        switch ext {
        case "flac", "m4a": try NetworkTests.writeAudio(url, seconds: 0.2)
        case "ogg": try FileManager.default.copyItem(at: formats.appendingPathComponent("vorbis-stereo.ogg"), to: url)
        case "opus": try FileManager.default.copyItem(at: formats.appendingPathComponent("gapless.opus"), to: url)
        case "mp3": try FileManager.default.copyItem(at: formats.appendingPathComponent("gapless.mp3"), to: url)
        default: preconditionFailure("no fixture for \(ext)")
        }
        try setValues("TITLE", ["Song"], of: url)
        try setValues("GENRE", genres, of: url)
        return url
    }

    static func setValues(_ key: String, _ values: [String], of url: URL) throws {
        let copies = values.compactMap { strdup($0) }
        defer { copies.forEach { free($0) } }
        let status = copies.map { UnsafePointer($0) }.withUnsafeBufferPointer { nvt_property_set(url.path, key, $0.baseAddress, Int32(values.count)) }
        try #require(status == 0, "TagLib couldn't write \(key) into \(url.lastPathComponent)")
    }

    /// What the file itself holds for `key`, value by value (TagLib's property map).
    static func values(_ key: String, of url: URL) -> [String] {
        var buffer = [CChar](repeating: 0, count: 4096)
        let count = nvt_property_get(url.path, key, &buffer, Int32(buffer.count))
        return count > 0 ? String(cString: buffer).components(separatedBy: "\n") : []
    }

    private func album(_ genre: String?) -> Album {
        Album(key: "a", title: "A", artist: "A", year: nil, genre: genre, trackCount: 1, duration: 1, artworkKey: nil,
              formatSummary: "FLAC", codec: "FLAC", maxBitDepth: 16, maxSampleRate: 44_100, isHiRes: false, isDSD: false,
              addedAt: .now, totalSize: 1, sourcePath: nil)
    }

    static let formatNames = ["flac", "ogg", "opus", "mp3", "m4a"]

    @Test("The reader returns every GENRE value, joined with \"; \"", arguments: formatNames)
    func readerKeepsEveryValue(ext: String) throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        for genres in [["Folk", "Rock"], ["Jazz", "Blues", "Soul"]] {
            let url = try Self.song(ext, in: dir, genres: genres)
            #expect(Self.values("GENRE", of: url) == genres, "the file really holds \(genres.count) values")
            let track = try MetadataReader.read(url: url, artwork: nil)
            #expect(track.genre == genres.joined(separator: "; "))
        }
    }

    @Test("Through the library, an album counts under each of its genres and passes each genre's filter", arguments: formatNames)
    func albumCountsUnderEachGenre(ext: String) async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        _ = try Self.song(ext, in: dir, genres: ["Folk", "Rock", "Jazz"])
        let db = try LibraryDatabase.inMemory()
        let scanner = LibraryScanner(database: db, artwork: ArtworkStore(directory: dir.appendingPathComponent(".art")))
        await scanner.setSkipsNonMusic(false)   // fixtures are short clips
        try await scanner.scan(db.addSource(LibrarySource(path: dir.path, mode: .reference)))
        let albums = try db.albums()
        #expect(albums.count == 1)
        let summary = Genres.summarize(albums)
        #expect(summary.map(\.name) == ["Folk", "Jazz", "Rock"])
        #expect(summary.allSatisfy { $0.albumCount == 1 })
        #expect(albums.first?.facts.genres == Set(["folk", "rock", "jazz"].map(Genres.key)))
        let song = try #require(try db.allTracks().first)
        #expect(FilterFacts(track: song).genres == Set(["folk", "rock", "jazz"].map(Genres.key)))
    }

    @Test("One value reads exactly as before, even with a comma, a slash or a semicolon in it", arguments: formatNames)
    func oneValueIsUnchanged(ext: String) throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        for genre in ["Rock", "Pop/Rock", "Folk, World", "Rock; Blues"] {
            let url = try Self.song(ext, in: dir, genres: [genre])
            let track = try MetadataReader.read(url: url, artwork: nil)
            #expect(track.genre == genre)
        }
        // "Pop/Rock" stays one genre; the two comma and semicolon names split as they always did.
        #expect(Genres.split("Pop/Rock") == ["Pop/Rock"])
    }

    @Test("A file with no genre has none")
    func noGenre() throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = try Self.song("flac", in: dir, genres: [])
        #expect(try MetadataReader.read(url: url, artwork: nil).genre == nil)
    }

    // MARK: Editing

    private func library(_ dir: URL) async throws -> (LibraryDatabase, LibraryScanner, TagWriter, Track) {
        let db = try LibraryDatabase.inMemory()
        let scanner = LibraryScanner(database: db, artwork: ArtworkStore(directory: dir.appendingPathComponent(".art")))
        await scanner.setSkipsNonMusic(false)   // fixtures are short clips
        try await scanner.scan(db.addSource(LibrarySource(path: dir.path, mode: .reference)))
        let writer = TagWriter(database: db, scanner: scanner, backupDirectory: dir.appendingPathComponent(".backups"))
        return (db, scanner, writer, try #require(try db.allTracks().first))
    }

    @Test("Saving another field leaves two genre tags as two tags, and a rescan reads them back", arguments: formatNames)
    func savingAnotherFieldKeepsTheValues(ext: String) async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = try Self.song(ext, in: dir, genres: ["Folk", "Rock"])
        let (db, _, writer, track) = try await library(dir)
        #expect(track.genre == "Folk; Rock")
        let result = try await writer.apply(TagEdit(fields: [.title: "Edited"]), to: [track])
        #expect(result.written == 1 && result.failures.isEmpty)
        #expect(Self.values("GENRE", of: url) == ["Folk", "Rock"])
        #expect(try db.allTracks().first?.genre == "Folk; Rock")
    }

    @Test("A genre edited to \"A; B; C\" is written as three tags where the format holds several", arguments: formatNames)
    func editedToThreeValues(ext: String) async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = try Self.song(ext, in: dir, genres: ["Folk", "Rock"])
        let (db, _, writer, track) = try await library(dir)
        let result = try await writer.apply(TagEdit(fields: [.genre: "Folk; Rock; Jazz"]), to: [track])
        #expect(result.written == 1 && result.failures.isEmpty)
        #expect(Self.values("GENRE", of: url) == ["Folk", "Rock", "Jazz"])
        #expect(try db.allTracks().first?.genre == "Folk; Rock; Jazz")
    }

    @Test("An edit to one genre, or to none, is as it was")
    func editedToOneOrNone() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = try Self.song("flac", in: dir, genres: ["Folk", "Rock"])
        let (db, _, writer, track) = try await library(dir)
        _ = try await writer.apply(TagEdit(fields: [.genre: "Pop, Soul"]), to: [track])
        #expect(Self.values("GENRE", of: url) == ["Pop, Soul"], "a comma is not a separator when writing")
        let again = try #require(try db.allTracks().first)
        _ = try await writer.apply(TagEdit(fields: [.genre: nil]), to: [again])
        #expect(Self.values("GENRE", of: url).isEmpty)
    }

    @Test("A genre tag someone wrote as one value \"A; B\" stays one value unless edited")
    func oneTagWithASemicolonStaysOne() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = try Self.song("flac", in: dir, genres: ["Folk; Rock"])
        let (_, _, writer, track) = try await library(dir)
        _ = try await writer.apply(TagEdit(fields: [.title: "Edited"]), to: [track])
        #expect(Self.values("GENRE", of: url) == ["Folk; Rock"])
    }

    @Test("A batch edit sets the same genres on every file")
    func batchEdit() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let a = try Self.song("flac", in: dir, genres: ["Folk", "Rock"])
        let b = try Self.song("opus", in: dir, genres: ["Jazz"])
        let db = try LibraryDatabase.inMemory()
        let scanner = LibraryScanner(database: db, artwork: ArtworkStore(directory: dir.appendingPathComponent(".art")))
        await scanner.setSkipsNonMusic(false)
        try await scanner.scan(db.addSource(LibrarySource(path: dir.path, mode: .reference)))
        let writer = TagWriter(database: db, scanner: scanner, backupDirectory: dir.appendingPathComponent(".backups"))
        let tracks = try db.allTracks()
        #expect(tracks.count == 2)
        let result = try await writer.apply(TagEdit(fields: [.genre: "Blues; Soul"]), to: tracks)
        #expect(result.written == 2 && result.failures.isEmpty)
        #expect(Self.values("GENRE", of: a) == ["Blues", "Soul"])
        #expect(Self.values("GENRE", of: b) == ["Blues", "Soul"])
    }

    // MARK: Libraries already scanned

    @Test("A library scanned before reads every genre again after the upgrade; a plain rescan alone doesn't")
    func upgradeReadsAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        _ = try Self.song("flac", in: dir, genres: ["Folk", "Rock"])
        _ = try Self.song("m4a", in: dir, genres: ["Jazz"])
        let db = try LibraryDatabase.inMemory()
        let scanner = LibraryScanner(database: db, artwork: ArtworkStore(directory: dir.appendingPathComponent(".art")))
        await scanner.setSkipsNonMusic(false)
        let source = try db.addSource(LibrarySource(path: dir.path, mode: .reference))
        try await scanner.scan(source)
        // What the reader before this one stored: the first genre only.
        try await db.writer.write { try $0.execute(sql: "UPDATE track SET genre = 'Folk' WHERE genre = 'Folk; Rock'") }
        #expect(try await scanner.scan(source).updated == 0, "unchanged files aren't read again by a rescan")
        #expect(Set(try db.allTracks().compactMap(\.genre)) == ["Folk", "Jazz"])
        // The upgrade's migration, then the next scan.
        try await db.writer.write { try $0.execute(sql: LibraryDatabase.everyGenreRecheckSQL) }
        #expect(try await scanner.scan(source).updated == 1, "only the FLAC is read again; the M4A's single genre can't be several")
        #expect(Set(try db.allTracks().compactMap(\.genre)) == ["Folk; Rock", "Jazz"])
    }

    // MARK: Rules

    @Test("A smart playlist rule \"genre is X\" still finds a song whose X is not its first genre; \"is not\" leaves it out")
    func smartRules() throws {
        let db = try LibraryDatabase.inMemory()
        func track(_ n: Int, _ genre: String?) -> Track {
            var t = Track.stub(path: "/m/\(n).flac"); t.title = "T\(n)"; t.genre = genre; return t
        }
        try db.writer.write { db in
            for t in [track(1, "Folk; Rock"), track(2, "Rock"), track(3, "Pop/Rock"), track(4, "Hard Rock; Folk"), track(5, nil)] {
                var t = t; try t.insert(db)
            }
        }
        func titles(_ op: SmartRule.Operator, _ value: String) throws -> [String] {
            let (sql, args) = try #require(SmartRule(field: .genre, op: op, value: value).sql())
            return try db.writer.read { try String.fetchAll($0, sql: "SELECT title FROM track WHERE \(sql) ORDER BY title", arguments: args) }
        }
        #expect(try titles(.equals, "rock") == ["T1", "T2"])
        #expect(try titles(.equals, "Folk") == ["T1", "T4"])
        #expect(try titles(.equals, "Folk; Rock") == ["T1"])
        #expect(try titles(.notEquals, "Rock") == ["T3", "T4", "T5"])
        #expect(try titles(.contains, "Folk") == ["T1", "T4"])
    }

    @Test("A saved whole ID3 spelling still matches after the reader sees separate values")
    func wholeGenre() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        _ = try Self.song("mp3", in: dir, genres: ["Folk", "Jazz"])
        let db = try LibraryDatabase.inMemory()
        let scanner = LibraryScanner(database: db, artwork: ArtworkStore(directory: dir.appendingPathComponent(".art")))
        await scanner.setSkipsNonMusic(false)
        let source = try db.addSource(LibrarySource(path: dir.path, mode: .reference))
        try await scanner.scan(source)
        for op in [SmartRule.Operator.equals, .notEquals] {
            let rule = SmartRule(field: .genre, op: op, value: "Folk / Jazz")
            let hits = try db.tracks(in: Playlist(name: "t", smartRules: SmartRules(rules: [rule])))
            #expect(hits.count == (op == .equals ? 1 : 0))
        }
    }
}
