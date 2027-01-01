// Vespertine: a library upgraded from 1.4.8.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import Testing
@testable import VespertineLibrary

@Suite struct UpgradeTests {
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
