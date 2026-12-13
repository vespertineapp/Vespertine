//
// Vespertine Remote: what a page says about its list while the library is asked for it, when it came back empty, and
// when the library didn't answer; and the facts an album's page shows about the album.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI
import VespertineRemoteClient
import VespertineRemoteProtocol

/// How a list that is asked of the library stands.
nonisolated enum ListLoad: Equatable, Sendable {
    case loading, loaded
    /// The library didn't give the list; its reason, when it gave one.
    case failed(String?)

    /// What the page says in the list's place.
    enum Notice: Equatable, Sendable {
        case asking
        case askAgain(reason: String?)
        case nothing
    }

    /// What to say for a list in this state; nil when its rows speak for it.
    func notice(isEmpty: Bool) -> Notice? {
        guard isEmpty else { return nil }
        switch self {
        case .loading: return .asking
        case .loaded: return .nothing
        case .failed(let reason): return .askAgain(reason: reason.flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    /// The state after the library's reply to the ask for a list: `listed` when it was the list.
    static func after(_ reply: RemoteReply, listed: Bool) -> ListLoad {
        if listed { return .loaded }
        if case .failed(let reason) = reply { return .failed(reason) }
        return .failed(nil)
    }
}

/// The row a list shows in place of its rows: a spinner, "nothing here", or the reason with Try Again.
struct ListNotice: View {
    let load: ListLoad
    let isEmpty: Bool
    let again: () -> Void

    var body: some View {
        if let notice = load.notice(isEmpty: isEmpty) {
            VStack(spacing: 12) {
                switch notice {
                case .asking:
                    ProgressView()
                case .nothing:
                    Text("Nothing here yet").font(.serif(.title3)).foregroundStyle(Palette.text2)
                case .askAgain(let reason):
                    if let reason {
                        Text(reason).font(.callout).foregroundStyle(Palette.text2).multilineTextAlignment(.center)
                    }
                    Button(action: again) { Label("Try Again", systemImage: "arrow.clockwise") }
                        .buttonStyle(.quiet)
                        .accessibilityIdentifier("list-try-again")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .accessibilityIdentifier("list-notice")
        }
    }
}

/// What the Queue page says while there is no queue to show.
nonisolated enum QueueNotice: Equatable, Sendable {
    case asking, notConnected

    /// A library that isn't connected has no queue to give, and says so; a connected one is a moment from answering.
    static func shown(hasQueue: Bool, connected: Bool) -> QueueNotice? {
        hasQueue ? nil : connected ? .asking : .notConnected
    }

    /// Whether the queue lists the song that plays. As a page or a sheet of its own it does. In the cover's place
    /// in the player the song is named right under it, so the room goes to what follows; with nothing following, the
    /// song is listed after all rather than an empty panel.
    static func listsCurrent(inPlace: Bool, upcoming: Int) -> Bool { !inPlace || upcoming == 0 }
}

/// What an album's page says about the album.
nonisolated enum AlbumFacts {
    /// The number beside a song: its track number, and on an album of several discs its disc too ("2·1"), as on the
    /// Mac. Without it the second disc's songs counted from 1 again under the first's.
    static func number(_ track: TrackSummary, among tracks: [TrackSummary]) -> String {
        guard let number = track.trackNumber else { return "" }
        let discs = Set(tracks.map { $0.discNumber ?? 1 })
        guard discs.count > 1 else { return String(number) }
        return "\(track.discNumber ?? 1)·\(number)"
    }

    /// The line over the album's name: that it is an album, its year, and how many songs and how long once they are in.
    static func overline(_ album: AlbumSummary, tracks: [TrackSummary], locale: Locale = .current) -> [String] {
        var facts = [String(localized: "Album")]
        if let year = album.year { facts.append(String(year)) }
        if !tracks.isEmpty {
            facts.append(String(localized: "\(tracks.count) songs"))
            facts.append(PlaylistFacts.length(tracks, locale: locale))
        }
        return facts
    }

    /// The format badge: the album's own, or its songs' when they share one (an album reached from a song is known
    /// only by its name); nil when there is nothing true to say.
    static func format(_ album: AlbumSummary, tracks: [TrackSummary]) -> String? {
        if !album.format.isEmpty { return album.format }
        let formats = Set(tracks.map(\.format))
        return formats.count == 1 ? formats.first.flatMap { $0.isEmpty ? nil : $0 } : nil
    }
}
