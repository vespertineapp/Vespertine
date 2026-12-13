//
// Vespertine Remote: what stands over a page of songs (an album, a playlist, something kept on this device): the cover,
// the line of facts, the name, and under it whatever the page adds (the artist, badges, Play and Shuffle). One header,
// so the three pages are one page.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI
import VespertinePhonePlayer
import VespertineRemoteProtocol

/// The top of a page of songs. Under the cover on a phone; beside it where there is width (an iPad), unless the text
/// is at an accessibility size.
struct SongListHeader<Cover: View, Details: View>: View {
    let facts: [String]
    /// The name UI tests know the line of facts by.
    var factsID = "list-facts"
    let title: String
    /// The cover's widest, under which the rest stands on a phone.
    var coverWidth: CGFloat = 250
    @ViewBuilder var cover: Cover
    /// What follows the name; told whether it stands beside the cover (leading) or under it (centred).
    @ViewBuilder var details: (_ besideCover: Bool) -> Details
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // One layout, chosen outright: a row that measures two candidates inside a self-sizing list row is more than
        // this header needs.
        Group {
            if sizeClass == .regular && !typeSize.isAccessibilitySize {
                HStack(alignment: .bottom, spacing: 28) {
                    cover.songListCover().frame(width: 240, height: 240)
                    info(besideCover: true).frame(maxWidth: 420)
                    Spacer(minLength: 0)
                }
            } else {
                VStack(spacing: 16) {
                    cover.songListCover().frame(maxWidth: coverWidth)
                    info(besideCover: false)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func info(besideCover: Bool) -> some View {
        VStack(alignment: besideCover ? .leading : .center, spacing: 8) {
            // What it is, when it is from, how much of it there is: the Mac's line over a name.
            Overline(facts: facts, leading: besideCover)
                .accessibilityIdentifier(factsID)
            Text(title).font(.serif(besideCover ? .title : .title2, weight: .semibold)).multilineTextAlignment(besideCover ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            details(besideCover)
        }
        .frame(maxWidth: .infinity)
    }
}

private extension View {
    /// A cover at the top of a page: a hairline edge (a dark cover on the dark ground keeps its shape) and a shadow.
    func songListCover() -> some View {
        overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairlineStrong, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.45), radius: 20, y: 12)
    }
}

extension PlaylistFacts {
    /// The line over a playlist's name: that it is a playlist, how many songs, and how long once every song is in (a
    /// long playlist comes a page at a time, and part of its length is not its length).
    nonisolated static func overline(count: Int?, tracks: [TrackSummary], complete: Bool, locale: Locale = .current) -> [String] {
        var facts = [String(localized: "Playlist", comment: "One playlist: the first word of the line of facts over a playlist's name, as “Album” is over an album's.")]
        guard let count else { return facts }
        facts.append(String(localized: "\(count) songs"))
        if complete, !tracks.isEmpty { facts.append(length(tracks, locale: locale)) }
        return facts
    }
}

/// What the page of something kept on this device says about it.
nonisolated enum KeptFacts {
    /// The line over its name, as an album's and a playlist's pages have: what it is, how many songs, how long.
    static func overline(_ list: KeptList, locale: Locale = .current) -> [String] {
        switch list.kind {
        case .album:
            var facts = [String(localized: "Album")]
            if !list.tracks.isEmpty {
                facts.append(String(localized: "\(list.tracks.count) songs"))
                facts.append(PlaylistFacts.length(list.tracks, locale: locale))
            }
            return facts
        case .playlist:
            return PlaylistFacts.overline(count: list.tracks.count, tracks: list.tracks, complete: true, locale: locale)
        }
    }

    /// How many songs it has, and while they are still arriving how many are here: "8 songs", "9 of 14 songs".
    static func count(_ progress: KeptProgress) -> String {
        progress.isComplete ? String(localized: "\(progress.total) songs") : String(localized: "\(progress.done) of \(progress.total) songs")
    }

    /// Its cover: an album's own; a playlist's is up to four of its songs' covers in a square, as on the playlist's page.
    static func covers(_ list: KeptList) -> [String] {
        switch list.kind {
        case .album: return [list.artworkKey ?? list.tracks.first?.artworkKey].compactMap { $0 }
        case .playlist:
            if let key = list.artworkKey { return [key] }
            var keys: [String] = []
            for key in list.tracks.compactMap(\.artworkKey) where !keys.contains(key) && keys.count < 4 { keys.append(key) }
            return keys
        }
    }

    /// How far the fetching has come is said while songs are still to come; a whole album says nothing more than its
    /// line of facts already does.
    static func showsProgress(_ progress: KeptProgress) -> Bool { !progress.isComplete }
}
