// Vespertine: recheck the metadata an older reader missed.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import Testing
@testable import VespertineLibrary

@Suite struct RefreshAfterUpgradeTests {
    @Test("Recheck split transport streams, CUE files and library edits once")
    func reread() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["sheet", "explicit", "edited", "chosen"] {
            let url = dir.appendingPathComponent(name + ".flac")
            try FileManager.default.copyItem(at: ContainerLibraryTests.fixture("stereo24.flac"), to: url)
            try MultiValueGenreTests.setValues("GENRE", ["Folk", "Jazz"], of: url)
            if name == "sheet" || name == "explicit" {
                let genre = name == "explicit" ? "REM GENRE Soul\n" : ""
                try (genre + "FILE \"\(name).flac\" WAVE\n TRACK 01 AUDIO\n INDEX 01 00:00:00\n TRACK 02 AUDIO\n INDEX 01 00:00:30\n")
                    .write(to: dir.appendingPathComponent(name + ".cue"), atomically: true, encoding: .utf8)
            }
        }
        try FileManager.default.copyItem(at: ContainerLibraryTests.fixture("dolby-streams.ts"), to: dir.appendingPathComponent("tv.ts"))
        let queue = try DatabaseQueue(configuration: LibraryDatabase.queueConfiguration())
        try LibraryDatabase.migrator.migrate(queue, upTo: "v28-ac4-and-dvd-audio")
        try await queue.write { try $0.addReaderColumns() }
        let db = try LibraryDatabase(writer: queue, migrate: false)
        let scanner = LibraryScanner(database: db, artwork: ArtworkStore(directory: dir.appendingPathComponent(".art")))
        await scanner.setSkipsNonMusic(false)
        let source = try db.addSource(LibrarySource(path: dir.path, mode: .reference, remoteURL: "smb://example.invalid/music"))
        try await scanner.scan(source)
        try await db.writer.write { db in
            try db.execute(sql: "UPDATE track SET genre = 'Folk' WHERE filePath LIKE '%.flac' AND genre != 'Soul'")
        }
        let writer = TagWriter(database: db, scanner: scanner, backupDirectory: dir.appendingPathComponent(".bak"))
        let before = try db.allTracks()
        #expect(before.filter { $0.cueStartFrame != nil }.count == 4)
        let edited = try #require(before.first { $0.filePath.hasSuffix("edited.flac") })
        let chosen = try #require(before.first { $0.filePath.hasSuffix("chosen.flac") })
        _ = try await writer.apply(TagEdit(fields: [.title: "Mine"]), to: [edited])
        _ = try await writer.apply(TagEdit(fields: [.genre: "Pop"]), to: [chosen])
        try await db.writer.write { db in
            // The old writer kept only the two snapshots.
            for var entry in try TagHistoryEntry.fetchAll(db) {
                entry.previous["__fields"] = nil
                try entry.update(db)
            }
        }
        try LibraryDatabase.migrator.migrate(db.writer)
        let scan = try await scanner.scan(source)
        #expect(scan.updated == before.count)
        let after = try db.allTracks()
        #expect(after.first { $0.filePath.hasSuffix("sheet.flac") }?.genre == "Folk; Jazz")
        #expect(after.first { $0.filePath.hasSuffix("explicit.flac") }?.genre == "Soul")
        #expect(after.first { $0.id == edited.id }?.title == "Mine")
        #expect(after.first { $0.id == edited.id }?.genre == "Folk; Jazz")
        #expect(after.first { $0.id == chosen.id }?.genre == "Pop")
        #expect(try await scanner.scan(source).updated == 0)
    }
}
