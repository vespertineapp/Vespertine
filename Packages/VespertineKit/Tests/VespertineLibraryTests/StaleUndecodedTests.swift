//
// Vespertine: songs read into the library before their format could be decoded ("Dolby AC-4") are named for what they
// are once they play, and their rows correct themselves without a scan of the library.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB
import Testing
import VespertineAudio
@testable import VespertineLibrary

@Suite("Rows named for a format that couldn't be decoded then")
struct StaleUndecodedTests {
    private func row(_ path: String, codec: String, lossless: Bool = false, tags: [String: String] = [:]) -> Track {
        var t = Track.stub(path: path)
        t.codec = codec; t.isLossless = lossless; t.bitDepth = lossless ? 24 : nil; t.sampleRate = 48_000; t.extraTags = tags
        return t
    }

    private func source(_ codec: String, _ encoding: SourceFormat.Encoding = .lossy, bits: Int? = nil, rate: Double = 48_000) -> SourceFormat {
        SourceFormat(encoding: encoding, codec: codec, sampleRate: rate, bitDepth: bits, channels: 2)
    }

    // MARK: Now Playing

    @Test("A song the library still calls Dolby AC-4 is marked for what the engine decodes, never \"can't be decoded\"")
    func playingAC4() throws {
        let stale = row("/m/My Way.m4a", codec: UndecodedFormat.ac4.name)
        #expect(stale.formatMark?.family == .notDecoded, "what the row says before it plays")
        let channel = try #require(FormatMark.playing(stale, source: source(DolbyAC4.channelCodec)))
        #expect(channel.family == .dolby && channel.text == "DOLBY AC-4" && channel.carrier == "Channel PCM")
        let objects = try #require(FormatMark.playing(stale, source: source(DolbyAC4.objectCodec)))
        #expect(objects.family == .dolby && objects.carrier == "A-JOC")
    }

    @Test("A file that truly can't be decoded still says so: before it plays, and when AC-4 is only sent on")
    func stillUndecodable() {
        for format in [UndecodedFormat.ac4, .mpegH] {
            let song = row("/m/x.mp4", codec: format.name)
            #expect(FormatMark.playing(song, source: nil) == FormatMark.notDecoded(format))
        }
        let refused = row("/m/29.97.mp4", codec: UndecodedFormat.ac4.name)
        #expect(FormatMark.playing(refused, source: source(DolbyAC4.codecName))?.family == .notDecoded,
                "AC-4 the engine passes to a receiver undecoded keeps its name")
    }

    @Test("Decoded Dolby E shares its name with the undecoded format, and isn't called undecodable")
    func dolbyE() {
        let song = row("/m/programme.wav", codec: "WAV", lossless: true)
        #expect(FormatMark.playing(song, source: source("Dolby E"))?.family != .notDecoded)
    }

    @Test("While it plays, the mark follows the engine; MQA and Auro-3D, which only the track can tell, keep theirs")
    func otherFormats() throws {
        let flac = row("/m/a.flac", codec: "FLAC", lossless: true)
        #expect(FormatMark.playing(flac, source: source("FLAC", .pcm, bits: 24, rate: 96_000))?.text == "HI-RES LOSSLESS")
        let mqa = row("/m/b.flac", codec: "FLAC", lossless: true, tags: ["MQAENCODER": "x"])
        #expect(FormatMark.playing(mqa, source: source("FLAC", .pcm, bits: 24))?.brand == "MQA")
        var auro = row("/m/Concerto (Auro-3D)/01.flac", codec: "FLAC", lossless: true); auro.channels = 6
        #expect(FormatMark.playing(auro, source: source("FLAC", .pcm, bits: 24))?.brand == "AURO-3D")
        let atmos = row("/m/c.m4a", codec: "Dolby Atmos")
        #expect(FormatMark.playing(atmos, source: source("Dolby Atmos")) == atmos.formatMark)
    }

    // MARK: The upgrade

    @Test("The upgrade marks every Dolby AC-4 row stale, including those 1.4.8 read; nothing else")
    func migration() throws {
        let queue = try DatabaseQueue(configuration: LibraryDatabase.queueConfiguration())
        try LibraryDatabase.migrator.migrate(queue, upTo: "v29-every-genre")
        try queue.write { db in
            try db.addReaderColumns()
            try db.execute(sql: "INSERT INTO source (path, mode, addedAt) VALUES ('/Share', 'reference', '2025-01-01 00:00:00.000')")
            for (path, codec) in [("/Share/fragmented.m4a", "Dolby AC-4"), ("/Share/mpegh.mp4", "MPEG-H 3D Audio"),
                                  ("/Share/a.flac", "FLAC"), ("/Share/decoded.m4a", DolbyAC4.channelCodec)] {
                var t = row(path, codec: codec); t.sourceId = 1
                try t.insert(db)
            }
        }
        try LibraryDatabase.migrator.migrate(queue)
        let stale = try queue.read { try String.fetchAll($0, sql: "SELECT filePath FROM track JOIN metadataRefresh ON id = trackId WHERE inventory") }
        #expect(Set(stale) == ["/Share/fragmented.m4a", "/Share/decoded.m4a"])
    }

    // MARK: Correcting the rows

    private func library() async throws -> (dir: URL, db: LibraryDatabase, scanner: LibraryScanner, source: LibrarySource) {
        let dir = try tempDir()
        let db = try LibraryDatabase.inMemory()
        let scanner = LibraryScanner(database: db, artwork: ArtworkStore(directory: dir.appendingPathComponent(".art")))
        await scanner.setSkipsNonMusic(false)   // the fixtures are short clips
        return (dir, db, scanner, try db.addSource(LibrarySource(path: dir.path, mode: .reference)))
    }

    /// Makes the row at `path` what an older version left: named `codec`, lossy, and marked stale by the upgrade.
    private func makeStale(_ db: LibraryDatabase, _ path: String, codec: String = "Dolby AC-4") async throws {
        try await db.writer.write { db in
            try db.execute(sql: "UPDATE track SET codec = ?, isLossless = 0, bitDepth = NULL, modifiedAt = '1970-01-01 00:00:00.000' WHERE filePath = ?",
                           arguments: [codec, path])
        }
    }

    private func stored(_ db: LibraryDatabase, _ path: String) throws -> Track? {
        try db.allTracks().first { $0.filePath == path }
    }

    private static let staleDate = Date(timeIntervalSince1970: 0)

    @Test("Only the stale AC-4 rows are read again, keeping plays, rating, favorite, playlists and the date added")
    func correctsOnlyThoseRows() async throws {
        let (dir, db, scanner, source) = try await library()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ac4 = dir.appendingPathComponent("My Way.ac4"), flac = dir.appendingPathComponent("Other.flac")
        try FileManager.default.copyItem(at: ContainerLibraryTests.fixture("ajoc-move.ac4"), to: ac4)
        try FileManager.default.copyItem(at: ContainerLibraryTests.fixture("stereo24.flac"), to: flac)
        try await scanner.scan(source)
        let decoded = try #require(try stored(db, ac4.path))
        #expect(decoded.codec == DolbyAC4.objectCodec, "what this version reads")
        let id = try #require(decoded.id), addedAt = decoded.addedAt

        // As an older version left it, with what the listener made of it since.
        try await makeStale(db, ac4.path)
        try await db.writer.write { db in
            try db.execute(sql: "UPDATE track SET modifiedAt = '1970-01-01 00:00:00.000' WHERE filePath = ?", arguments: [flac.path])
        }
        try db.markPlayed(id); try db.markPlayed(id)
        try db.setRating(4, trackIDs: [id])
        try db.setFavorite(true, trackIDs: [id])
        let playlist = try db.createPlaylist(name: "Evening")
        try db.append(trackIDs: [id], to: try #require(playlist.id))
        // A song that is gone, and one that is MPEG-H: neither is read, and neither changes.
        try await db.writer.write { db in
            for (path, codec) in [(dir.appendingPathComponent("Gone.m4a").path, "Dolby AC-4"), (dir.appendingPathComponent("Film.mp4").path, "MPEG-H 3D Audio")] {
                var t = row(path, codec: codec); t.sourceId = source.id; t.modifiedAt = Self.staleDate
                try t.insert(db)
            }
        }
        #expect(try stored(db, ac4.path)?.formatMark?.family == .notDecoded)

        #expect(try await scanner.recheckUndecoded() == 1)
        let fixed = try #require(try stored(db, ac4.path))
        #expect(fixed.id == id && fixed.codec == DolbyAC4.objectCodec && fixed.formatMark?.family == .dolby)
        #expect(fixed.modifiedAt != Self.staleDate, "read: the next scan leaves it alone")
        #expect(fixed.playCount == 2 && fixed.rating == 4 && abs(fixed.addedAt.timeIntervalSince(addedAt)) < 0.01)
        #expect(try db.favoriteTracks().map(\.id) == [id])
        #expect(try db.tracks(in: playlist).map(\.id) == [id])
        // The rest of the library waits for a scan; the missing file is left for another time, not marked missing.
        #expect(try stored(db, flac.path)?.modifiedAt == Self.staleDate)
        let gone = try #require(try stored(db, dir.appendingPathComponent("Gone.m4a").path))
        #expect(gone.modifiedAt == Self.staleDate && gone.codec == "Dolby AC-4" && !gone.isMissing)
        #expect(try stored(db, dir.appendingPathComponent("Film.mp4").path)?.modifiedAt == Self.staleDate)
        #expect(try await scanner.recheckUndecoded() == 0, "nothing more to read")
    }

    @Test("A file that still can't be decoded keeps its name, and is read once")
    func stillRefused() async throws {
        let (dir, db, scanner, source) = try await library()
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("Concert - 01 Opening.ac4")
        try Data([0xAC, 0x41, 0, 0x10, 9, 9, 9, 9]).write(to: raw)
        try await scanner.scan(source)
        try await makeStale(db, raw.path)
        #expect(try await scanner.recheckUndecoded() == 1)
        let row = try #require(try stored(db, raw.path))
        #expect(row.codec == "Dolby AC-4" && row.formatMark?.family == .notDecoded && row.modifiedAt != Self.staleDate)
        #expect(try await scanner.recheckUndecoded() == 0)
    }

    @Test("Asked for one song (it just played), only that one is read")
    func oneSong() async throws {
        let (dir, db, scanner, source) = try await library()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appendingPathComponent("1.ac4"), second = dir.appendingPathComponent("2.ac4")
        for url in [first, second] { try FileManager.default.copyItem(at: ContainerLibraryTests.fixture("ajoc-move.ac4"), to: url) }
        try await scanner.scan(source)
        for url in [first, second] { try await makeStale(db, url.path) }
        let id = try #require(try stored(db, first.path)?.id)
        #expect(try await scanner.recheckUndecoded(only: [id]) == 1)
        #expect(try stored(db, first.path)?.codec == DolbyAC4.objectCodec)
        #expect(try stored(db, second.path)?.codec == "Dolby AC-4")
    }

    @Test("A share that doesn't answer stops the pass and leaves the rows for another time")
    func shareNotAnswering() async throws {
        let (dir, db, scanner, source) = try await library()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ac4 = dir.appendingPathComponent("My Way.ac4")
        try FileManager.default.copyItem(at: ContainerLibraryTests.fixture("ajoc-move.ac4"), to: ac4)
        try await scanner.scan(source)
        try await makeStale(db, ac4.path)
        await scanner.setTimeouts(response: 0.3, stall: 20)
        await scanner.setReadHook { _ in Thread.sleep(forTimeInterval: 1.5) }
        #expect(try await scanner.recheckUndecoded() == 0)
        #expect(try stored(db, ac4.path)?.modifiedAt == Self.staleDate)
        await scanner.setReadHook { _ in }
        #expect(try await scanner.recheckUndecoded() == 1)
    }

    /// The real files from the bug report's kind, when a folder of them is given: each stale row corrects itself.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VESPERTINE_AC4_DIR"] != nil))
    func realFiles() async throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VESPERTINE_AC4_DIR"]!)
        let db = try LibraryDatabase.inMemory(), art = try tempDir()
        defer { try? FileManager.default.removeItem(at: art) }
        let scanner = LibraryScanner(database: db, artwork: ArtworkStore(directory: art))
        await scanner.setSkipsNonMusic(false)
        let source = try db.addSource(LibrarySource(path: root.path, mode: .reference))
        try await scanner.scan(source)
        // The upgrade marks a file's own row; its other versions come with it.
        let read = try db.allTracks().filter { $0.codec.hasPrefix("Dolby AC-4") && $0.location == $0.filePath }
        let decoded = read.filter { DolbyAC4.decoded($0.codec) }
        for t in read { try await makeStale(db, t.filePath) }
        #expect(try await scanner.recheckUndecoded() == read.count)
        let after = try db.allTracks().filter { $0.codec.hasPrefix("Dolby AC-4") && $0.location == $0.filePath }
        #expect(Set(after.filter { DolbyAC4.decoded($0.codec) }.map(\.filePath)) == Set(decoded.map(\.filePath)))
        #expect(after.allSatisfy { $0.modifiedAt != Self.staleDate })
        print("AC-4 rows: \(read.count), decoded: \(decoded.count), still refused: \(read.count - decoded.count)")
    }
}
