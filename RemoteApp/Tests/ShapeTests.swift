//
// Vespertine Remote: the app's shape on a phone: Home's shelves, Search, the player that rises from the mini player, and
// the row of a list that is the song playing.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI
import Testing
import VespertineRemoteProtocol
@testable import VespertineRemote

private func song(_ id: Int64?, plays: Int? = nil, lastPlayed: Double? = nil, copies: [Int64] = []) -> TrackSummary {
    var track = TrackSummary(id: id, title: "Song \(id ?? 0)", artist: "The Vesper Quartet", album: "Evening", albumKey: "evening", duration: 180,
                             trackNumber: 1, discNumber: 1, format: "FLAC · 24/96", artworkKey: "cover", favorite: false)
    track.plays = plays
    track.lastPlayed = lastPlayed
    if !copies.isEmpty {
        track.copies = copies.map { TrackCopy(id: $0, format: "FLAC", hiRes: false, edition: nil, location: "Music", duration: 180, favorite: false, preferred: false) }
    }
    return track
}

@Suite struct HomeShelfRules {
    @Test("Recently Played holds only songs that have been played")
    func recentlyPlayedLeavesOutSongsNeverPlayed() {
        let songs = [song(1, lastPlayed: 300), song(2, lastPlayed: 200), song(3), song(4)]
        #expect(HomeShelves.played(songs).map(\.id) == [1, 2])
        #expect(HomeShelves.played([song(3), song(4)]).isEmpty)
    }

    @Test("Most Played lists the five songs played most, and none that was never played")
    func mostPlayedIsTheTopFive() {
        let songs = (1...8).map { song(Int64($0), plays: 9 - $0) } + [song(20, plays: 0), song(21)]
        #expect(HomeShelves.most(songs).map(\.id) == [1, 2, 3, 4, 5])
        #expect(HomeShelves.most([song(20, plays: 0), song(21)]).isEmpty)
    }

    @Test("A shelf shows at most twenty things")
    func aShelfStopsAtTwenty() {
        let songs = (1...40).map { song(Int64($0), lastPlayed: Double(100 - $0)) }
        #expect(HomeShelves.played(songs).count == 20)
    }

    @Test("An empty playlist gets no tile; one from a Mac that doesn't say how many songs it has does")
    func emptyPlaylistsGetNoTile() {
        let lists = [PlaylistSummary(id: 1, name: "Late Night", smart: false, trackCount: 14),
                     PlaylistSummary(id: 2, name: "Nothing Yet", smart: false, trackCount: 0),
                     PlaylistSummary(id: 3, name: "From an Older Mac", smart: false)]
        #expect(HomeShelves.shown(lists).map(\.id) == [1, 3])
    }

    @Test("Home with nothing on any shelf says so")
    func nothingOnAnyShelfIsEmpty() {
        #expect(HomeShelves().isEmpty)
        var shelves = HomeShelves()
        shelves.favorites = [song(1)]
        #expect(!shelves.isEmpty)
    }
}

@Suite struct SearchWords {
    @Test("Search looks for what was typed without the spaces around it, and for nothing when only spaces were typed")
    func theQueryIsWhatWasTyped() {
        #expect(SearchRules.query("  harbor lights ") == "harbor lights")
        #expect(SearchRules.query("   ") == nil)
        #expect(SearchRules.query("") == nil)
    }
}

@Suite struct ThePlayerOverTheTabs {
    @Test("A flick up on the mini player raises the player; a sideways drag or a small nudge doesn't")
    func aFlickUpRaisesThePlayer() {
        #expect(RemoteLayout.flickOpensPlayer(CGSize(width: 4, height: -60)))
        #expect(!RemoteLayout.flickOpensPlayer(CGSize(width: 0, height: -10)))
        #expect(!RemoteLayout.flickOpensPlayer(CGSize(width: -80, height: -40)))
        #expect(!RemoteLayout.flickOpensPlayer(CGSize(width: 0, height: 60)))
    }

    @Test("A song's album page is reached with what the song knows of it")
    func aSongLeadsToItsAlbum() throws {
        let route = LibraryRoute.album(song(7))
        let album = try #require(route.album)
        #expect(album.key == "evening")
        #expect(album.title == "Evening")
        #expect(album.artist == "The Vesper Quartet")
        #expect(album.artworkKey == "cover")
        #expect(LibraryRoute.artist("The Vesper Quartet").album == nil)
    }
}

@Suite struct TheRowThatIsPlaying {
    @Test("The song in the player is marked in a list; other songs aren't")
    func theSongInThePlayerIsMarked() {
        #expect(NowPlayingMark.isCurrent(song(3), current: song(3)))
        #expect(!NowPlayingMark.isCurrent(song(4), current: song(3)))
        #expect(!NowPlayingMark.isCurrent(song(3), current: nil))
    }

    @Test("A song listed once for its two copies is marked while either copy plays")
    func aRowIsMarkedWhileOneOfItsCopiesPlays() {
        #expect(NowPlayingMark.isCurrent(song(3, copies: [3, 9]), current: song(9)))
        #expect(!NowPlayingMark.isCurrent(song(3, copies: [3, 9]), current: song(10)))
    }

    @Test("A file opened from another app has no place in the library, so no row is marked for it")
    func aSongWithoutAnIDMarksNoRow() {
        #expect(!NowPlayingMark.isCurrent(song(nil), current: song(nil)))
    }

    @Test("The bars stay inside their height at every moment")
    func theBarsStayInsideTheirHeight() {
        for bar in 0..<3 {
            for step in 0..<200 {
                let height = PlayingBars.height(bar: bar, at: Double(step) * 0.05)
                #expect(height >= 0.35 && height <= 1)
            }
        }
    }
}
