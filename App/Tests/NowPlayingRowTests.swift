// Vespertine: the song list's "now playing" mark (issue #587). A row's cells are drawn by the table, which doesn't draw them
// again when the player moves to another song unless the cell's own view read the player: the mark stayed on the song that
// had ended until the row scrolled out of sight or the list was clicked. These tests evaluate the cells the way SwiftUI does,
// inside observation tracking, and check that a change of song reaches them at once.
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFAudio
import Foundation
import Observation
import SwiftUI
import Testing
import VespertineAudio
import VespertineLibrary
@testable import Vespertine

@Suite("Now playing mark in song lists", .serialized) @MainActor
struct NowPlayingRowTests {
    /// A player with nothing behind it and the five songs of an album (S1 to S5); the engine's reports are given by hand.
    private func fixture(_ body: (PlayerController, [Track]) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-nowplayingrow-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { removeScratch(root) }
        let url = root.appendingPathComponent("sample.wav")
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48000.0, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16])
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 480))
            buffer.frameLength = 480
            for c in 0..<2 { for i in 0..<480 { buffer.floatChannelData![c][i] = 0 } }
            try file.write(from: buffer)
        }
        let original = try MetadataReader.read(url: url, artwork: nil)
        try FileManager.default.removeItem(at: url)
        func track(_ id: Int, _ title: String) -> Track {
            var t = original; t.id = Int64(id); t.title = title; t.location = "/nowhere/\(title).wav"; t.filePath = t.location; return t
        }
        let defaults = try #require(UserDefaults(suiteName: root.appendingPathComponent("defaults.plist").path))
        let settings = AppSettings(defaults: defaults, dataDirectory: root)
        let library = try LibraryStore(dataDirectory: root.appendingPathComponent("library"), automaticScanning: { false })
        let shares = NetworkShareManager(library: library, settings: settings, dataDirectory: root)
        let player = PlayerController(library: library, settings: settings, shares: shares)
        defer { player.stop() }
        try body(player, (1...5).map { track($0, "S\($0)") })
    }

    /// Set by an observation's change handler, which is Sendable.
    private nonisolated final class Flag: @unchecked Sendable { nonisolated(unsafe) var raised = false }

    private func report(_ event: EngineEvent, to player: PlayerController) throws {
        let handler = try #require(player.engine.eventHandler)
        handler(event)
    }

    /// Evaluates `read` the way SwiftUI evaluates a view's body: whether anything it read has changed by the time `change`
    /// has run.
    private func redrawn<T>(by change: () throws -> Void, reading read: () -> T) rethrows -> Bool {
        let changed = Flag()
        _ = withObservationTracking(read) { changed.raised = true }
        try change()
        return changed.raised
    }

    @Test("The # cell of the playing row redraws when Next moves on")
    func numberCellFollowsNext() throws {
        try fixture { player, album in
            player.play(album, startAt: 0)
            try report(.trackStarted(try #require(player.current).item), to: player)
            let cell = NowPlayingNumberCell(player: player, track: album[0], number: "1")
            #expect(redrawn(by: { player.next() }, reading: { _ = cell.body }))
            #expect(player.current?.track.title == "S2")
        }
    }

    @Test("The # cell of the playing row redraws when Previous goes back")
    func numberCellFollowsPrevious() throws {
        try fixture { player, album in
            player.play(album, startAt: 2)
            try report(.trackStarted(try #require(player.current).item), to: player)
            player.seek(to: 1)
            let cell = NowPlayingNumberCell(player: player, track: album[2], number: "3")
            #expect(redrawn(by: { player.previous() }, reading: { _ = cell.body }))
            #expect(player.current?.track.title == "S2")
        }
    }

    @Test("A song that ends by itself, with the next one starting, redraws the cells of both rows")
    func cellsFollowAGaplessHandOff() throws {
        try fixture { player, album in
            player.play(album, startAt: 0)
            try report(.trackStarted(try #require(player.current).item), to: player)
            let ending = NowPlayingNumberCell(player: player, track: album[0], number: "1")
            let starting = NowPlayingNumberCell(player: player, track: album[1], number: "2")
            let next = try #require(player.upcoming.first).item
            let endingRedrawn = Flag(), startingRedrawn = Flag()
            _ = withObservationTracking({ _ = ending.body }) { endingRedrawn.raised = true }
            _ = withObservationTracking({ _ = starting.body }) { startingRedrawn.raised = true }
            try report(.trackStarted(next), to: player)
            #expect(player.current?.track.title == "S2")
            #expect(endingRedrawn.raised, "the row of the song that ended loses its mark")
            #expect(startingRedrawn.raised, "the row of the song that began gets it")
        }
    }

    @Test("The spectrum's moving bars register nothing: they are drawn 30 times a second, and macOS 14 keeps every registration")
    func spectrumBarsObserveNothing() throws {
        try fixture { player, album in
            player.play(album, startAt: 0)
            try report(.trackStarted(try #require(player.current).item), to: player)
            let bars = SpectrumBars(player: player, playing: true)
            #expect(!redrawn(by: { player.stop() }, reading: { _ = bars.body }))
            #expect(player.isPlaying == false)
        }
    }

    @Test("The spectrum's bars are layers a timer moves: SwiftUI drawing them 30 times a second had macOS 14 pile up its surface clean-up timers")
    func spectrumBarsAreNotRedrawnBySwiftUI() throws {
        try fixture { player, _ in
            let drawn = String(reflecting: type(of: SpectrumBars(player: player, playing: true).body))
            #expect(drawn.contains("SpectrumLayers"), "the bars are Core Animation layers: \(drawn)")
            #expect(!drawn.contains("TimelineView") && !drawn.contains("Canvas"), "no view redrawn every frame: \(drawn)")
        }
    }

    @Test("The title cell redraws when the song changes")
    func titleCellFollowsTheSong() throws {
        try fixture { player, album in
            player.play(album, startAt: 0)
            try report(.trackStarted(try #require(player.current).item), to: player)
            let cell = NowPlayingTitle(player: player, track: album[1])
            #expect(redrawn(by: { player.next() }, reading: { _ = cell.body }))
        }
    }

    @Test("A row is the playing one only while its own song is the current one")
    func playsFollowsTheSong() throws {
        try fixture { player, album in
            #expect(!player.plays(album[0]), "nothing plays")
            player.play(album, startAt: 0)
            try report(.trackStarted(try #require(player.current).item), to: player)
            #expect(player.plays(album[0]))
            #expect(!player.plays(album[1]))
            player.next()
            #expect(!player.plays(album[0]))
            #expect(player.plays(album[1]))
            // The engine has nothing to play here (the files are gone), so the player says it is stopped: no speaker on
            // any row, though the song is still the current one. Playing against paused is the engine's report, which a
            // test without a device can't give.
            #expect(player.nowPlayingMark(of: album[1]) == nil)
        }
    }
}
