//
// Vespertine Remote: an album's page: its line of facts, the numbers beside its songs, and what a list says while it is
// asked for, when it has nothing, and when the library didn't answer.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
import Testing
import VespertineRemoteProtocol
@testable import VespertineRemote

private func track(_ number: Int?, disc: Int?, length: Double = 200, format: String = "FLAC · 24/96") -> TrackSummary {
    TrackSummary(id: Int64((disc ?? 1) * 100 + (number ?? 0)), title: "Song", artist: "The Vesper Quartet", album: "Evening", albumKey: "evening",
                 duration: length, trackNumber: number, discNumber: disc, format: format, artworkKey: nil, favorite: false)
}

private func album(year: Int? = 2021, format: String = "FLAC · 24/96") -> AlbumSummary {
    AlbumSummary(key: "evening", title: "Evening", artist: "The Vesper Quartet", year: year, trackCount: 0, duration: 0, format: format,
                 artworkKey: nil, hiRes: true, dsd: false, multichannel: false)
}

@Suite struct AlbumSongNumbers {
    @Test("On an album of one disc a song has its track number")
    func oneDiscShowsTheTrackNumber() {
        let songs = [track(1, disc: 1), track(2, disc: 1)]
        #expect(AlbumFacts.number(songs[1], among: songs) == "2")
        #expect(AlbumFacts.number(track(3, disc: nil), among: [track(3, disc: nil)]) == "3")
    }

    @Test("On an album of several discs a song has its disc and its track, as on the Mac, so two discs don't both count from 1")
    func severalDiscsShowTheDiscToo() {
        let songs = [track(1, disc: 1), track(2, disc: 1), track(1, disc: 2), track(2, disc: 2)]
        #expect(AlbumFacts.number(songs[0], among: songs) == "1·1")
        #expect(AlbumFacts.number(songs[3], among: songs) == "2·2")
    }

    @Test("A song without a track number has no number")
    func noTrackNumberShowsNothing() {
        #expect(AlbumFacts.number(track(nil, disc: 1), among: [track(nil, disc: 1)]).isEmpty)
    }
}

@Suite struct AlbumFactLine {
    @Test("The line over an album's name says its year, how many songs and how long, once the songs are in")
    func theLineHasTheYearTheSongsAndTheLength() {
        let songs = [track(1, disc: 1, length: 600), track(2, disc: 1, length: 660)]
        let facts = AlbumFacts.overline(album(), tracks: songs, locale: Locale(identifier: "en_US"))
        #expect(facts == ["Album", "2021", "2 songs", "21 min"])
    }

    @Test("Before the songs are in, and without a year, the line says only what is known")
    func theLineSaysOnlyWhatIsKnown() {
        #expect(AlbumFacts.overline(album(year: nil), tracks: [], locale: Locale(identifier: "en_US")) == ["Album"])
    }

    @Test("An album reached from a song has no format of its own: its songs' format is shown when they share one")
    func theFormatComesFromTheSongsWhenTheAlbumHasNone() {
        let same = [track(1, disc: 1), track(2, disc: 1)]
        #expect(AlbumFacts.format(album(format: ""), tracks: same) == "FLAC · 24/96")
        let mixed = [track(1, disc: 1), track(2, disc: 1, format: "MP3 · 320")]
        #expect(AlbumFacts.format(album(format: ""), tracks: mixed) == nil)
        #expect(AlbumFacts.format(album(format: "DSD64"), tracks: mixed) == "DSD64")
    }
}

@Suite struct WhatAListSays {
    @Test("A list that is being asked for shows that it is, not a blank page")
    func aListBeingAskedForSaysSo() {
        #expect(ListLoad.loading.notice(isEmpty: true) == .asking)
    }

    @Test("A list the library didn't answer for offers to ask again, with the library's reason when it gave one")
    func aListThatWasNotAnsweredOffersToAskAgain() {
        #expect(ListLoad.failed(nil).notice(isEmpty: true) == .askAgain(reason: nil))
        #expect(ListLoad.failed("Not in the library.").notice(isEmpty: true) == .askAgain(reason: "Not in the library."))
    }

    @Test("A list that came back empty says there is nothing here")
    func anEmptyListSaysSo() {
        #expect(ListLoad.loaded.notice(isEmpty: true) == .nothing)
    }

    @Test("A list with rows says nothing more, whatever became of the last ask")
    func aListWithRowsSaysNothingMore() {
        for load in [ListLoad.loading, .loaded, .failed(nil)] { #expect(load.notice(isEmpty: false) == nil) }
    }

    @Test("The queue of a library that isn't connected says so instead of turning a spinner for good")
    func theQueueSaysWhenTheLibraryIsNotConnected() {
        #expect(QueueNotice.shown(hasQueue: false, connected: false) == .notConnected)
        #expect(QueueNotice.shown(hasQueue: false, connected: true) == .asking)
        #expect(QueueNotice.shown(hasQueue: true, connected: false) == nil)
    }

    @Test("In the cover's place the queue lists what follows the song, which is named under it; alone, or with nothing following, it lists the song too")
    func theQueueInTheCoversPlaceListsWhatFollows() {
        #expect(!QueueNotice.listsCurrent(inPlace: true, upcoming: 7))
        #expect(QueueNotice.listsCurrent(inPlace: true, upcoming: 0))
        #expect(QueueNotice.listsCurrent(inPlace: false, upcoming: 7))
    }
}
