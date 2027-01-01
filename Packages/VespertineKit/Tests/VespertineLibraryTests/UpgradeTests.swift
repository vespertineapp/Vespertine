// Vespertine: a library upgraded from 1.4.8.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import Testing
@testable import VespertineLibrary

extension Database {
    /// Tests that use today's Track to seed an older schema need its optional columns.
    func addReaderColumns() throws {
        try execute(sql: "ALTER TABLE track ADD COLUMN genreAlias TEXT")
        try execute(sql: "ALTER TABLE track ADD COLUMN ratingScale INTEGER")
    }
}

@Suite struct UpgradeTests {
    @Test("The rollback copy includes committed WAL rows and stays at v28")
    func rollback() throws {
        let dir = try tempDir()
        defer { LibraryDatabase.closeAll(under: dir); try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Library.sqlite")
        let old = try DatabasePool(path: url.path)
        try LibraryDatabase.migrator.migrate(old, upTo: "v28-ac4-and-dvd-audio")
        try old.write { db in
            try db.execute(sql: "INSERT INTO playlist (name, createdAt) VALUES ('Old', datetime('now'))")
        }
        let library = try LibraryDatabase(url: url)
        _ = try library.createPlaylist(name: "New")
        library.close()
        try old.close()
        try LibraryDatabase(url: url).close()
        let copies = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("Library.before") }
        #expect(copies == ["Library.before-1.5.sqlite"])
        let backup = try DatabaseQueue(path: dir.appendingPathComponent("Library.before-1.5.sqlite").path)
        try backup.read { db in
            let applied = try LibraryDatabase.migrator.appliedIdentifiers(db)
            #expect(applied.contains("v28-ac4-and-dvd-audio"))
            #expect(!applied.contains("v29-every-genre"))
            #expect(try String.fetchAll(db, sql: "SELECT name FROM playlist WHERE name IN ('Old', 'New')") == ["Old"])
        }
        try backup.close()
    }

    @Test("A genre refresh keeps the offline key and transition profile", arguments: [false, true])
    func dates(privateBuild: Bool) throws {
        let queue = try DatabaseQueue(configuration: LibraryDatabase.queueConfiguration())
        try LibraryDatabase.migrator.migrate(queue, upTo: privateBuild ? "v30-ac4-recheck" : "v28-ac4-and-dvd-audio")
        let track = try queue.write { db in
            try db.addReaderColumns()
            var t = Track.stub(path: "/Share/song.flac")
            t.genre = "Folk"
            try t.insert(db)
            try db.execute(sql: "INSERT INTO transitionProfile VALUES (?, ?, ?, 2, X'01')",
                           arguments: [t.id, t.fileSize, t.modifiedAt])
            if privateBuild { try db.execute(sql: "DROP TABLE metadataRefresh; UPDATE track SET modifiedAt = '1970-01-01 00:00:00.000'") }
            return t
        }
        try LibraryDatabase.migrator.migrate(queue)
        try queue.read { db in
            let after = try #require(try Track.fetchOne(db, key: track.id))
            #expect(NetworkCache.key(for: after) == NetworkCache.key(for: track))
            #expect(try Int.fetchOne(db, sql: """
                SELECT count(*) FROM transitionProfile p JOIN track t ON p.trackId = t.id
                WHERE p.fileSize = t.fileSize AND p.modifiedAt = t.modifiedAt
                """) == 1)
        }
    }

    @Test("An edited offline file can recover its date from its own saved row", arguments: [true, false])
    func privateOverride(sameFile: Bool) throws {
        let queue = try DatabaseQueue(configuration: LibraryDatabase.queueConfiguration())
        try LibraryDatabase.migrator.migrate(queue, upTo: "v30-ac4-recheck")
        let original = try queue.write { db in
            try db.addReaderColumns()
            var track = Track.stub(path: "/Share/edited.flac")
            track.genre = "Jazz"
            try track.insert(db)
            var saved = track
            if !sameFile { saved.fileSize += 1 }
            try db.execute(sql: "INSERT INTO cueTagOverride (trackId, metadata) VALUES (?, ?)",
                           arguments: [track.id, try JSONEncoder().encode(saved)])
            try db.execute(sql: "DROP TABLE metadataRefresh; UPDATE track SET modifiedAt = '1970-01-01 00:00:00.000'")
            return track
        }
        try LibraryDatabase.migrator.migrate(queue)
        try queue.read { db in
            let after = try #require(try Track.fetchOne(db, key: original.id))
            #expect((NetworkCache.key(for: after) == NetworkCache.key(for: original)) == sameFile)
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM metadataRefresh") == 1)
        }
    }

    @Test("The upgrade queues every transport stream regardless of its old codec")
    func transport() throws {
        let db = try DatabaseQueue(configuration: LibraryDatabase.queueConfiguration())
        try LibraryDatabase.migrator.migrate(db, upTo: "v28-ac4-and-dvd-audio")
        try db.write { db in
            try db.addReaderColumns()
            for ext in ["ts", "M2TS", "mts", "m2t"] {
                var t = Track.stub(path: "/TV/show." + ext)
                t.codec = "Dolby Digital"
                try t.insert(db)
                t.id = nil
                t.location += "#audio-1"
                try t.insert(db)
            }
        }
        try LibraryDatabase.migrator.migrate(db)
        #expect(try db.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM metadataRefresh WHERE inventory") } == 8)
    }

    @Test("An incomplete inventory cannot drop a presentation or its playlist")
    func incompleteInventory() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("song.ac4")
        try Data([0xAC, 0x41, 0, 0x10, 9, 9, 9, 9]).write(to: url)
        let db = try LibraryDatabase.inMemory()
        let scanner = LibraryScanner(database: db, artwork: ArtworkStore(directory: dir.appendingPathComponent(".art")))
        await scanner.setSkipsNonMusic(false)
        let source = try db.addSource(LibrarySource(path: dir.path, mode: .reference))
        let id = try await db.writer.write { db in
            var t = Track.stub(path: url.path)
            t.sourceId = source.id
            t.location += "#audio-262144"
            t.channels = 6
            t.codec = "Dolby AC-4"
            try t.insert(db)
            return t.id!
        }
        let playlist = try db.createPlaylist(name: "Both")
        try db.append(trackIDs: [id], to: playlist.id!)
        for _ in 0..<2 {
            try await scanner.scan(source)
            #expect(try db.tracks(in: playlist).map(\.id) == [id])
        }
    }
}

extension UpgradeTests {
    private func legacy(_ url: URL) throws {
        let old = try DatabaseQueue(path: url.path)
        try LibraryDatabase.migrator.migrate(old, upTo: "v28-ac4-and-dvd-audio")
        try old.write { try $0.execute(sql: "INSERT INTO playlist (name, createdAt) VALUES ('Current', datetime('now'))") }
        try old.close()
    }

    @Test("A full disk or a migrated snapshot stops the upgrade before publication", arguments: [false, true])
    func failedSnapshot(_ migrated: Bool) throws {
        let dir = try tempDir()
        let fm = FileManager.default
        defer { LibraryDatabase.closeAll(under: dir); try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Library.sqlite")
        let backup = dir.appendingPathComponent("Library.before-1.5.sqlite")
        try legacy(url)
        try Data("previous".utf8).write(to: backup)
        let failure = #expect(throws: LibraryDatabase.SnapshotFailure.self) {
            try LibraryDatabase(url: url) { source, copy in
                if !migrated {
                    // Cap the destination, leaving the source and the disk alone.
                    try copy.writeWithoutTransaction { try $0.execute(sql: "PRAGMA max_page_count = 4") }
                }
                try source.backup(to: copy)
                if migrated { try LibraryDatabase.migrator.migrate(copy) }
            }.close()
        }
        if !migrated { #expect(failure?.reason == CocoaError(.fileWriteOutOfSpace).localizedDescription) }
        let db = try DatabaseQueue(path: url.path)
        let applied = try db.read { try LibraryDatabase.migrator.appliedIdentifiers($0) }
        try db.close()
        #expect(applied.contains("v28-ac4-and-dvd-audio") && !applied.contains("v29-every-genre"))
        #expect(!fm.fileExists(atPath: backup.path))
        let archived = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("Library.before-1.5.") }
        try #require(archived.count == 1)
        #expect(try Data(contentsOf: dir.appendingPathComponent(archived[0])) == Data("previous".utf8))
        try LibraryDatabase(url: url, allowUpgradeWithoutBackup: !migrated).close()
        #expect(fm.fileExists(atPath: backup.path) == migrated)
        let upgraded = try DatabaseQueue(path: url.path)
        #expect(try upgraded.read { try LibraryDatabase.migrator.hasCompletedMigrations($0) })
        try upgraded.close()
    }

    @Test("Concurrent opens publish a single current snapshot and clean abandoned copies")
    func concurrentUpgrade() throws {
        let dir = try tempDir()
        let fm = FileManager.default
        defer { LibraryDatabase.closeAll(under: dir); try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Library.sqlite")
        let backup = dir.appendingPathComponent("Library.before-1.5.sqlite")
        try legacy(url)
        try Data("old".utf8).write(to: backup)
        let abandoned = backup.appendingPathExtension(UUID().uuidString)
        for suffix in ["", "-journal", "-wal", "-shm", ".keep"] { try Data().write(to: URL(fileURLWithPath: abandoned.path + suffix)) }
        let group = DispatchGroup()
        for _ in 0..<6 {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                do { try LibraryDatabase(url: url).close() } catch { Issue.record(error) }
            }
        }
        try #require(group.wait(timeout: .now() + 15) == .success)
        let copies = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("Library.before-1.5.") }
        #expect(copies.count == 3)
        #expect(copies.contains(abandoned.lastPathComponent + ".keep"))
        let archived = try #require(copies.first { $0.hasSuffix(".sqlite") && $0 != backup.lastPathComponent })
        #expect(try Data(contentsOf: dir.appendingPathComponent(archived)) == Data("old".utf8))
        let current = try DatabaseQueue(path: backup.path)
        try current.read { db throws -> Void in
            #expect(try LibraryDatabase.migrator.appliedIdentifiers(db).contains("v29-every-genre") == false)
            #expect(try String.fetchOne(db, sql: "SELECT name FROM playlist WHERE name = 'Current'") == "Current")
        }
        try current.close()
    }
}
