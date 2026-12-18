//
// Vespertine: adding a genre to an album's files must not leave a second row for any of them (#589).
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import Foundation
import GRDB
import Testing
@testable import VespertineLibrary

@Suite("Tag edit leaves one row per file")
struct GenreEditDuplicateTests {
    private func writeSong(_ url: URL) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100.0, AVNumberOfChannelsKey: 2,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: true]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4410)!
        buf.frameLength = 4410
        for i in 0..<4410 { buf.floatChannelData![0][i] = Float(sin(Double(i) * 0.05)) * 0.2 }
        try file.write(from: buf)
    }

    @Test("Songs with accents in their file names (decomposed, as many rips and Finder copies have them) stay one row each")
    func accentedNames() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let album = dir.appendingPathComponent("The Roots of Chicha", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        let names = ["01 Sonido amaz\u{6F}\u{301}nico.aiff", "02 Cari\u{6E}\u{303}ito.aiff", "03 Sa\u{301}calo sa\u{301}calo.aiff", "04 Plain.aiff"]
        for name in names { try writeSong(album.appendingPathComponent(name)) }
        let db = try LibraryDatabase.inMemory()
        let scanner = LibraryScanner(database: db, artwork: ArtworkStore(directory: dir.appendingPathComponent(".art")))
        await scanner.setSkipsNonMusic(false)
        let source = try db.addSource(LibrarySource(path: dir.path, mode: .reference))
        try await scanner.scan(source)
        var tracks = try db.allTracks()
        #expect(tracks.count == 4)
        // The library holds the precomposed spelling of each path (as a share, an older version or an import may give it),
        // the folder holds the decomposed one.
        let original = tracks
        try await db.writer.write { db in
            for t in original {
                try db.execute(sql: "UPDATE track SET location = ?, filePath = ? WHERE id = ?",
                               arguments: [t.location.precomposedStringWithCanonicalMapping, t.filePath.precomposedStringWithCanonicalMapping, t.id])
            }
        }
        tracks = try db.allTracks()
        let writer = TagWriter(database: db, scanner: scanner, backupDirectory: dir.appendingPathComponent(".bak"))
        let result = try await writer.apply(TagEdit(fields: [.genre: "Cumbia"]), to: tracks)
        #expect(result.written == 4 && result.failures.isEmpty)
        let mid = try db.allTracks()
        #expect(mid.count == 4, "after the edit's own refresh: \(mid.map { ($0.id ?? 0, $0.location.unicodeScalars.filter { $0.value > 127 }.map(\.value), $0.isMissing) })")
        try await scanner.scan(source)
        let after = try db.allTracks()
        #expect(after.count == 4, "after a rescan: \(after.map(\.location))")
        #expect(after.allSatisfy { $0.genre == "Cumbia" })
        #expect(after.allSatisfy { !$0.isMissing })
    }

    @Test("Rows an earlier version left for one file under two spellings of its path become one, keeping the plays")
    func repairsExistingDuplicates() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let album = dir.appendingPathComponent("Chicha", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        for name in ["01 Cari\u{6E}\u{303}ito.aiff", "02 Plain.aiff"] { try writeSong(album.appendingPathComponent(name)) }
        let db = try LibraryDatabase.inMemory()
        let scanner = LibraryScanner(database: db, artwork: ArtworkStore(directory: dir.appendingPathComponent(".art")))
        await scanner.setSkipsNonMusic(false)
        let source = try db.addSource(LibrarySource(path: dir.path, mode: .reference))
        try await scanner.scan(source)
        let first = try #require(try db.allTracks().first { $0.location.contains("Plain") == false })
        // The old row, with its plays and the precomposed spelling; the scan's row is the newer one beside it.
        try await db.writer.write { db in
            try db.execute(sql: """
                INSERT INTO track (sourceId, location, filePath, fileSize, modifiedAt, addedAt, codec, isLossless, isDSD, sampleRate, channels,
                                   duration, title, playCount, isMissing)
                SELECT sourceId, ?, ?, fileSize, modifiedAt, addedAt, codec, isLossless, isDSD, sampleRate, channels, duration, title, 7, 0
                FROM track WHERE id = ?
                """, arguments: [first.location.precomposedStringWithCanonicalMapping, first.filePath.precomposedStringWithCanonicalMapping, first.id])
        }
        #expect(try db.allTracks().count == 3)
        try await scanner.scan(source)
        let after = try db.allTracks()
        #expect(after.count == 2, "\(after.map(\.location))")
        #expect(after.contains { $0.playCount == 7 }, "the kept row takes over the old row's plays")
    }
}
