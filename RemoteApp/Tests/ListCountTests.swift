//
// Vespertine Remote: the small line under a list's title that says how much is in it, as the Mac's pages have.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Testing
@testable import VespertineRemote

@Suite struct ListCountLine {
    @Test("A list says how much is in it, in words: 18 artists, 142 songs")
    func aListSaysHowMuchIsInIt() {
        #expect(ListCount.line(.artists, total: 18) == "18 artists")
        #expect(ListCount.line(.songs, total: 142) == "142 songs")
        #expect(ListCount.line(.albums, total: 18) == "18 albums")
        #expect(ListCount.line(.genres, total: 9) == "9 genres")
        #expect(ListCount.line(.playlists, total: 4) == "4 playlists")
    }

    @Test("One of something is one of it: 1 playlist, not 1 playlists")
    func oneIsSingular() {
        #expect(ListCount.line(.playlists, total: 1) == "1 playlist")
        #expect(ListCount.line(.artists, total: 1) == "1 artist")
    }

    @Test("Before the library has answered there is no line: a count that isn't known isn't said")
    func noLineBeforeTheAnswer() {
        #expect(ListCount.line(.songs, total: nil) == nil)
    }

    @Test("An empty list has no line: the page already says that nothing is here")
    func noLineForNothing() {
        #expect(ListCount.line(.albums, total: 0) == nil)
    }

    @Test("While a search narrows the artists the line says how many of them are listed")
    func aNarrowedListSaysHowManyOfThem() {
        #expect(ListCount.line(.artists, total: 18, shown: 3) == "3 of 18 artists")
        #expect(ListCount.line(.artists, total: 18, shown: 18) == "18 artists")
    }
}
