// Vespertine: tests that the sidebar's Songs counts what the Songs page lists.
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFAudio
import Foundation
import Testing
import VespertineLibrary
@testable import Vespertine

@Suite("Songs count", .serialized) @MainActor
struct SongCountTests {
    /// An album in three copies (a download, a vinyl transfer, a 5.1 mix: two songs each) and one more song on its own.
    /// The Songs page lists three songs while versions are combined (the default), seven files otherwise; the sidebar's
    /// Songs says the same.
    @Test("The sidebar counts a song in several copies once, as the Songs page lists it")
    func sidebarCountsThePagesRows() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-song-count-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { removeScratch(root) }
        let url = root.appendingPathComponent("sample.wav")
        do {
            let f = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48000.0, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16])
            let b = try #require(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 480))
            b.frameLength = 480
            for c in 0..<2 { for i in 0..<480 { b.floatChannelData![c][i] = 0 } }
            try f.write(from: b)
        }
        let original = try MetadataReader.read(url: url, artwork: nil)
        try FileManager.default.removeItem(at: url)
        func track(_ folder: String, _ n: Int, _ title: String, album: String = "Night Ferry", channels: Int = 2) -> Track {
            var t = original
            t.id = nil; t.title = title; t.trackNumber = n; t.discNumber = 1; t.album = album; t.albumArtist = "The Lanterns"
            t.location = "/nowhere/The Lanterns/\(folder)/\(n).flac"; t.filePath = t.location; t.channels = channels
            t.duration = 200 + Double(n)
            return t
        }
        let library = try LibraryStore(dataDirectory: root.appendingPathComponent("database"), automaticScanning: { false })
        let rows = [track("Night Ferry (2002)", 1, "Harbour Lights"),
                    track("Night Ferry (2002)", 2, "Ninth Street"),
                    track("Night Ferry (2002) [Vinyl Transfer 24-96]", 1, "Harbour Lights"),
                    track("Night Ferry (2002) [Vinyl Transfer 24-96]", 2, "Ninth Street"),
                    track("Night Ferry (2002) [5.1 Mix]", 1, "Harbour Lights (5.1 mix)", channels: 6),
                    track("Night Ferry (2002) [5.1 Mix]", 2, "Ninth Street (5.1 mix)", channels: 6),
                    track("Lantern Songs", 1, "Low Tide", album: "Lantern Songs")]
        _ = try await library.database.writer.write { db in try rows.map { t -> Track in var t = t; try t.insert(db); return t } }
        func pageRows() -> Int {
            let tracks = library.allTracks()
            return library.combinesVersions ? library.songs(listing: tracks).count : tracks.count
        }
        func settled() async throws {
            for _ in 0..<200 where !(library.copyCountsReady && library.libraryStats.tracks == 7 && library.songCount == pageRows()) {
                try await Task.sleep(for: .milliseconds(50))
            }
        }

        try await settled()
        #expect(library.libraryStats.tracks == 7, "seven files")
        #expect(pageRows() == 3, "the Songs page lists each song once")
        #expect(library.songCount == 3, "and the sidebar counts the same")

        library.combinesVersions = false
        try await settled()
        #expect(pageRows() == 7, "versions not combined: every file is a row")
        #expect(library.songCount == 7)
    }
}
