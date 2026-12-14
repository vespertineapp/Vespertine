//
// Vespertine: a CUE sheet with one FILE per album side (#576) splits each side's file into its tracks.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB
import Testing
@testable import VespertineLibrary

@Suite("CUE sheet with several FILE entries (#576)")
struct MultiFileCueTests {
    /// The sheet attached to #576, byte for byte (an album of two sides, one DSF file per side).
    static let finalCut = """
    REM GENRE Prog Rock
    REM DATE 1983
    REM COMMENT Reel-To-Reel, 15 ips (StigLarsson/snakevic)
    PERFORMER "Pink Floyd"
    TITLE "The Final Cut"
    FILE "A. The Final Cut.dsf" WAVE
      TRACK 01 AUDIO
        TITLE "The Post War Dream"
        INDEX 01 00:00:00
      TRACK 02 AUDIO
        TITLE "Your Possible Pasts"
        INDEX 01 03:02:11
      TRACK 03 AUDIO
        TITLE "One Of The Few"
        INDEX 01 07:30:10
      TRACK 04 AUDIO
        TITLE "The Hero's Return"
        INDEX 01 11:53:51
      TRACK 05 AUDIO
        TITLE "The Gunners Dream"
        INDEX 01 14:51:36
      TRACK 06 AUDIO
        TITLE "Paranoid Eyes"
        INDEX 01 19:56:56
    FILE "B. The Final Cut.dsf" WAVE
      TRACK 07 AUDIO
        TITLE "Get Your Filthy Hands Off My Desert"
        INDEX 01 00:00:00
      TRACK 08 AUDIO
        TITLE "The Fletcher Memorial Home"
        INDEX 01 01:15:70
      TRACK 09 AUDIO
        TITLE "Southampton Dock"
        INDEX 01 05:27:54
      TRACK 10 AUDIO
        TITLE "The Final Cut"
        INDEX 01 07:38:68
      TRACK 11 AUDIO
        TITLE "Not Now John"
        INDEX 01 12:22:62
      TRACK 12 AUDIO
        TITLE "Two Suns In The Sunset"
        INDEX 01 17:21:67

    """

    /// A silent mono 16-bit WAV of `seconds`, sparse on disk.
    private func silentWAV(_ url: URL, rate: Int = 8000, seconds: Int) throws {
        let bytes = rate * 2 * seconds
        func le(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(v >> (8 * $0) & 0xFF) } }
        let header = Array("RIFF".utf8) + le(36 + bytes, 4) + Array("WAVEfmt ".utf8) + le(16, 4) + le(1, 2) + le(1, 2)
            + le(rate, 4) + le(rate * 2, 4) + le(2, 2) + le(16, 2) + Array("data".utf8) + le(bytes, 4)
        FileManager.default.createFile(atPath: url.path, contents: Data(header))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(header.count + bytes))
        try handle.close()
    }

    @Test("The parser reads both FILE entries with their own tracks")
    func parses() {
        let sheet = CueSheet.parse(Self.finalCut)
        #expect(sheet.title == "The Final Cut" && sheet.performer == "Pink Floyd" && sheet.date == "1983")
        #expect(sheet.files.map(\.name) == ["A. The Final Cut.dsf", "B. The Final Cut.dsf"])
        #expect(sheet.files.map { $0.tracks.map(\.number) } == [Array(1...6), Array(7...12)])
        #expect(sheet.files[1].tracks[1].startCDFrames == (1 * 60 + 15) * 75 + 70)
    }

    @Test("Each side's file is mapped to its own tracks")
    func mapsEachFile() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        for side in ["A", "B"] { FileManager.default.createFile(atPath: dir.appendingPathComponent("\(side). The Final Cut.dsf").path, contents: Data([0])) }
        try Self.finalCut.write(to: dir.appendingPathComponent("The Final Cut.cue"), atomically: true, encoding: .utf8)
        let map = LibraryScanner.cueSheets(LibraryScanner.enumerate(dir).cue)
        let a = try #require(map[dir.appendingPathComponent("A. The Final Cut.dsf").resolvingSymlinksInPath().path])
        let b = try #require(map[dir.appendingPathComponent("B. The Final Cut.dsf").resolvingSymlinksInPath().path])
        #expect(a.tracks.map(\.number) == Array(1...6))
        #expect(b.tracks.map(\.number) == Array(7...12))
    }

    @Test("Scanning lists all twelve tracks as one album, numbered across the sides")
    func scanSplitsBothSides() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let album = dir.appendingPathComponent("The Final Cut")
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        // The sheet names .dsf files; the audio beside it was converted to WAV (the extension fallback finds it).
        try silentWAV(album.appendingPathComponent("A. The Final Cut.wav"), seconds: 21 * 60)
        try silentWAV(album.appendingPathComponent("B. The Final Cut.wav"), seconds: 19 * 60)
        try Self.finalCut.write(to: album.appendingPathComponent("The Final Cut.cue"), atomically: true, encoding: .utf8)
        // Cover art and a log beside the audio are not songs.
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: album.appendingPathComponent("cover.jpg"))
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: album.appendingPathComponent("back.png"))
        try "log".write(to: album.appendingPathComponent("rip.log"), atomically: true, encoding: .utf8)

        let db = try LibraryDatabase.inMemory()
        let scanner = LibraryScanner(database: db, artwork: ArtworkStore(directory: dir.appendingPathComponent(".art")))
        await scanner.setSkipsNonMusic(false)
        let source = try db.addSource(LibrarySource(path: dir.path, mode: .reference))
        _ = try await scanner.scan(source)

        let tracks = try db.allTracks().sorted { ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }
        #expect(tracks.count == 12)
        #expect(tracks.map { $0.trackNumber ?? 0 } == Array(1...12))
        #expect(tracks.first?.title == "The Post War Dream" && tracks.last?.title == "Two Suns In The Sunset")
        #expect(Set(tracks.map(\.album)) == ["The Final Cut"] && Set(tracks.map(\.albumArtist)) == ["Pink Floyd"])
        #expect(tracks.allSatisfy { $0.trackTotal == 12 })
        #expect(tracks[6].cueStartFrame == 0)
        #expect(abs(tracks[5].duration - (21 * 60 - Double(19 * 60 + 56) - 56.0 / 75)) < 0.05)
        #expect(try db.albums().filter { $0.title == "The Final Cut" }.map(\.trackCount) == [12])
        // Nothing but songs: no image or log file became a library item.
        #expect(tracks.allSatisfy { !["jpg", "png", "log"].contains(URL(fileURLWithPath: $0.filePath).pathExtension) })
    }

    @Test("A sheet of one-track files per FILE is left to the files' own tags")
    func oneTrackPerFileUntouched() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        for n in 1...2 { FileManager.default.createFile(atPath: dir.appendingPathComponent("0\(n).flac").path, contents: Data([0])) }
        try """
        FILE "01.flac" WAVE
          TRACK 01 AUDIO
            INDEX 01 00:00:00
        FILE "02.flac" WAVE
          TRACK 02 AUDIO
            INDEX 01 00:00:00
        """.write(to: dir.appendingPathComponent("a.cue"), atomically: true, encoding: .utf8)
        #expect(LibraryScanner.cueSheets(LibraryScanner.enumerate(dir).cue).isEmpty)
    }
}
