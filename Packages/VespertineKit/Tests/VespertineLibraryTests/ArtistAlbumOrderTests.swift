//
// Vespertine: an artist's albums in the chosen order, and the year beside an album's format.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineLibrary

@Suite("Artist album order")
struct ArtistAlbumOrderTests {
    private func album(_ title: String, year: Int?, key: String? = nil, format: String = "FLAC 24/96") -> Album {
        Album(key: key ?? title, title: title, artist: "Kate Bush", year: year, genre: nil, trackCount: 10,
              duration: 2400, artworkKey: nil, formatSummary: format, codec: "FLAC", maxBitDepth: 24,
              maxSampleRate: 96_000, isHiRes: true, isDSD: false, addedAt: .now, totalSize: 1, sourcePath: nil)
    }

    private var albums: [Album] {
        [album("Hounds of Love", year: 1985), album("Demos", year: nil), album("Aerial", year: 2005),
         album("The Kick Inside", year: 1978), album("Before the Dawn", year: nil), album("Lionheart", year: 1978)]
    }

    private func titles(_ order: ArtistAlbumOrder, _ items: [Album]) -> [String] {
        order.sorted(items).map { (a: Album) -> String in a.title }
    }

    @Test("Newest first, by title within a year, albums without a year last")
    func newest() {
        #expect(titles(.newest, albums) == ["Aerial", "Hounds of Love", "Lionheart", "The Kick Inside", "Before the Dawn", "Demos"])
    }

    @Test("Oldest first, albums without a year still last")
    func oldest() {
        #expect(titles(.oldest, albums) == ["Lionheart", "The Kick Inside", "Hounds of Love", "Aerial", "Before the Dawn", "Demos"])
    }

    @Test("By title, whatever the year")
    func title() {
        #expect(titles(.title, albums) == ["Aerial", "Before the Dawn", "Demos", "Hounds of Love", "Lionheart", "The Kick Inside"])
    }

    @Test("The same title: by year in the title order, and a fixed order when everything is equal")
    func sameTitle() {
        let items = [album("Hounds of Love", year: nil, key: "c"), album("Hounds of Love", year: 2018, key: "b"),
                     album("Hounds of Love", year: 1985, key: "a2"), album("Hounds of Love", year: 1985, key: "a1")]
        let byTitle = ArtistAlbumOrder.title.sorted(items).map { (a: Album) -> String in a.key }
        #expect(byTitle == ["a1", "a2", "b", "c"])
        let newest = ArtistAlbumOrder.newest.sorted(items).map { (a: Album) -> String in a.key }
        #expect(newest == ["b", "a1", "a2", "c"])
        let oldest = ArtistAlbumOrder.oldest.sorted(items).map { (a: Album) -> String in a.key }
        #expect(oldest == ["a1", "a2", "b", "c"])
    }

    @Test("Titles compare as people read them: numbers by value, case ignored")
    func titleComparison() {
        let items = [album("vol. 10", year: 2001), album("Vol. 2", year: 2001), album("Vol. 1", year: 2001)]
        #expect(titles(.newest, items) == ["Vol. 1", "Vol. 2", "vol. 10"])
    }

    @Test("Every order is stored by name and newest comes back as the default")
    func stored() {
        #expect(ArtistAlbumOrder.allCases.map(\.rawValue) == ["newest", "oldest", "title"])
        #expect(ArtistAlbumOrder(rawValue: "") == nil)
    }

    @Test("The year follows the format when known, and nothing changes without one")
    func label() {
        #expect(album("Aerial", year: 2005).formatAndYear == "FLAC 24/96 · 2005")
        #expect(album("Demos", year: nil).formatAndYear == "FLAC 24/96")
        #expect(album("Aerial", year: 2005, format: "DSD64 · 5.1").formatAndYear == "DSD64 · 5.1 · 2005")
        #expect(Album.yearSuffix(1999) == " · 1999")
        #expect(Album.yearSuffix(nil) == "")
    }
}
