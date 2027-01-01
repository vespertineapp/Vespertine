//
// Vespertine: files with no tags, in different folders, are different albums (#580), not one "Unknown Album" that
// every folder's songs fall into and the copies detection takes for copies of one album.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB
import Testing
@testable import VespertineLibrary

@Suite("Untagged files, one album per folder (#580)")
struct UntaggedAlbumsTests {
    private func untagged(_ path: String, title: String? = nil) -> Track {
        var t = Track.stub(path: path)
        t.title = title ?? (path as NSString).lastPathComponent
        return t
    }

    private func library(_ tracks: [Track]) throws -> LibraryDatabase {
        let db = try LibraryDatabase.inMemory()
        let source = try db.addSource(LibrarySource(path: "/m", mode: .reference))
        try db.writer.write { db in
            for var t in tracks { t.sourceId = source.id; try t.insert(db) }
        }
        return db
    }

    private let files = [
        "/m/Radio/Mix One/01.flac", "/m/Radio/Mix One/02.flac", "/m/Radio/Mix One/03.flac",
        "/m/Radio/Mix Two/01.flac", "/m/Radio/Mix Two/02.flac",
        "/m/Demos/01.flac",
    ]

    @Test("Untagged files in different folders are different albums, named for their folders")
    func onePerFolder() throws {
        let db = try library(files.map { untagged($0) })
        let albums = try db.albums()
        #expect(albums.count == 3)
        #expect(Set(albums.map(\.title)) == ["Mix One", "Mix Two", "Demos"])
        #expect(Set(albums.map(\.key)).count == 3)
        #expect(Set(albums.map(\.artist)) == ["Unknown Artist"])
        let one = try #require(albums.first { $0.title == "Mix One" })
        #expect(one.trackCount == 3)
        #expect(try db.tracks(albumKey: one.key).count == 3)
    }

    @Test("The key the database stores is the key Track computes, for tagged and untagged tracks alike")
    func keysAgree() throws {
        var tagged = untagged("/m/Radio/Mix One/04.flac")
        tagged.album = "Édith"; tagged.artist = "Piaf"
        var noAlbum = untagged("/m/Radio/Mix Two/04.flac")
        noAlbum.artist = "Someone"
        var compilation = untagged("/m/Radio/Mix Two/05.flac")
        compilation.compilation = true; compilation.albumArtist = Track.variousArtists
        let all = files.map { untagged($0) } + [tagged, noAlbum, compilation]
        let db = try library(all)
        for t in try db.allTracks() {
            let stored: String = try db.writer.read { try String.fetchOne($0, sql: "SELECT albumKey FROM track WHERE id = ?", arguments: [t.id]) ?? "" }
            #expect(stored == t.albumKey, "\(t.filePath)")
        }
        #expect(tagged.albumKey == "piaf\u{1F}Édith")
    }

    @Test("The database and Track name the same folder for odd paths: disc folders, the root, accents, digits")
    func oddPaths() throws {
        let paths = ["/x.flac", "/CD 1/x.flac", "/m/CD 1/x.flac", "/m/cd1/x.flac", "/m/Disc 12/x.flac", "/m/CD 1000/x.flac", "/m/CD/x.flac",
                     "/m/CD  3/x.flac", "/m/Digital Media 01/x.flac", "/m/Blu-ray 2/x.flac", "/m/DVD-Audio 1/x.flac", "/m/CD 1/CD 2/x.flac",
                     "/m/Album CD 1/x.flac", "/m/Édith Piaf/CD 2/x.flac", "/m/日本語/01.flac", "/m/Mix 5/x.flac", "/m/a b/c.d.flac", "/m/Side A/x.flac"]
        let db = try library(paths.map { untagged($0) })
        let tracks = try db.allTracks()
        #expect(tracks.count == paths.count)
        for t in tracks {
            let (key, folder): (String, String?) = try db.writer.read { db in
                let row = try #require(try Row.fetchOne(db, sql: "SELECT albumKey, untaggedFolder FROM track WHERE id = ?", arguments: [t.id]))
                return (row["albumKey"], row["untaggedFolder"])
            }
            #expect(key == t.albumKey, "\(t.filePath)")
            #expect(folder == t.untaggedFolder, "\(t.filePath)")
        }
        let byPath = Dictionary(uniqueKeysWithValues: tracks.map { ($0.filePath, $0.untaggedFolder) })
        #expect(byPath["/m/CD 1/x.flac"] == "/m")
        #expect(byPath["/m/Disc 12/x.flac"] == "/m")
        #expect(byPath["/m/CD 1000/x.flac"] == "/m/CD 1000")
        #expect(byPath["/m/Album CD 1/x.flac"] == "/m/Album CD 1")
        #expect(byPath["/m/Mix 5/x.flac"] == "/m/Mix 5")
        #expect(byPath["/x.flac"] == .some(nil))
        #expect(byPath["/m/Édith Piaf/CD 2/x.flac"] == "/m/Édith Piaf")
    }

    @Test("A tagged album keeps its key whatever folder it is in")
    func taggedAlbumsAreUnchanged() {
        var a = untagged("/m/x/1.flac"), b = untagged("/m/y/2.flac")
        a.album = "Kind of Blue"; a.albumArtist = "Miles Davis"
        b.album = "Kind of Blue"; b.albumArtist = "Miles Davis"
        #expect(a.albumKey == "miles davis\u{1F}kind of blue")
        #expect(a.albumKey == b.albumKey)
    }

    @Test("Disc folders of one untagged album are one album")
    func discFolders() throws {
        let db = try library(["/m/Set/CD 1/01.flac", "/m/Set/CD 1/02.flac", "/m/Set/CD 2/01.flac", "/m/Other/01.flac"].map { untagged($0) })
        let albums = try db.albums()
        #expect(albums.count == 2)
        let set = try #require(albums.first { $0.title == "Set" })
        #expect(set.trackCount == 3)
    }

    @Test("A track with an artist and no album is still one album per folder, for that artist")
    func artistWithoutAlbum() throws {
        var a = untagged("/m/One/1.flac"), b = untagged("/m/Two/1.flac"), c = untagged("/m/Two/2.flac")
        a.artist = "Same"; b.artist = "Same"; c.artist = "Same"
        let albums = try library([a, b, c]).albums()
        #expect(albums.count == 2)
        #expect(Set(albums.map(\.artist)) == ["Same"])
    }

    @Test("A CUE sheet with no album title keeps its tracks together and apart from other folders")
    func cueWithoutTitle() throws {
        func cue(_ file: String, _ n: Int) -> Track {
            var t = untagged(file)
            t.location = "\(file)#\(n)"; t.cueStartFrame = Int64(n * 1000); t.cueFrameLength = 1000
            return t
        }
        let db = try library([cue("/m/Rip A/disc.flac", 1), cue("/m/Rip A/disc.flac", 2), cue("/m/Rip B/disc.flac", 1)])
        let albums = try db.albums()
        #expect(albums.count == 2)
        #expect(albums.first { $0.title == "Rip A" }?.trackCount == 2)
    }

    @Test("Selecting a folder in Sources lists that folder's songs, not every untagged song in the library")
    func folderSelection() throws {
        let db = try library(files.map { untagged($0) })
        let entries = try db.writer.read { try db.folderEntries($0) }
        let source = try #require(entries.keys.first)
        let tree = FolderTree(root: "/m", entries: entries[source] ?? [])
        let keys = tree.albumKeys(under: "/m/Radio/Mix Two")
        #expect(keys.count == 1)
        let songs = try db.tracks(albumKeys: Array(keys))
        #expect(songs.map(\.filePath).sorted() == ["/m/Radio/Mix Two/01.flac", "/m/Radio/Mix Two/02.flac"])
        #expect(tree.albumKeys(under: "/m/Radio").count == 2)
    }

    @Test("Albums with no album tag are never copies of one another")
    func notCopies() {
        let a = untagged("/m/One/01.flac", title: "Song"), b = untagged("/m/Two/01.flac", title: "Song")
        // Even with their folders' songs filed together, untagged songs are not several copies of one album.
        #expect(LibraryCopies.partition([a, b]).count == 1)
        #expect(LibraryCopies.copyCounts(of: [a, b]).isEmpty)
        // The same two folders under one album tag are two copies, as before.
        var x = a, y = b
        x.album = "Album"; y.album = "Album"
        #expect(LibraryCopies.partition([x, y]).count == 2)
        #expect(LibraryCopies.copyCounts(of: [x, y]) == [x.albumKey: 2])
    }

    @Test("The library audit does not call untagged folders one merged album")
    func auditIgnoresUntagged() {
        var one = untagged("/m/One/01.flac", title: "Song"), two = untagged("/m/Two/01.flac", title: "Other")
        one.trackNumber = 1; two.trackNumber = 1
        // Forced into one album, as a library from before this fix has them.
        let findings = LibraryAudit.run([one, two])
        #expect(!findings.contains { $0.kind == .mergedEditions })
    }

    @Test("A library from before this fix opens with its untagged songs split by folder")
    func migrates() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("untagged-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            // A library as the last release left it: migrated as far as v26 only.
            let queue = try DatabaseQueue(path: url.path)
            try LibraryDatabase.migrator.migrate(queue, upTo: "v26-copy-links")
            try queue.write { db in
                try db.addReaderColumns()
                try db.execute(sql: "INSERT INTO source (path, mode, addedAt, isOnline, isWritable) VALUES ('/m', 'reference', datetime('now'), 1, 0)")
                for f in files { var t = untagged(f); try t.insert(db) }
                #expect(try Int.fetchOne(db, sql: "SELECT count(DISTINCT albumKey) FROM track") == 1)
            }
        }
        let reopened = try LibraryDatabase(url: url)
        #expect(try reopened.albums().count == 3)
    }
}
