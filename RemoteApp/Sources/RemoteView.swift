//
// Vespertine Remote: the remote for one Mac: Now Playing, the library, the queue and the outputs.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI
import VespertineRemoteClient
import VespertineRemoteProtocol
import VespertineShare

struct RemoteView: View {
    @Environment(RemoteAppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    let session: RemoteSession
    @State private var destination: RemoteDestination = .nowPlaying
    @State private var visibility: NavigationSplitViewVisibility = .all
    @State private var showingSettings = false
    @State private var feedback = CommandFeedback()
    /// The library's counts and sources, for the sidebar.
    @State private var overview: LibraryOverview?

    /// The tabs and the player over them (a phone), not the sidebar (an iPad's wide window).
    @State private var compact = true
    /// How wide the sidebar is drawn: the mini player keeps to the detail column beside it.
    @State private var sidebarWidth: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let sidebar = RemoteLayout.usesSidebar(regularWidth: sizeClass == .regular, width: geometry.size.width)
            Group {
                if sidebar {
                    // The banner and the mini player are the window's, not a page's: a page pushed in the detail
                    // column covers the whole column, and took both away with it.
                    VStack(spacing: 0) {
                        ConnectionBanner(session: session)
                        splitView
                            // Named here, inside the mini player's host: a name given outside it replaced the mini
                            // player's own.
                            .accessibilityIdentifier("regular-layout")
                            .miniPlayer(session: session, shown: destination != .nowPlaying,
                                        leadingInset: visibility == .detailOnly ? 0 : sidebarWidth) { destination = .nowPlaying }
                    }
                } else {
                    VStack(spacing: 0) {
                        ConnectionBanner(session: session)
                        tabs
                    }
                    .accessibilityIdentifier("compact-layout")
                }
            }
            .onChange(of: sidebar, initial: true) { compact = !sidebar }
        }
        .background(Palette.base.ignoresSafeArea())
        .sheet(isPresented: $showingSettings) { SettingsView() }
        .feedback(feedback)
        .handOff(over: !model.showingPlayer)
        // The player, over the tabs: it rises from the mini player and is swiped down again.
        .sheet(isPresented: Binding(get: { model.showingPlayer && compact }, set: { model.showingPlayer = $0 })) {
            PlayerSheet(session: session)
        }
        // Play On, from the mini player, over whatever is showing. From the player, the player shows it itself.
        .sheet(isPresented: Binding(get: { model.showingPlayOn && !(model.showingPlayer && compact) }, set: { model.showingPlayOn = $0 })) {
            PlayOnView(session: session).withoutMiniPlayer()
        }
        .onAppear {
            #if DEBUG
            // A page inside may have taken the launch's screen for itself already (the lyrics, over Now Playing):
            // what the launch asked for still says which page that is.
            destination = .starting(at: model.startScreen ?? LaunchOptions.screen)
            #else
            destination = .starting(at: model.startScreen)
            #endif
            // A launch straight to the player, the queue or Play On, on a phone: they open over Home.
            if sizeClass != .regular {
                if destination.opensPlayer { model.showingPlayer = true }
                if destination == .output { model.showingPlayOn = true }
            }
        }
        // A banner's or Settings' "Sources" button.
        .onChange(of: model.sourcesAsked) { destination = .sources }
        // A song's album or artist, asked for from the player or a song's menu.
        .onChange(of: model.libraryAsked) { destination = .library }
        // Again whenever a page is chosen: a heart or a scan since then shows in the counts.
        .task(id: "\(session.isConnected)#\(destination.id)#\(model.libraryRevision)") {
            if case .library(let loaded) = await session.send(.library) { overview = loaded }
        }
    }

    /// The mini player's tap: the player rises over the tabs on a phone, and is a page of the sidebar on an iPad.
    private func openPlayer() {
        if compact { model.showingPlayer = true } else { destination = .nowPlaying }
    }

    private var splitView: some View {
        let sidebar = RemoteLayout.sidebarWidth(accessibilityText: typeSize.isAccessibilitySize)
        return NavigationSplitView(columnVisibility: $visibility) {
            List(selection: Binding<RemoteDestination?>(get: { destination }, set: {
                if let selected = $0 { destination = selected }
            })) {
                Section {
                    sidebarLink(.home)
                    sidebarLink(.nowPlaying)
                    sidebarLink(.queue)
                    sidebarLink(.search)
                }
                // With several sources: all of them, or one.
                if !model.sourceChips.isEmpty {
                    Section { SourceChips() }
                        .listRowBackground(Color.clear)
                }
                // The Mac's sidebar: its Library pages in its order, then the playlists and the sources.
                Section(label: "Library") {
                    sidebarLink(.library, count: overview?.albums)
                    sidebarLink(.artists, count: overview?.artists)
                    sidebarLink(.songs, count: overview?.songs)
                    sidebarLink(.genres, count: overview?.genres)
                    sidebarLink(.recentlyAdded)
                    sidebarLink(.favorites, count: overview?.favorites)
                    // Playlists are the Mac's: a share has none, and is its own only source.
                    if !session.isShare { sidebarLink(.playlists, count: overview?.playlists) }
                    if KeptShelf.shared.offersKept(session) { sidebarLink(.kept) }
                }
                // The Mac's own folders, under its name: "Sources" is this app's Macs, shares and folders.
                if !session.isShare, let sources = overview?.sources, !sources.isEmpty {
                    Section(header: SectionLabel(verbatim: model.macInUse?.name ?? session.pairing.name)) {
                        ForEach(sources) { source in
                            NavigationLink(value: RemoteDestination.source(source.id)) { SourceLabel(source: source, selected: destination == .source(source.id)) }
                                .accessibilityIdentifier("sidebar-source")
                                .hoverEffect(.highlight)
                        }
                    }
                }
                Section {
                    sidebarLink(.output)
                    // The Macs, shares and folders the library is made of, and adding more.
                    sidebarLink(.sources)
                }
            }
            .listStyle(.sidebar)
            .obsidianList()
            // The mini player isn't over the sidebar: its rows need no room kept for it.
            .withoutMiniPlayer()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sidebarWidth = $0 }
            .navigationTitle(session.pairing.name)
            .navigationSplitViewColumnWidth(min: sidebar.min, ideal: sidebar.ideal, max: sidebar.max)
        } detail: {
            regularDetail.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.base)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    navigationMenu
                    Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                        .keyboardShortcut(",", modifiers: .command)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    private func sidebarLink(_ place: RemoteDestination, count: Int? = nil) -> some View {
        NavigationLink(value: place) { CountedLabel(title: place.title, symbol: place.symbol, count: count, selected: destination == place) }
            .accessibilityIdentifier("sidebar-" + place.id)
            .hoverEffect(.highlight)
    }

    @ViewBuilder private var regularDetail: some View {
        switch destination {
        case .nowPlaying:
            NavigationStack {
                NowPlayingView(session: session).navigationTitle("Now Playing")
                    .navigationBarTitleDisplayMode(.inline)
            }
        case .queue:
            QueueView(session: session).readablePane()
        case .search:
            SearchView(session: session)
        case .home:
            HomeView(session: session)
        case .output:
            PlayOnView(session: session, sheet: false).readablePane()
        case .sources:
            SourcesView()
        case .library, .artists, .songs, .genres, .recentlyAdded, .favorites, .playlists, .kept, .source:
            LibraryView(session: session, section: destination)
                .id("\(destination.id)#\(model.libraryRevision)")
        }
    }

    private var tabs: some View {
        TabView(selection: Binding(get: { destination.compactTab }, set: { destination = $0 })) {
            HomeView(session: session)
                .miniPlayer(session: session, open: openPlayer)
                .tabItem { Label("Home", systemImage: RemoteDestination.home.symbol) }
                .tag(RemoteDestination.home)
            LibraryView(session: session, section: destination.isLibrary && destination != .library ? destination : nil)
                // A share's scan found new or changed songs: the lists are loaded again.
                .id(model.libraryRevision)
                .miniPlayer(session: session, open: openPlayer)
                .tabItem { Label("Library", systemImage: "square.stack") }
                .tag(RemoteDestination.library)
            SearchView(session: session)
                .miniPlayer(session: session, open: openPlayer)
                .tabItem { Label("Search", systemImage: RemoteDestination.search.symbol) }
                .tag(RemoteDestination.search)
            SourcesView()
                .miniPlayer(session: session, open: openPlayer)
                .tabItem { Label("Sources", systemImage: RemoteDestination.sources.symbol) }
                .tag(RemoteDestination.sources)
        }
    }

    private var navigationMenu: some View {
        Menu {
            Button("Home") { destination = .home }.keyboardShortcut("0")
            Button("Now Playing") { destination = .nowPlaying }.keyboardShortcut("1")
            Button("Library") { destination = .library }.keyboardShortcut("2")
            Button("Queue") { destination = .queue }.keyboardShortcut("3")
            Button("Play On") { destination = .output }.keyboardShortcut("4")
            Button("Sources") { destination = .sources }.keyboardShortcut("5")
            Button("Search") { destination = .search }.keyboardShortcut("f")
            Divider()
            Button("Play / Pause") { feedback.run(session, .playPause) }.keyboardShortcut("p")
                .disabled(!session.canControl)
            Button("Next") { feedback.run(session, .next) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!session.canControl)
            Button("Previous") { feedback.run(session, .previous) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(!session.canControl)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Navigation and Playback")
    }
}

/// What the mini player says about the signal, as the Mac's mini player does beside its transport: what the output
/// receives ("24/96"), with the mark that says whether it arrived untouched.
nonisolated enum MiniPlayerFacts {
    struct Signal: Equatable {
        let format: String
        let bitPerfect: Bool
    }

    /// nil when the player hasn't said what the output receives: no mark stands by itself, claiming nothing.
    static func signal(_ signal: SignalSummary?) -> Signal? {
        guard let signal else { return nil }
        let format = signal.deviceFormat.trimmingCharacters(in: .whitespaces)
        return format.isEmpty ? nil : Signal(format: format, bitPerfect: signal.bitPerfect)
    }
}

/// What's playing, in one line above the tab bar, in the shape of the Mac's mini player: the cover flush with its
/// leading edge, the name in the serif face, the signal in brass, and the position as a brass line along the bottom.
/// A tap opens Now Playing.
struct MiniPlayer: View {
    let session: RemoteSession
    let open: () -> Void
    @State private var feedback = CommandFeedback()
    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 56

    var body: some View {
        if let track = session.shownPlayer?.nowPlaying?.track {
            HStack(spacing: 4) {
                Button(action: open) {
                    HStack(spacing: 12) {
                        // Flush with the edge and as tall as the player, as on the Mac: the player's own corners cut it.
                        ArtworkView(key: track.artworkKey, size: 200, cornerRadius: 0).frame(width: height, height: height)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).font(.serif(.subheadline, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
                            if let converting = session.phone?.playback.preparing {
                                Text(PlayTarget.preparing(converting.kind, progress: converting.progress, share: session.isShare)).font(.caption).foregroundStyle(Palette.brass).lineLimit(1)
                            } else {
                                HStack(spacing: 6) {
                                    if let signal = MiniPlayerFacts.signal(session.shownPlayer?.signal) {
                                        // A filled dot or a ring beside the format, so untouched or converted isn't colour alone.
                                        HStack(spacing: 4) {
                                            StatusDot(standing: signal.bitPerfect ? .inUse : .trouble)
                                            Text(verbatim: signal.format).font(.signal(.caption2).weight(.medium))
                                                .foregroundStyle(signal.bitPerfect ? Palette.brassHi : Palette.copper)
                                                .lineLimit(1).fixedSize()
                                        }
                                        .accessibilityHidden(true)
                                    }
                                    Text(track.artist).font(.caption).foregroundStyle(Palette.text2).lineLimit(1)
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Now Playing: \(track.title), \(track.artist)"))
                .accessibilityHint(Text("Opens Now Playing"))
                HStack(spacing: 4) {
                    // Where it plays, a tap from changing it.
                    PlayOnButton(session: session, symbolOnly: true).foregroundStyle(Palette.text2)
                    Button { feedback.run(session, .playPause) } label: {
                        Image(systemName: session.shownPlayer?.playback == .playing ? "pause.fill" : "play.fill")
                            .font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(session.shownPlayer?.playback == .playing ? Text("Pause") : Text("Play"))
                    // The Mac's skip: to the next song, a bar at its end (two triangles say "seek").
                    Button { feedback.run(session, .next) } label: {
                        Image(systemName: "forward.end.fill").font(.body).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text("Next"))
                }
                .playbackDirection()
                .padding(.trailing, 4)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.text)
            .disabled(!session.canControl)
            .frame(minHeight: height)
            // The Mac's panel, not glass: the rows that scroll behind fade into the ground before they reach it.
            .background(Palette.raised)
            .overlay(alignment: .bottom) { MiniProgress(session: session).playbackDirection() }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairlineStrong, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
            .frame(maxWidth: 760)
            .padding(.horizontal, 10).padding(.bottom, 6)
            .frame(maxWidth: .infinity)
            .sensoryFeedback(.impact(weight: .light), trigger: session.shownPlayer?.playback)
            .dynamicTypeSize(...RemoteLayout.miniPlayerLargestText)
            // A flick up raises the player, as a tap does.
            .simultaneousGesture(DragGesture(minimumDistance: 12).onEnded { drag in
                if RemoteLayout.flickOpensPlayer(drag.translation) { open() }
            })
        }
    }
}

/// How far the song has come: a brass line on a faint one, along the whole bottom edge, as on the Mac's mini player.
private struct MiniProgress: View {
    let session: RemoteSession

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let played = RemoteLayout.played(position: session.shownPlayer?.expectedPosition(at: context.date) ?? 0,
                                             duration: session.shownPlayer?.duration ?? 0)
            GeometryReader { geometry in
                Rectangle().fill(Palette.text.opacity(0.08))
                    .overlay(alignment: .leading) { Rectangle().fill(Palette.brass).frame(width: max(0, geometry.size.width) * played) }
            }
            .frame(height: 2)
        }
        .accessibilityHidden(true)
    }
}

extension View {
    /// Keeps the mini player above the tab bar on this tab, and tells every list inside how much room it takes
    /// (`clearsMiniPlayer`), so their last rows scroll clear of it.
    func miniPlayer(session: RemoteSession, shown: Bool = true, leadingInset: CGFloat = 0, open: @escaping () -> Void) -> some View {
        modifier(MiniPlayerHost(session: session, shown: shown, leadingInset: leadingInset, open: open))
    }

    /// On a list or a scrolling page: its end stops above the mini player rather than under it. A safe-area inset set
    /// outside a navigation stack doesn't reach the lists inside it, which left the last row of Output under the player.
    func clearsMiniPlayer() -> some View { modifier(ClearsMiniPlayer()) }

    /// For a sheet shown from a screen that has the mini player: the sheet covers it, so nothing needs clearing.
    func withoutMiniPlayer() -> some View { environment(\.miniPlayerClearance, 0) }
}

extension EnvironmentValues {
    /// The height the mini player takes at the bottom of this screen (0 when it isn't showing).
    @Entry var miniPlayerClearance: CGFloat = 0
}

private struct MiniPlayerHost: ViewModifier {
    let session: RemoteSession
    /// Off on the page that is the player itself (an iPad's Now Playing).
    var shown = true
    /// Room left at the leading edge: the sidebar's width, where the host is a whole split view.
    var leadingInset: CGFloat = 0
    let open: () -> Void
    @State private var height: CGFloat = 0

    /// How far above the mini player (or the tab bar, with none) the ground fades in.
    static let fade: CGFloat = 24

    func body(content: Content) -> some View {
        content
            // The last row stops above the fade, not in it.
            .environment(\.miniPlayerClearance, shown ? height + Self.fade : 0)
            // The tab bar floats, and the mini player above it: the rows that scrolled under them showed in the gap
            // between the two and below the tab bar, and read as clutter. The ground fades in behind both instead.
            .overlay {
                if shown {
                GeometryReader { geometry in
                    LinearGradient(stops: [.init(color: Palette.base.opacity(0), location: 0),
                                           .init(color: Palette.base.opacity(0.94), location: min(0.5, Self.fade * 2 / max(1, height + Self.fade))),
                                           .init(color: Palette.base, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: height + Self.fade + geometry.safeAreaInsets.bottom)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .ignoresSafeArea(edges: .bottom)
                }
                .padding(.leading, leadingInset)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottom) {
                if shown {
                MiniPlayer(session: session, open: open)
                    // One container named "mini-player", its buttons keeping their own names (Play On's among them).
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("mini-player")
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                    .padding(.leading, leadingInset)
                }
            }
    }
}

private struct ClearsMiniPlayer: ViewModifier {
    @Environment(\.miniPlayerClearance) private var clearance

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: clearance).accessibilityHidden(true) }
    }
}

/// Says when the Mac isn't connected, or a share or folder can't be used, and why: one line, whatever the number of
/// troubles, with at most one button. A tap on the line shows every trouble in full and what can be done about each.
struct ConnectionBanner: View {
    @Environment(RemoteAppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let session: RemoteSession
    @State private var sheet: BannerSheet?
    /// Still within the first seconds of the Mac not answering.
    @State private var patient = true
    /// At the accessibility text sizes: whether the demo's bar shows all of its words.
    @State private var demoNoticeOpen = false

    enum BannerSheet: String, Identifiable {
        /// Every notice, each in full, with its buttons.
        case details
        /// The ways to the Mac (the banner's Connection or Away From Home? button).
        case connection
        var id: String { rawValue }
    }

    var body: some View {
        Group {
            if let banner = ConnectionBanners.shown(notices, songHere: model.songHere(session)).first {
                if banner.notice.kind == .demo {
                    demoNotice
                } else {
                    line(banner)
                }
            }
        }
        .sheet(item: $sheet) { shown in
            switch shown {
            case .details:
                ConnectionDetails(session: session, mac: mac, notices: ConnectionBanners.shown(notices, songHere: model.songHere(session)).first)
            case .connection:
                MacConnectionView(serverID: mac.pairing.serverID)
            }
        }
        // One clock for connecting and waiting: a Mac whose every address stays silent (a first connection, too) is
        // named as such once `patience` is up, however the time was split between the two.
        .task(id: mac.isConnected) {
            guard !mac.isConnected else { patient = true; return }
            try? await Task.sleep(for: Self.patience)
            if !Task.isCancelled { patient = false }
        }
    }

    /// The Mac's own connection: the session itself, or the Mac among several libraries open as one.
    private var mac: RemoteSession { model.macSession ?? session }

    /// What the Mac, each open folder and each open share have to say, in no order: `ConnectionBanners` picks.
    private var notices: [ConnectionNotice] {
        var all: [ConnectionNotice] = []
        if !session.isShare, let notice = macNotice { all.append(notice) }
        for folder in model.openFolders {
            if let status = model.statuses[folder.id], let notice = ConnectionNotice.source(id: folder.id, name: folder.name, status: status) { all.append(notice) }
        }
        for share in model.openShares {
            if let status = model.statuses[share.id], let notice = ConnectionNotice.source(id: share.id, name: share.name, status: status) { all.append(notice) }
        }
        return all
    }

    private var macNotice: ConnectionNotice? {
        let id = mac.pairing.serverID, name = mac.pairing.name
        switch mac.phase {
        case .connected where session.isDemo && model.showsDemoNotice:
            return .demo(words: demoWords)
        case .connected, .closed:
            return nil
        case .connecting, .unreachable:
            let trouble = model.trouble(reaching: id)
            return .reaching(Self.reachingLine(connecting: mac.phase == .connecting, trouble: trouble, patient: patient), trouble: trouble, mac: id, name: name)
        case .unpaired:
            return .unpaired(mac: id, name: name)
        case .incompatible:
            return .incompatible(mac: id)
        }
    }

    /// The banner: its line (a tap shows the details) beside its one button; at the accessibility text sizes the
    /// button goes under the line, which may then take two lines.
    private func line(_ banner: ConnectionBanners.Banner) -> some View {
        let notice = banner.notice
        let stacked = RemoteLayout.bannerStacks(accessibilityText: typeSize.isAccessibilitySize)
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button { sheet = .details } label: {
                HStack(spacing: 8) {
                    if notice.busy { ProgressView().controlSize(.small) }
                    Text(notice.line).font(.footnote)
                        .lineLimit(stacked ? 2 : 1)
                    // Others are behind the tap too.
                    if !banner.others.isEmpty {
                        Text(verbatim: "+" + banner.others.count.formatted())
                            .font(.caption2.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(Palette.text2)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .overlay(Capsule().strokeBorder(Palette.hairlineStrong, lineWidth: 1))
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold)).foregroundStyle(Palette.text3)
                        .flipsForRightToLeftLayoutDirection(true)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // VoiceOver reads every trouble in full, not the short line.
            .accessibilityLabel(Text(([notice] + banner.others).map(\.words).joined(separator: " ")))
            .accessibilityHint(Text("Shows what’s wrong and what to do", comment: "VoiceOver hint on the one-line connection banner on the iPhone or iPad: a tap opens the details of every connection trouble and their buttons."))
            .accessibilityIdentifier("connection-banner")
            action(for: notice)
                .font(.footnote.weight(.medium))
                .fixedSize()
        }
        .padding(.horizontal).padding(.vertical, 6)
        .background(Palette.surface)
        // A notice, not the page: it stops growing where it would crowd out what it is a notice about.
        .dynamicTypeSize(...RemoteLayout.bannerLargestText)
    }

    /// The one button the banner offers for what it shows, if any. Sources isn't one of them: it is a tab of its own,
    /// and in the details.
    @ViewBuilder private func action(for notice: ConnectionNotice) -> some View {
        switch notice.kind {
        case .mac(.notOnThisNetwork):
            Button("Away From Home?") { sheet = .connection }
        case .mac:
            Button("Connection") { sheet = .connection }
        case .unpaired:
            Button("Pair Again") { model.forget(mac.pairing) }
        case .trouble:
            Button("Try Again") { model.rescan(notice.id) }
                .disabled(model.statuses[notice.id]?.scan.isRunning ?? false)
        case .demo, .connecting, .waiting, .incompatible, .firstScan:
            EmptyView()
        }
    }

    private var demoWords: String {
        session.phone == nil ? String(localized: "Demo: a made-up library. To hear it, choose this device in Play On.")
                             : String(localized: "Demo: a made-up library, with sound the app makes itself.")
    }

    /// The demo's bar. At the accessibility text sizes its words, squeezed beside the button, ran to ten lines and took
    /// half the screen. There the words get the full width and one line, opened and closed by a tap, and the button
    /// goes below them. VoiceOver reads all of the words either way.
    @ViewBuilder private var demoNotice: some View {
        let words = Text(session.phone == nil ? "Demo: a made-up library. To hear it, choose this device in Play On." : "Demo: a made-up library, with sound the app makes itself.").font(.footnote)
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    demoNoticeOpen.toggle()
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        words.lineLimit(RemoteLayout.demoNoticeLines(accessibilityText: true, open: demoNoticeOpen))
                            .multilineTextAlignment(.leading)
                            // Opened, every line shows: the screens below give up the room.
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: demoNoticeOpen ? "chevron.up" : "chevron.down")
                            .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button("Leave Demo") { model.leave() }.font(.footnote.weight(.medium))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal).padding(.vertical, 8)
            .background(Palette.surface)
        } else {
            // One line beside the button: the notice says it is the demo and stays out of the way. A tap on the words
            // shows all of them.
            HStack(spacing: 10) {
                words.lineLimit(demoNoticeOpen ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Palette.text2)
                    .contentShape(Rectangle())
                    .onTapGesture { demoNoticeOpen.toggle() }
                Spacer(minLength: 0)
                Button("Leave Demo") { model.leave() }.font(.footnote.weight(.medium))
            }
            .padding(.horizontal).padding(.vertical, 6)
            .background(Palette.surface)
        }
    }

    enum ReachingLine: Equatable { case connecting, waiting, trouble }

    /// What the banner says while the Mac isn't connected. A connection that never opens (a paired Mac whose addresses
    /// don't answer) said "Connecting…" for good; past `patience` it says why, as a Mac that stopped answering does.
    static func reachingLine(connecting: Bool, trouble: ReachTrouble, patient: Bool) -> ReachingLine {
        guard waitsQuietly(trouble, patient: patient) else { return .trouble }
        return connecting ? .connecting : .waiting
    }

    /// How long a Mac that stopped answering is simply waited for before the banner says what may be wrong.
    static let patience: Duration = .seconds(10)

    /// A Mac that just stopped answering is usually restarting or changing networks: for the first seconds, wait without
    /// alarm. Not when this device itself is offline: that is known at once, and worth saying.
    static func waitsQuietly(_ trouble: ReachTrouble, patient: Bool) -> Bool { patient && trouble != .offline }

    /// Why the Mac can't be reached, and what would fix it. Vespertine keeps trying meanwhile.
    static func words(_ trouble: ReachTrouble, mac name: String) -> String {
        switch trouble {
        case .offline:
            String(localized: "This device is offline. Vespertine connects again when the network is back.")
        case .notOnThisNetwork:
            String(localized: "Can’t find “\(name)” on this network. At home, check that the Mac is awake with Vespertine open. To reach it from away, turn on Tailscale on the Mac and on this device.", comment: "Connection banner on the iPhone: %@ is the Mac's name. Tailscale is a product name.")
        case .tailscaleOff:
            String(localized: "“\(name)” isn’t on this network, and Tailscale is off on this device. Turn Tailscale on to reach the Mac from here.", comment: "Connection banner on the iPhone: %@ is the Mac's name. Tailscale is a product name.")
        case .notAnswering:
            String(localized: "“\(name)” isn’t answering. It may be asleep, or Vespertine may not be open on it. Trying again…", comment: "Connection banner on the iPhone: %@ is the Mac's name.")
        }
    }
}

/// The banner's details: every trouble in full, the one shown first, each with what can be done about it, and Sources once.
private struct ConnectionDetails: View {
    @Environment(RemoteAppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: RemoteSession
    let mac: RemoteSession
    let notices: ConnectionBanners.Banner?
    @State private var editing = false

    var body: some View {
        NavigationStack {
            List {
                if let notices {
                    ForEach([notices.notice] + notices.others) { notice in
                        Section {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                if notice.busy { ProgressView().controlSize(.small) }
                                Text(notice.words).font(.callout).fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
                            buttons(for: notice)
                        }
                    }
                }
                Section {
                    Button("Sources") {
                        dismiss()
                        model.showSources()
                    }
                }
            }
            .obsidianList()
            .navigationTitle("Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .sheet(isPresented: $editing) { MacConnectionView(serverID: mac.pairing.serverID) }
        // Everything was put right while the details were open: nothing is left to show.
        .onChange(of: notices == nil) { if notices == nil { dismiss() } }
    }

    @ViewBuilder private func buttons(for notice: ConnectionNotice) -> some View {
        switch notice.kind {
        case .mac(let trouble):
            Button(trouble == .notOnThisNetwork ? "Away From Home?" : "Connection") { editing = true }
        case .unpaired:
            Button("Pair Again") {
                dismiss()
                model.forget(mac.pairing)
            }
        case .trouble(let folder, _):
            Button("Try Again") { model.rescan(notice.id) }
                .disabled(model.statuses[notice.id]?.scan.isRunning ?? false)
            if folder, let saved = model.openFolders.first(where: { $0.id == notice.id }), !saved.isOwn {
                ChooseFolderAgainButton(folder: saved)
            }
        case .demo, .connecting, .waiting, .incompatible, .firstScan:
            EmptyView()
        }
    }
}

/// Shows a command's failure for a moment.
@Observable
final class CommandFeedback {
    var message: String?

    /// Says something for a few seconds, the way a refusal is said.
    func show(_ words: String) {
        message = words
        Task {
            try? await Task.sleep(for: .seconds(4))
            if message == words { message = nil }
        }
    }

    func run(_ session: RemoteSession, _ command: RemoteCommand) {
        Task {
            if case .failed(let reason) = await session.run(command), !reason.isEmpty {
                // The Mac plays, and only this device has the song: playing it here is offered instead of a refusal.
                if HandOff.offers(reason: reason, canPlayHere: PlayTarget.shared.canPlayHere(session)) {
                    HandOff.shared.offer = .init(session: session, command: command)
                    return
                }
                message = reason
                try? await Task.sleep(for: .seconds(4))
                if message == reason { message = nil }
            }
        }
    }
}

/// Something chosen while the Mac plays that only this device can play (a song on a share or in a folder): offered to play
/// here. One for the whole app, asked from the screen that holds the tabs, so only one question is ever showing.
@Observable
final class HandOff {
    static let shared = HandOff()

    struct Offer {
        let session: RemoteSession
        let command: RemoteCommand
    }

    var offer: Offer?

    /// Whether a refusal is the Mac's "that isn't in my library", and this device could play it instead.
    static func offers(reason: String, canPlayHere: Bool) -> Bool { canPlayHere && reason == LibraryWording.sayings.notOnTheMac }

    /// Plays the offer here. The Mac is paused first: the music moves to this device, it doesn't play in two places.
    func playHere() {
        guard let offer else { return }
        self.offer = nil
        Task {
            _ = await offer.session.send(.pause)
            PlayTarget.shared.choose(thisDevice: true)
            _ = await offer.session.run(offer.command)
        }
    }
}

extension View {
    /// Asks, once for the whole app, whether to play here what only this device can play. `over`: this screen is the
    /// one on top (the tabs, or the player while it covers them), so only one of the two ever asks.
    func handOff(over: Bool = true) -> some View {
        confirmationDialog(Text("Only this device can play this. It isn’t in the Mac’s library."),
                           isPresented: Binding(get: { over && HandOff.shared.offer != nil }, set: { if !$0 { HandOff.shared.offer = nil } }),
                           titleVisibility: .visible) {
            Button(UIDevice.current.userInterfaceIdiom == .pad ? String(localized: "Play on This iPad") : String(localized: "Play on This iPhone")) {
                HandOff.shared.playHere()
            }
                .accessibilityIdentifier("play-here")
            Button("Cancel", role: .cancel) { HandOff.shared.offer = nil }
        }
    }

    func feedback(_ feedback: CommandFeedback) -> some View {
        overlay(alignment: .bottom) {
            if let message = feedback.message {
                Text(message)
                    .font(.callout).multilineTextAlignment(.center)
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding()
                    .accessibilityAddTraits(.isStaticText)
                    .transition(.opacity)
            }
        }
        .animation(.default, value: feedback.message)
    }
}
