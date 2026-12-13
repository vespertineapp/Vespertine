//
// Vespertine Remote: the made-up kept music the demo can be given (debug builds), which the tests and pictures of the
// kept pages stand on.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

#if DEBUG
import Foundation
import Testing
import VespertinePhonePlayer
import VespertineRemoteProtocol
@testable import VespertineRemote

@MainActor
@Suite struct KeptSampleFolder {
    private func song(_ id: Int64) -> TrackSummary {
        TrackSummary(id: id, title: "Song \(id)", artist: "The Vesper Quartet", album: "Evening", albumKey: "evening", duration: 200,
                     trackNumber: Int(id), discNumber: 1, format: "FLAC · 24/96", artworkKey: nil, favorite: false)
    }

    @Test("The sample opens as the kept store reads a real folder: an album kept whole and a playlist part of the way")
    func theSampleOpensAsKeptMusic() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kept-sample-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let album = KeptList(id: KeptList.albumID("evening"), kind: .album, reference: "evening", title: "Evening", subtitle: "The Vesper Quartet",
                             artworkKey: nil, tracks: [1, 2, 3].map(song), smaller: false)
        let playlist = KeptList(id: KeptList.playlistID(7), kind: .playlist, reference: "7", title: "Late", subtitle: "", artworkKey: nil,
                                tracks: [3, 4, 5, 6].map(song), smaller: false)
        try KeptSample.write([album, playlist], here: [1, 2, 3, 4], to: folder)

        let store = try KeptStore(directory: folder)
        #expect(store.lists.map(\.title) == ["Evening", "Late"])
        #expect(store.progress(of: album.id) == KeptProgress(done: 3, total: 3))
        #expect(store.progress(of: playlist.id) == KeptProgress(done: 2, total: 4))
        #expect(store.kept(1) != nil)
        #expect(store.kept(6) == nil)
        #expect(store.bytes > 0)
    }
}
#endif
