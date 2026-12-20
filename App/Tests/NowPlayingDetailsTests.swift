//
// Vespertine: opening Details from Now Playing (#610).
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
import VespertineAudio
import VespertineLibrary
@testable import Vespertine

@Suite("Details from Now Playing", .serialized) @MainActor
struct NowPlayingDetailsTests {
    private func fixture(_ body: (AppModel) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-details-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { removeScratch(root) }
        let model = try AppModel(dataDirectory: root)
        defer { model.player.stop() }
        try body(model)
    }

    // As in NowPlayingRowTests, the file doesn't exist and the engine reports are given by hand.
    private func play(_ id: Int64?, in model: AppModel) throws {
        let json = """
        {"location":"/nowhere/a.flac","filePath":"/nowhere/a.flac","fileSize":1,"modifiedAt":0,"addedAt":0,
         "codec":"FLAC","isLossless":true,"isDSD":false,"sampleRate":44100,"channels":2,"duration":215,
         "title":"Song","compilation":false,"extraTags":{},"playCount":0,"isMissing":false}
        """
        var track = try JSONDecoder().decode(Track.self, from: Data(json.utf8))
        track.id = id
        model.player.play([track])
        var snapshot = EngineSnapshot()
        snapshot.item = try #require(model.player.current).item
        snapshot.state = .playing
        model.player.poll(snapshot)
    }

    @Test func showsOneSongWithoutMovingTheSelection() throws {
        try fixture { model in
            model.selectedTrackIDs = [1, 2]
            let changed = model.selectionChangedAt
            model.showQueue = true
            try play(3, in: model)
            #expect(model.detailsTrackIDs == [1, 2])
            model.showPlayingDetails()
            #expect(model.inspectorTab == .details)
            #expect(model.showInspector && !model.showQueue)
            #expect(model.detailsTrackIDs == [3])
            #expect(model.selectedTrackIDs == [1, 2])
            #expect(model.selectionChangedAt == changed)

            try play(4, in: model)
            model.selectedTrackIDs = [2, 1]
            #expect(model.detailsTrackIDs == [3])
            model.selectedTrackIDs = [5]
            #expect(model.detailsTrackIDs == [5])
            model.selectedTrackIDs = []
            #expect(model.detailsTrackIDs == [4])
        }
    }

    @Test func ordinaryDetailsAndGetInfoReturnToSelection() throws {
        try fixture { model in
            model.selectedTrackIDs = [1]
            try play(2, in: model)
            model.showPlayingDetails()
            model.inspectorTab = .nowPlaying
            model.inspectorTab = .details
            #expect(model.detailsTrackIDs == [1])
            model.showPlayingDetails()
            model.inspectorTab = .details // Get Info on the same selection
            #expect(model.detailsTrackIDs == [1])
        }
    }

    @Test func requiresPlayingLibrarySong() throws {
        try fixture { model in
            #expect(model.playingDetailsID == nil)
            try play(nil, in: model)
            #expect(model.playingDetailsID == nil)
            model.showPlayingDetails()
            #expect(model.inspectorTab == .nowPlaying)
            try play(9, in: model)
            #expect(model.playingDetailsID == 9)
            model.player.poll(EngineSnapshot())
            #expect(model.playingDetailsID == nil)
            model.showPlayingDetails()
            #expect(model.inspectorTab == .nowPlaying)
        }
    }

    @Test func draftsBelongToTheExactSetOfTracks() {
        let drafts = TagEditorDrafts()
        let batch = drafts.draft(for: [1, 2])
        batch.values[.artist] = "New artist"
        batch.edited.insert(.artist)
        batch.artwork = .remove
        let song = drafts.draft(for: [2])
        #expect(song.edited.isEmpty && song.artwork == nil)
        song.custom.append(.init(key: "NEW", value: "", original: nil))
        let restored = drafts.draft(for: [2, 1])
        restored.refresh(shared: [.artist: "On disk", .album: "New album"], rows: [])
        #expect(restored.values[.artist] == "New artist")
        #expect(restored.values[.album] == "New album")
        #expect(restored.edited == [.artist])
        #expect(restored.artwork != nil)
        let restoredSong = drafts.draft(for: [2])
        restoredSong.refresh(shared: [:], rows: [])
        #expect(restoredSong.custom.first?.key == "NEW")
    }

    @Test func clearingOneDraftKeepsTheOthers() {
        let drafts = TagEditorDrafts()
        let song = drafts.draft(for: [1])
        song.artwork = .replace(Data([1, 2]))
        let batch = drafts.draft(for: [1, 2])
        batch.values[.album] = "Edited"
        batch.edited.insert(.album)
        let restored = drafts.draft(for: [1])
        #expect(restored.artwork != nil)
        restored.clearEdits()
        #expect(!restored.hasEdits)
        #expect(drafts.draft(for: [1, 2]) === batch)
        #expect(drafts.draft(for: [1]) !== restored)
    }
}
