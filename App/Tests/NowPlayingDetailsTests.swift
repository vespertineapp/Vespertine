//
// Vespertine: opening Details from Now Playing (#610).
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB
import Testing
import VespertineAudio
import VespertineLibrary
@testable import Vespertine

@Suite("Details from Now Playing", .serialized) @MainActor
struct NowPlayingDetailsTests {
    private func fixture(_ body: (AppModel) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-details-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { removeScratch(root) }
        let model = try AppModel(dataDirectory: root)
        defer { model.player.stop() }
        try await body(model)
    }

    private func track() throws -> Track {
        let json = """
        {"location":"/nowhere/a.flac","filePath":"/nowhere/a.flac","fileSize":1,"modifiedAt":0,"addedAt":0,
         "codec":"FLAC","isLossless":true,"isDSD":false,"sampleRate":44100,"channels":2,"duration":215,
         "title":"Song","compilation":false,"extraTags":{},"playCount":0,"isMissing":false}
        """
        return try JSONDecoder().decode(Track.self, from: Data(json.utf8))
    }

    // Database-only CUE tracks exercise the real Save and Revert paths without writing media.
    private func insertSongs(in model: AppModel) async throws {
        let song = try track()
        try await model.library.database.writer.write { db in
            for id in Int64(1)...3 {
                var t = song
                t.id = id
                t.cueStartFrame = id * 75
                t.location += "#\(id)"
                t.artist = "Artist \(id)"
                t.album = "Album"
                t.extraTags = ["TEST": "Old"]
                try t.insert(db)
            }
        }
    }

    // As in NowPlayingRowTests, the file doesn't exist and the engine reports are given by hand.
    private func play(_ id: Int64?, in model: AppModel) throws {
        var track = try track()
        track.id = id
        model.player.play([track])
        var snapshot = EngineSnapshot()
        snapshot.item = try #require(model.player.current).item
        snapshot.state = .playing
        model.player.poll(snapshot)
    }

    @Test func showsOneSongWithoutMovingTheSelection() async throws {
        try await fixture { model in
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
            #expect(model.detailsTrackIDs == [4])
            model.selectedTrackIDs = [5]
            #expect(model.detailsTrackIDs == [5])
            model.selectedTrackIDs = []
            #expect(model.detailsTrackIDs == [4])
        }
    }

    @Test func detailsOnThePlayedSongGoesOnWithPlayback() async throws {
        try await fixture { model in
            model.inspectorTab = .details
            try play(1, in: model)
            model.selectedTrackIDs = [1]
            try play(2, in: model)
            #expect(model.detailsTrackIDs == [2])
            #expect(model.selectedTrackIDs == [1])
            model.inspectorTab = .nowPlaying
            try play(3, in: model)
            model.inspectorTab = .details
            #expect(model.detailsTrackIDs == [3])
            model.showSelection()
            #expect(model.detailsTrackIDs == [1])
            // Songs chosen apart from playback stay, whatever plays.
            model.selectedTrackIDs = [5]
            try play(4, in: model)
            #expect(model.detailsTrackIDs == [5])
            model.selectedTrackIDs = [4, 5]
            try play(6, in: model)
            #expect(model.detailsTrackIDs == [4, 5])
        }
    }

    @Test func detailsStaysOnASongBeingEdited() async throws {
        try await fixture { model in
            try await insertSongs(in: model)
            model.inspectorTab = .details
            try play(1, in: model)
            model.selectedTrackIDs = [1]
            let editor = TagEditor()
            await editor.load(in: model)
            // The cursor is in a field, nothing typed yet.
            model.editingDetails = true
            try play(2, in: model)
            #expect(model.detailsTrackIDs == [1])
            model.editingDetails = false
            try play(3, in: model)
            #expect(model.detailsTrackIDs == [3])
            await editor.load(in: model)
            editor.set(.album, to: "Unsaved")
            try play(2, in: model)
            #expect(model.detailsTrackIDs == [3])
            model.inspectorTab = .nowPlaying
            model.inspectorTab = .details
            #expect(model.detailsTrackIDs == [3])
            await editor.save(in: model)?.value
            #expect(model.library.tracks(ids: [2, 3]).map(\.album) == ["Album", "Unsaved"])
            try play(1, in: model)
            #expect(model.detailsTrackIDs == [1])
        }
    }

    @Test func nothingSelectedStillHoldsTheSongBeingEdited() async throws {
        try await fixture { model in
            try play(1, in: model)
            model.editingDetails = true
            try play(2, in: model)
            #expect(model.detailsTrackIDs == [1])
            model.selectedTrackIDs = [3]
            #expect(model.detailsTrackIDs == [3])
        }
    }

    @Test func ordinaryDetailsAndGetInfoReturnToSelection() async throws {
        try await fixture { model in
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

    @Test func requiresPlayingLibrarySong() async throws {
        try await fixture { model in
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
        batch.refresh(shared: [.artist: "On disk"], rows: [])
        batch.set(.artist, to: "New artist")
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
        batch.set(.album, to: "Edited")
        let restored = drafts.draft(for: [1])
        #expect(restored.artwork != nil)
        restored.clearEdits()
        #expect(!restored.hasEdits)
        #expect(drafts.draft(for: [1, 2]) === batch)
        #expect(drafts.draft(for: [1]) !== restored)
    }

    @Test func hidingInspectorOrOpeningUpNextEndsPlayingDetails() async throws {
        try await fixture { model in
            model.selectedTrackIDs = [1]
            try play(2, in: model)
            model.showPlayingDetails()
            model.showInspector = false
            model.showInspector = true
            #expect(model.detailsTrackIDs == [1])
            model.showPlayingDetails()
            model.showQueue = true
            model.showQueue = false
            #expect(model.detailsTrackIDs == [1])
        }
    }

    @Test func refreshDropsChangedAndMatchingFields() {
        let draft = TagEditorDraft()
        draft.refresh(shared: [.artist: "Original", .album: "Album"], rows: [])
        draft.set(.artist, to: "My")
        draft.set(.artist, to: "My artist")
        draft.set(.album, to: "Different")
        draft.set(.album, to: "Album")
        #expect(draft.edited == [.artist])
        draft.refresh(shared: [.artist: "Rescanned", .album: "Album"], rows: [])
        #expect(draft.values[.artist] == "Rescanned")
        #expect(!draft.canSave)
    }

    @Test func emptyCustomRowIsNotAnEdit() {
        let draft = TagEditorDraft()
        draft.custom.append(.init(key: "", value: "", original: nil))
        #expect(!draft.hasEdits)
        draft.custom[0].value = "Pending"
        #expect(draft.hasEdits)
    }

    @Test func evictsTheLeastRecentlyUsedDraft() {
        let drafts = TagEditorDrafts()
        let first = drafts.draft(for: [1])
        first.artwork = .remove
        let second = drafts.draft(for: [2])
        second.artwork = .remove
        for id in Int64(3)...20 { drafts.draft(for: [id]).artwork = .remove }
        #expect(drafts.draft(for: [1]) === first)
        drafts.draft(for: [21]).artwork = .remove
        #expect(drafts.draft(for: [2]) !== second)
        #expect(drafts.draft(for: [1]) === first)
    }

    @Test func showSelectionAndMissingSongReturnToTheSelection() async throws {
        try await fixture { model in
            try await insertSongs(in: model)
            model.selectedTrackIDs = [1, 2]
            try play(99, in: model)
            model.showPlayingDetails()
            #expect(model.playingDetailsOverride == 99)
            model.showSelection()
            #expect(model.detailsTrackIDs == [1, 2])
            model.showPlayingDetails()
            let editor = TagEditor()
            await editor.load(in: model)
            #expect(model.playingDetailsOverride == nil)
            #expect(model.detailsTrackIDs == [1, 2])
            await editor.load(in: model)
            #expect(Set(editor.tracks.compactMap(\.id)) == [1, 2])
        }
    }

    @Test func reloadAfterPaneSwitchDropsOnlyConflictsEvenWhenStillMixed() async throws {
        try await fixture { model in
            try await insertSongs(in: model)
            model.selectedTrackIDs = [1, 2]
            model.inspectorTab = .details
            let editor = TagEditor()
            await editor.load(in: model)
            editor.set(.artist, to: "Batch")
            editor.set(.album, to: "Keep")
            try #require(editor.draft.custom.count == 1)
            editor.draft.custom[0].value = "Mine"
            editor.draft.custom.append(.init(key: "NEW", value: "Partial", original: nil))
            editor.draft.artwork = .remove
            model.inspectorTab = .nowPlaying
            try await model.library.database.writer.write { db in
                var song = try Track.fetchOne(db, key: 1)!
                song.artist = "New artist"
                song.extraTags["TEST"] = "Updated"
                song.artworkKey = "new-art"
                try song.update(db)
            }
            model.inspectorTab = .details
            let reopened = TagEditor()
            await reopened.load(in: model)
            #expect(reopened.draft === editor.draft)
            #expect(reopened.draft.edited == [.album])
            #expect(reopened.draft.values[.album] == "Keep")
            #expect(reopened.mixed.contains(.artist))
            #expect(reopened.draft.custom.first { $0.key == "TEST" }?.value == "")
            #expect(reopened.draft.custom.first { $0.key == "NEW" }?.value == "Partial")
            #expect(reopened.draft.artwork == nil)
        }
    }

    @Test func saveRechecksTagsAndStaysWithItsSongAcrossPaneSwitches() async throws {
        try await fixture { model in
            try await insertSongs(in: model)
            model.selectedTrackIDs = [1, 2]
            let editor = TagEditor()
            await editor.load(in: model)
            editor.set(.album, to: "Batch")
            let batch = editor.draft
            try play(3, in: model)
            model.showPlayingDetails()
            await editor.load(in: model)
            editor.set(.artist, to: "Stale")
            editor.set(.lyrics, to: "New lyrics")
            let song = editor.draft
            try await model.library.database.writer.write { db in
                try db.execute(sql: "UPDATE track SET artist = 'Rescan' WHERE id = 3")
            }
            let save = try #require(editor.save(in: model))
            model.inspectorTab = .nowPlaying
            #expect(song.saving)
            #expect(model.library.tagEditorDrafts.draft(for: [3]) === song)
            model.inspectorTab = .details
            await editor.load(in: model)
            await save.value
            #expect(!song.saving && !song.hasEdits)
            #expect(editor.draft === batch)
            #expect(batch.values[.album] == "Batch" && batch.canSave)
            let stored = model.library.tracks(ids: [1, 2, 3])
            #expect(stored.map(\.album) == ["Album", "Album", "Album"])
            #expect(stored.map(\.lyrics) == [nil, nil, "New lyrics"])
            #expect(stored.last?.artist == "Rescan")
        }
    }

    @Test func revertOnlyDiscardsTheVisibleDraft() async throws {
        try await fixture { model in
            try await insertSongs(in: model)
            model.selectedTrackIDs = [1, 2]
            let editor = TagEditor()
            await editor.load(in: model)
            editor.set(.album, to: "Batch")
            try play(3, in: model)
            model.showPlayingDetails()
            await editor.load(in: model)
            editor.set(.artist, to: "Unsaved")
            let song = editor.draft
            let revert = editor.revert(in: model)
            model.showSelection()
            await editor.load(in: model)
            await revert?.value
            #expect(!song.hasEdits)
            #expect(editor.draft.values[.album] == "Batch")
            #expect(editor.draft.canSave)
            #expect(model.library.tracks(ids: [3]).first?.artist == "Artist 3")
        }
    }

    @Test func discardingADraftReloadsTheLatestTags() async throws {
        try await fixture { model in
            try await insertSongs(in: model)
            model.selectedTrackIDs = [1]
            let editor = TagEditor()
            await editor.load(in: model)
            editor.set(.album, to: "Unsaved")
            try await model.library.database.writer.write { db in
                try db.execute(sql: "UPDATE track SET album = 'Rescanned' WHERE id = 1")
            }
            await editor.revert(in: model)?.value
            #expect(editor.draft.values[.album] == "Rescanned")
            #expect(!editor.draft.canSave)
        }
    }

    @Test func revertingASavedBatchLeavesOtherHistoryAndDraftsAlone() async throws {
        try await fixture { model in
            try await insertSongs(in: model)
            model.selectedTrackIDs = [1, 2]
            let editor = TagEditor()
            await editor.load(in: model)
            editor.set(.album, to: "Batch")
            await editor.save(in: model)?.value
            model.selectedTrackIDs = [3]
            await editor.load(in: model)
            editor.set(.album, to: "Single")
            await editor.save(in: model)?.value
            await editor.load(in: model)
            editor.set(.artist, to: "Still editing")
            let song = editor.draft
            model.selectedTrackIDs = [1, 2]
            await editor.load(in: model)
            #expect(editor.draft.values[.album] == "Batch")
            let revert = try #require(editor.revert(in: model))
            model.selectedTrackIDs = [3]
            await editor.load(in: model)
            await revert.value
            #expect(model.library.tracks(ids: [1, 2, 3]).map(\.album) == ["Album", "Album", "Single"])
            #expect(editor.draft === song)
            #expect(song.canSave && song.values[.artist] == "Still editing")
        }
    }

    @Test func revisionPrunesDeletedIDsEvenWithDetailsClosed() async throws {
        try await fixture { model in
            try await insertSongs(in: model)
            let drafts = model.library.tagEditorDrafts
            let batch = drafts.draft(for: [1, 2])
            batch.artwork = .remove
            let song = drafts.draft(for: [1])
            song.artwork = .remove
            try await model.library.database.writer.write { db in
                try db.execute(sql: "UPDATE track SET isMissing = 1 WHERE id = 2")
            }
            #expect(await model.library.removeMissingSongs() == 1)
            // The library's own change observer can bump the revision again, which replaces the task being awaited.
            while let pruning = drafts.pruning {
                await pruning.value
                if drafts.pruning == pruning { break }
            }
            #expect(drafts.draft(for: [1, 2]) !== batch)
            #expect(drafts.draft(for: [1]) === song)
        }
    }
}
