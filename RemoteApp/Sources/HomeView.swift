//
// Vespertine Remote: Home, where the app opens: shelves of what the library already knows about its owner's listening.
// What was added last, what was played last and most, the favorites, the playlists, and the hi-res and surround albums.
// A shelf with nothing on it isn't shown. Nothing is worked out here: each shelf is one question the library answers.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI
import VespertineRemoteClient
import VespertineRemoteProtocol

/// What Home's shelves hold, and the rules for filling them.
nonisolated struct HomeShelves: Equatable, Sendable {
    var recentlyAdded: [AlbumSummary] = []
    var recentlyPlayed: [TrackSummary] = []
    var favorites: [TrackSummary] = []
    var playlists: [PlaylistSummary] = []
    var hiRes: [AlbumSummary] = []
    var surround: [AlbumSummary] = []
    var mostPlayed: [TrackSummary] = []

    /// How many things a shelf shows; the page behind its title has the rest.
    static let shelf = 20
    /// How many songs Most Played lists.
    static let top = 5

    var isEmpty: Bool {
        recentlyAdded.isEmpty && recentlyPlayed.isEmpty && favorites.isEmpty && playlists.isEmpty && hiRes.isEmpty && surround.isEmpty && mostPlayed.isEmpty
    }

    /// The songs that have been played, newest first as the library sent them: a library sorts the songs never played
    /// after the played ones, and those don't belong on a shelf called Recently Played.
    static func played(_ songs: [TrackSummary]) -> [TrackSummary] {
        Array(songs.filter { $0.lastPlayed != nil }.prefix(shelf))
    }

    /// The songs played most, the ones never played left out.
    static func most(_ songs: [TrackSummary]) -> [TrackSummary] {
        Array(songs.filter { ($0.plays ?? 0) > 0 }.prefix(top))
    }

    /// The playlists worth a tile: the ones with songs (an empty one has no cover and nothing to play).
    static func shown(_ playlists: [PlaylistSummary]) -> [PlaylistSummary] {
        Array(playlists.filter { ($0.trackCount ?? 1) > 0 }.prefix(shelf))
    }
}

struct HomeView: View {
    @Environment(RemoteAppModel.self) private var model
    let session: RemoteSession
    @State private var shelves = HomeShelves()
    /// The library has answered at least once.
    @State private var loaded = false
    @State private var feedback = CommandFeedback()

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 30) {
                    if !shelves.recentlyAdded.isEmpty {
                        shelf(Text("Recently Added"), id: "home-recently-added") { AlbumsGrid(session: session, listing: .recentlyAdded) } content: {
                            ForEach(shelves.recentlyAdded) { albumTile($0) }
                        }
                    }
                    if !shelves.recentlyPlayed.isEmpty {
                        shelf(Text("Recently Played"), id: "home-recently-played") { EmptyView() } content: {
                            songTiles(shelves.recentlyPlayed)
                        }
                    }
                    if !shelves.favorites.isEmpty {
                        shelf(Text("Favorites"), id: "home-favorites") {
                            TrackListView(session: session, title: Text("Favorites"), load: .favorites, play: nil, sorts: true)
                        } content: {
                            songTiles(shelves.favorites)
                        }
                    }
                    if !shelves.playlists.isEmpty {
                        shelf(Text("Playlists"), id: "home-playlists") { PlaylistsList(session: session) } content: {
                            ForEach(shelves.playlists) { playlistTile($0) }
                        }
                    }
                    if !shelves.hiRes.isEmpty {
                        shelf(Text("Hi-Res"), id: "home-hi-res") { EmptyView() } content: {
                            ForEach(shelves.hiRes) { albumTile($0) }
                        }
                    }
                    if !shelves.surround.isEmpty {
                        shelf(Text("Surround"), id: "home-surround") { EmptyView() } content: {
                            ForEach(shelves.surround) { albumTile($0) }
                        }
                    }
                    if !shelves.mostPlayed.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ShelfTitle(title: Text("Most Played"), linked: false).padding(.horizontal, 20)
                            VStack(spacing: 0) {
                                TrackRows(session: session, tracks: shelves.mostPlayed, play: SongTap.songs(shelves.mostPlayed), divided: true)
                            }
                            .padding(.horizontal, 20)
                        }
                        .accessibilityIdentifier("home-most-played")
                    }
                    if loaded, shelves.isEmpty { empty }
                }
                .padding(.top, 8).padding(.bottom, 24)
                .frame(maxWidth: 1200, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .clearsMiniPlayer()
            .background(HomeGround())
            .navigationTitle("Home")
            .screenTitleStyle()
            .feedback(feedback)
            .accessibilityIdentifier("home")
            // Again when the library answers again, and when a scan or a heart changed it.
            .task(id: "\(session.isConnected)#\(model.libraryRevision)") { await load() }
            .refreshable { await load() }
        }
    }

    /// Nothing to put on any shelf: a library that is empty, or still being read.
    private var empty: some View {
        VStack(spacing: 10) {
            Crescent()
                .fill(LinearGradient(colors: [Palette.brassHi, Palette.brass, Palette.brassLo], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            Text("No albums yet").font(.serif(.title3)).foregroundStyle(Palette.text2)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
        .accessibilityIdentifier("home-empty")
    }

    /// A shelf: its title (a tap opens the whole list, where there is one) over a row of tiles that scrolls sideways.
    private func shelf<More: View, Content: View>(_ title: Text, id: String, @ViewBuilder more: @escaping () -> More,
                                                  @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if More.self == EmptyView.self {
                    ShelfTitle(title: title, linked: false)
                } else {
                    NavigationLink(destination: more) { ShelfTitle(title: title, linked: true) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(id + "-all")
                }
            }
            .padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) { content() }
                    .padding(.horizontal, 20)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    private func albumTile(_ album: AlbumSummary) -> some View {
        NavigationLink { AlbumView(session: session, album: album) } label: {
            ShelfTile(title: album.title, subtitle: album.artist) {
                ArtworkView(key: album.artworkKey, size: 400, cornerRadius: 8)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.hairlineStrong, lineWidth: 0.5))
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home-album")
    }

    private func playlistTile(_ playlist: PlaylistSummary) -> some View {
        NavigationLink { PlaylistView(session: session, playlist: playlist) } label: {
            ShelfTile(title: playlist.name, subtitle: playlist.trackCount.map { String(localized: "\($0) songs") } ?? "") {
                PlaylistCover(keys: playlist.artworkKeys ?? [], cornerRadius: 8)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.hairlineStrong, lineWidth: 0.5))
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home-playlist")
    }

    /// Songs as tiles: a tap plays the shelf from that song.
    private func songTiles(_ tracks: [TrackSummary]) -> some View {
        ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
            Button {
                if let service = track.macOnly, session.phone != nil {
                    feedback.show(MacOnlyMark.refusal(title: track.title, service: service))
                } else {
                    feedback.run(session, SongTap.songs(tracks)(index))
                }
            } label: {
                ShelfTile(title: track.title, subtitle: track.artist, playing: NowPlayingMark.isPlaying(track, in: session)) {
                    ArtworkView(key: track.artworkKey, size: 400, cornerRadius: 8)
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.hairlineStrong, lineWidth: 0.5))
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home-song")
        }
    }

    /// Asks the library for each shelf, all at once. A question it can't answer leaves that shelf out.
    private func load() async {
        guard session.isConnected else { return }
        async let added = session.send(.recentlyAdded(limit: HomeShelves.shelf))
        async let played = session.send(.songs(offset: 0, limit: 60, sort: .recentlyPlayed))
        async let most = session.send(.songs(offset: 0, limit: 30, sort: .mostPlayed))
        async let hearts = session.send(.favorites)
        async let lists: RemoteReply? = session.isShare ? nil : session.send(.playlists)
        async let hiRes: RemoteReply? = session.canStream ? session.send(.albums(offset: 0, limit: HomeShelves.shelf, sort: .newest, filter: .hiRes)) : nil
        async let surround: RemoteReply? = session.canStream ? session.send(.albums(offset: 0, limit: HomeShelves.shelf, sort: .newest, filter: .surround)) : nil
        var fresh = HomeShelves()
        if case .albums(let items, _) = await added { fresh.recentlyAdded = items }
        if case .songs(let items, _) = await played { fresh.recentlyPlayed = HomeShelves.played(items) }
        if case .songs(let items, _) = await most { fresh.mostPlayed = HomeShelves.most(items) }
        if case .tracks(let items) = await hearts { fresh.favorites = Array(items.prefix(HomeShelves.shelf)) }
        if case .playlists(let items)? = await lists { fresh.playlists = HomeShelves.shown(items) }
        if case .albums(let items, _)? = await hiRes { fresh.hiRes = items }
        if case .albums(let items, _)? = await surround { fresh.surround = items }
        guard !Task.isCancelled else { return }
        if fresh != shelves { shelves = fresh }
        loaded = true
    }
}

/// A shelf's name, in the face of the names of things; with a chevron when a tap opens the whole list.
private struct ShelfTitle: View {
    let title: Text
    let linked: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            title.font(.serif(.title3, weight: .semibold)).foregroundStyle(Palette.text)
            if linked {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.brass)
                    .flipsForRightToLeftLayoutDirection(true)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityAddTraits(.isHeader)
    }
}

/// A cover with a name and a quieter line under it, as wide as a shelf's tile.
private struct ShelfTile<Cover: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let subtitle: String
    var playing = false
    @ViewBuilder var cover: Cover

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            cover.frame(width: side, height: side)
            Text(title).font(.serif(.subheadline, weight: .medium)).foregroundStyle(playing ? Palette.brassHi : Palette.text)
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            if !subtitle.isEmpty {
                Text(subtitle).font(.caption).foregroundStyle(Palette.text2).lineLimit(1)
            }
        }
        .frame(width: side, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(playing ? .isSelected : [])
    }

    private var side: CGFloat { typeSize.isAccessibilitySize ? 200 : 148 }
}

/// Obsidian with a faint warm glow at the top, as the setup screens have: the evening the app is named for.
struct HomeGround: View {
    var body: some View {
        ZStack(alignment: .top) {
            Palette.base
            RadialGradient(colors: [Palette.brass.opacity(0.16), Palette.brass.opacity(0.05), .clear], center: .init(x: 0.5, y: 0), startRadius: 0, endRadius: 420)
                .frame(height: 420)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
