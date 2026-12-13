//
// Vespertine Remote: the line of facts over a playlist's name and over a kept album's or playlist's, the same line an
// album's page has.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
import Testing
import VespertinePhonePlayer
import VespertineRemoteProtocol
@testable import VespertineRemote

private func songs(_ lengths: [Double]) -> [TrackSummary] {
    lengths.enumerated().map { index, length in
        TrackSummary(id: Int64(index), title: "\(index)", artist: "The Vesper Quartet", album: "Evening", albumKey: "evening", duration: length,
                     trackNumber: index + 1, discNumber: 1, format: "FLAC · 24/96", artworkKey: nil, favorite: false)
    }
}

private let english = Locale(identifier: "en_US")

@Suite struct PlaylistFactLine {
    @Test("The line over a playlist's name says that it is a playlist, how many songs and how long, once every song is in")
    func theLineHasTheSongsAndTheLength() {
        #expect(PlaylistFacts.overline(count: 2, tracks: songs([600, 660]), complete: true, locale: english) == ["Playlist", "2 songs", "21 min"])
    }

    @Test("While a long playlist is still being read the line has its count and no length: part of a length is not its length")
    func aPlaylistStillBeingReadHasNoLength() {
        #expect(PlaylistFacts.overline(count: 1_200, tracks: songs([600]), complete: false, locale: english) == ["Playlist", "1,200 songs"])
    }

    @Test("Before the count is known the line says only that it is a playlist")
    func beforeTheCountIsKnown() {
        #expect(PlaylistFacts.overline(count: nil, tracks: [], complete: false, locale: english) == ["Playlist"])
    }
}

@Suite struct KeptFactLine {
    private func list(_ kind: KeptList.Kind, _ lengths: [Double]) -> KeptList {
        KeptList(id: "x", kind: kind, reference: "x", title: "Evening", subtitle: "The Vesper Quartet", artworkKey: nil, tracks: songs(lengths), smaller: false)
    }

    @Test("A kept album's page has the line an album's page has: what it is, how many songs, how long")
    func aKeptAlbumSaysWhatItIs() {
        #expect(KeptFacts.overline(list(.album, [600, 660]), locale: english) == ["Album", "2 songs", "21 min"])
    }

    @Test("A kept playlist's page says that it is a playlist")
    func aKeptPlaylistSaysWhatItIs() {
        #expect(KeptFacts.overline(list(.playlist, [300]), locale: english) == ["Playlist", "1 song", "5 min"])
    }

    @Test("Something kept says how many songs it has, and while they are arriving how many are here")
    func keptSaysHowManySongs() {
        #expect(KeptFacts.count(KeptProgress(done: 8, total: 8)) == "8 songs")
        #expect(KeptFacts.count(KeptProgress(done: 9, total: 14)) == "9 of 14 songs")
        #expect(KeptFacts.count(KeptProgress(done: 1, total: 1)) == "1 song")
    }

    @Test("A kept playlist's cover is up to four of its songs' covers; a kept album's is its own")
    func keptCovers() {
        func song(_ id: Int64, cover: String?) -> TrackSummary {
            TrackSummary(id: id, title: "\(id)", artist: "The Vesper Quartet", album: "Evening", albumKey: "evening", duration: 100,
                         trackNumber: 1, discNumber: 1, format: "FLAC · 24/96", artworkKey: cover, favorite: false)
        }
        let songs = [song(1, cover: "a"), song(2, cover: "a"), song(3, cover: "b"), song(4, cover: nil), song(5, cover: "c"), song(6, cover: "d"), song(7, cover: "e")]
        let playlist = KeptList(id: "p", kind: .playlist, reference: "1", title: "Late", subtitle: "", artworkKey: nil, tracks: songs, smaller: false)
        #expect(KeptFacts.covers(playlist) == ["a", "b", "c", "d"])
        let album = KeptList(id: "a", kind: .album, reference: "evening", title: "Evening", subtitle: "", artworkKey: "front", tracks: songs, smaller: false)
        #expect(KeptFacts.covers(album) == ["front"])
    }

    @Test("How far the fetching has come is said only while songs are still to come")
    func progressIsSaidOnlyWhileFetching() {
        #expect(KeptFacts.showsProgress(KeptProgress(done: 3, total: 12)))
        #expect(!KeptFacts.showsProgress(KeptProgress(done: 12, total: 12)))
    }
}
