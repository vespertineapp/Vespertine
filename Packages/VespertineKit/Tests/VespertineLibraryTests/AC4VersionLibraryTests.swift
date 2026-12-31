//
// Vespertine: an AC-4 stream with several presentations in the library. Each presentation is a version, the one that plays when
// none is picked keeps the file's own location, so a library made before versions were listed keeps its playlists, ratings and
// plays on the same track. The stream is generated: the A-JOC fixture with its one presentation listed twice in every TOC.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB
import Testing
@testable import VespertineAudio
@testable import VespertineLibrary

@Suite("AC-4 presentations as versions in the library", .serialized)
struct AC4VersionLibraryTests {
    static let fixture = ContainerLibraryTests.fixture("ajoc-move.ac4")

    private func library(_ files: [(bytes: [UInt8], as: String)]) async throws -> (dir: URL, db: LibraryDatabase, scanner: LibraryScanner, source: LibrarySource) {
        let dir = try tempDir()
        for file in files { try Data(file.bytes).write(to: dir.appendingPathComponent(file.as)) }
        let db = try LibraryDatabase.inMemory()
        let scanner = LibraryScanner(database: db, artwork: ArtworkStore(directory: dir.appendingPathComponent(".art")))
        await scanner.setSkipsNonMusic(false)   // the fixture is under a second long
        return (dir, db, scanner, try db.addSource(LibrarySource(path: dir.path, mode: .reference)))
    }

    @Test("The generated stream lists two presentations, and each plays")
    func generated() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Two.ac4")
        try Data(try AC4TwoPresentations.make(from: [UInt8](Data(contentsOf: Self.fixture)))).write(to: url)
        #expect(AC4Decoder.presentations(url: url).map(\.index) == [0, 1])
        let streams = SourceInspector.ac4PresentationStreams(in: url)
        #expect(streams.map(\.index) == [AC4Presentations.stream(pid: nil, presentation: 0), AC4Presentations.stream(pid: nil, presentation: 1)])
        #expect(streams.map(\.isDefault) == [true, false])
        for presentation in [nil, 0, 1] {
            let decoder = AC4Decoder(url: url, presentation: presentation)
            try decoder.open()
            #expect(decoder.length > 0 && decoder.playing == presentation ?? 0)
            try decoder.close()
        }
    }

    @Test("A fresh scan lists each presentation; the default keeps the file's location; one presentation is one track")
    func freshScan() async throws {
        let one = [UInt8](try Data(contentsOf: Self.fixture))
        let two = try AC4TwoPresentations.make(from: one)
        let (dir, db, scanner, source) = try await library([(two, "Film.ac4"), (one, "Single.ac4")])
        defer { try? FileManager.default.removeItem(at: dir) }
        let summary = try await scanner.scan(source)
        #expect(summary.failed.isEmpty && summary.added == 3)
        let film = dir.appendingPathComponent("Film.ac4").resolvingSymlinksInPath().path
        let single = dir.appendingPathComponent("Single.ac4").resolvingSymlinksInPath().path
        let locations = Set(try db.allTracks().map(\.location))
        #expect(locations == [film, AudioStreamRef.location(path: film, index: AC4Presentations.stream(pid: nil, presentation: 1)), single])
        let again = try await scanner.scan(source)
        #expect(again.added == 0 && again.updated == 0 && again.missing == 0)
    }

    @Test("A library made before keeps the track, its rating, plays and playlist; the other presentation is added beside it")
    func libraryMadeBefore() async throws {
        let one = [UInt8](try Data(contentsOf: Self.fixture))
        let two = try AC4TwoPresentations.make(from: one)
        let (dir, db, scanner, source) = try await library([(two, "Film.ac4")])
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Film.ac4").resolvingSymlinksInPath()
        // What a scan before versions were listed stored: the file as one track at its own location.
        let before = try MetadataReader.read(url: url, artwork: nil)
        #expect(before.location == url.path)
        _ = try await LibraryScanner.upsert([before], sourceID: try #require(source.id), database: db)
        let old = try #require(try db.allTracks().first)
        try db.setRating(4, trackIDs: [try #require(old.id)])
        try db.markPlayed(try #require(old.id), at: Date(timeIntervalSince1970: 1_700_000_000))
        let playlist = try db.createPlaylist(name: "Films")
        try db.append(trackIDs: [try #require(old.id)], to: try #require(playlist.id))

        // Unchanged: nothing is read again, and nothing changes.
        let unchanged = try await scanner.scan(source)
        #expect(unchanged.added == 0 && unchanged.updated == 0 && unchanged.missing == 0)
        // Read again (the file was touched, or the library asked for it): the default stays the same track.
        try await db.writer.write { try $0.execute(sql: "UPDATE track SET modifiedAt = '1970-01-01 00:00:00.000'") }
        let reread = try await scanner.scan(source)
        #expect(reread.failed.isEmpty && reread.missing == 0 && reread.added == 1 && reread.updated == 1)
        let tracks = try db.allTracks()
        #expect(tracks.count == 2)
        let kept = try #require(tracks.first { $0.id == old.id })
        #expect(kept.location == url.path && kept.audioStream == nil)
        #expect(kept.rating == 4 && kept.playCount == 1 && !kept.isMissing)
        #expect(try db.tracks(in: playlist).map(\.id) == [old.id])
        let added = try #require(tracks.first { $0.id != old.id })
        #expect(added.audioStream == AC4Presentations.stream(pid: nil, presentation: 1) && added.rating == nil && added.playCount == 0)
        // The track at the file's location plays what it played before: the first presentation.
        let plain = AC4Decoder(url: url)
        try plain.open()
        #expect(plain.playing == AC4Presentations.presentation(forStream: try #require(SourceInspector.ac4PresentationStreams(in: url).first { $0.isDefault }).index))
        try plain.close()
        let again = try await scanner.scan(source)
        #expect(again.added == 0 && again.updated == 0 && again.missing == 0)
    }

    @Test("The re-read after an upgrade lists the other presentation too, without a scan", arguments: ["Dolby AC-4", DolbyAC4.objectCodec])
    func recheck(codec: String) async throws {
        let two = try AC4TwoPresentations.make(from: [UInt8](Data(contentsOf: Self.fixture)))
        let (dir, db, scanner, source) = try await library([(two, "Film.ac4")])
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Film.ac4").resolvingSymlinksInPath()
        var before = try MetadataReader.read(url: url, artwork: nil)
        before.codec = codec
        _ = try await LibraryScanner.upsert([before], sourceID: try #require(source.id), database: db)
        let old = try #require(try db.allTracks().first?.id)
        try db.setRating(4, trackIDs: [old])
        try await db.writer.write { try $0.execute(sql: "UPDATE track SET modifiedAt = '1970-01-01 00:00:00.000'") }
        #expect(try await scanner.recheckUndecoded() == 1)
        let tracks = try db.allTracks()
        #expect(tracks.map(\.codec) == [DolbyAC4.objectCodec, DolbyAC4.objectCodec])
        let kept = try #require(tracks.first { $0.id == old })
        #expect(kept.rating == 4)
        #expect(kept.location == url.path)
        let added = try #require(tracks.first { $0.id != old })
        let second: Int? = AC4Presentations.stream(pid: nil, presentation: 1)
        #expect(added.audioStream == second)
        #expect(try await scanner.recheckUndecoded() == 0)
        let after = try await scanner.scan(source)
        #expect(after.added == 0 && after.updated == 0 && after.missing == 0)
    }
}

/// Writes an AC-4 stream whose every TOC lists its one presentation twice (ETSI TS 103 190-2 6.2.1): the copy gets another
/// presentation_id, sized so the TOC grows by whole bytes and the substreams after it stay where their sizes say. Only the
/// fields the A-JOC fixture uses are read; anything else is refused.
enum AC4TwoPresentations {
    struct Unsupported: Error { let what: String }

    private struct Reader {
        let b: [UInt8]
        var pos: Int
        mutating func u(_ n: Int) throws -> Int {
            var v = 0
            for _ in 0..<n {
                guard pos / 8 < b.count else { throw Unsupported(what: "short TOC") }
                v = v << 1 | Int(b[pos / 8] >> (7 - pos % 8)) & 1
                pos += 1
            }
            return v
        }
        mutating func variableBits(_ n: Int) throws {
            while true { _ = try u(n); if try u(1) == 0 { return } }
        }
    }

    static func make(from raw: [UInt8]) throws -> [UInt8] {
        var out: [UInt8] = []
        var i = 0
        while i + 4 <= raw.count {
            guard raw[i] == 0xAC, raw[i + 1] == 0x40 else { throw Unsupported(what: "sync or CRC frame") }
            let size = Int(raw[i + 2]) << 8 | Int(raw[i + 3])
            guard size != 0xFFFF, i + 4 + size <= raw.count else { throw Unsupported(what: "frame size") }
            out += try frame(Array(raw[i..<(i + 4 + size)]))
            i += 4 + size
        }
        return out
    }

    private static func frame(_ f: [UInt8]) throws -> [UInt8] {
        var r = Reader(b: f, pos: 32)
        guard try r.u(2) == 2 else { throw Unsupported(what: "bitstream version") }
        _ = try r.u(10)
        if try r.u(1) == 1, try r.u(3) > 0 { _ = try r.u(2) }
        _ = try r.u(1)
        let rate = try r.u(4)
        guard ![0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12].contains(rate) else { throw Unsupported(what: "frame rate fields") }
        _ = try r.u(1)
        let singlePresentation = r.pos
        guard try r.u(1) == 1, try r.u(1) == 0, try r.u(1) == 0 else { throw Unsupported(what: "presentations, payload base or programme id") }
        // ac4_presentation_v1_info: one substream group, presentation_version 1, md_compat, the presentation_id, EMDF info,
        // no filter, the group index, then the flags and the presentation substream info.
        let start = r.pos
        guard try r.u(1) == 1, try r.u(1) == 1, try r.u(1) == 0 else { throw Unsupported(what: "presentation config") }
        _ = try r.u(3)
        let idAt = r.pos
        if try r.u(1) == 1 { try r.variableBits(2) }
        let idEnd = r.pos
        guard try r.u(2) != 3, try r.u(3) != 7, try r.u(1) == 0 else { throw Unsupported(what: "EMDF info") }
        let primary = try r.u(2), secondary = try r.u(2)
        let primaryBytes: Int = primary > 0 ? 1 << (2 * (primary - 1)) : 0
        let secondaryBytes: Int = secondary > 0 ? 1 << (2 * (secondary - 1)) : 0
        _ = try r.u(8 * (primaryBytes + secondaryBytes))
        guard try r.u(1) == 0, try r.u(3) != 7 else { throw Unsupported(what: "filter or group index") }
        _ = try r.u(1)
        guard try r.u(1) == 0 else { throw Unsupported(what: "EMDF substreams") }
        _ = try r.u(2)
        if try r.u(2) == 3 { try r.variableBits(2) }
        let end = r.pos

        // Plain loops with the types written out: the older compiler on CI gave up on the one-line versions.
        var bits: [Int] = []
        bits.reserveCapacity(f.count * 8)
        for byte in f {
            for shift in stride(from: 7, through: 0, by: -1) { bits.append(Int(byte >> UInt8(shift)) & 1) }
        }
        var copy = Array(bits[start..<end])
        let oldID = idEnd - idAt
        // b_single_presentation 0, b_more_presentations 1, variable_bits(2) 0 and no more: two presentations, 4 bits more.
        let grown: Int = 4 + copy.count - oldID + 1
        guard let chunks = (1...8).first(where: { (n: Int) -> Bool in (grown + 3 * n) % 8 == 0 }) else { throw Unsupported(what: "padding") }
        var id = [1]
        for c in 0..<chunks { id += [0, 1, c < chunks - 1 ? 1 : 0] }
        copy.replaceSubrange((idAt - start)..<(idEnd - start), with: id)
        bits.replaceSubrange(end..<end, with: copy)
        bits.replaceSubrange(singlePresentation..<(singlePresentation + 1), with: [0, 1, 0, 0, 0])
        var body = [UInt8](repeating: 0, count: bits.count / 8)
        for (i, bit) in bits.enumerated() where bit == 1 { body[i / 8] |= UInt8(0x80) >> UInt8(i % 8) }
        let size = body.count - 4
        guard size < 0xFFFF else { throw Unsupported(what: "frame size") }
        body[2] = UInt8(size >> 8); body[3] = UInt8(size & 0xFF)
        return body
    }
}
