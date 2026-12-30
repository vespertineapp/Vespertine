//
// Vespertine: main window layout.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import VespertineLibrary
import SwiftUI
import UniformTypeIdentifiers

/// Several supported audio containers are classified as movies or generic data by macOS.
enum MusicImportTypes {
    static let allowed: [UTType] = [.folder, .audio] + LibraryScanner.audioExtensions.sorted().compactMap { ext in
        guard let type = UTType(filenameExtension: ext), !type.conforms(to: .audio) else { return nil }
        return type
    }
}

struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var transitions = PanelTransitions()

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            NavigationSplitView(columnVisibility: Bindable(transitions).columnVisibility) {
                SidebarView()
                    .toolbar(removing: .sidebarToggle)
                    .navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 300)
            } detail: {
                LibraryDetail(showInspector: model.showInspector, showQueue: model.showQueue, reduceMotion: reduceMotion,
                              content: ContentRouter(), queue: QueuePanel(), inspector: InspectorView(), transitions: transitions)
                    .background(SidebarActionTarget(transitions: transitions))
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { transitions.splitWidth = $0 }
            TransportBar()
        }
        .focusedSceneValue(transitions)
        .onDisappear { transitions.cancel() }
        .background(Palette.window)
        .tint(Palette.brass)
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search albums, artists and songs")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(transitions.sidebarTitle, systemImage: "sidebar.left", action: transitions.toggleSidebar)
                    .help(transitions.sidebarTitle)
            }
            ToolbarItem(placement: .navigation) {
                Button { _ = model.path.popLast() } label: { Label("Back", systemImage: "chevron.backward") }
                    .disabled(model.path.isEmpty)
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Back (⌘[)")
            }
            if model.settings.visualizerEnabled {
                ToolbarItem(placement: .primaryAction) {
                    Button { openWindow(id: "visualizer") } label: { Label("Visualizer", systemImage: "waveform") }
                        .help("Visualizer (⌥⌘V)")
                }
            }
        }
        // SACD images (.iso) are disk images, not audio, to macOS.
        .fileImporter(isPresented: $model.showImporter, allowedContentTypes: MusicImportTypes.allowed,
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.importFolders(urls) }
        }
        .onKeyPress(.space) {
            guard SpaceKeyRouting.togglesPlayback(firstResponder: NSApp.keyWindow?.firstResponder) else { return .ignored }
            model.player.togglePlayPause()
            return .handled
        }
        .modifier(AirPlayPasswordPrompt())
        .sheet(item: Binding(get: { model.lookupTracks.map(LookupRequest.init) }, set: { model.lookupTracks = $0?.tracks })) { request in
            MusicBrainzSheet(tracks: request.tracks)
                .environment(model)
        }
        .sheet(isPresented: Binding(get: { model.spatialExportTracks != nil }, set: { if !$0 { model.spatialExportTracks = nil } })) {
            SpatialExportSheet(tracks: model.spatialExportTracks ?? []).environment(model)
        }
        .alert("Playlists", isPresented: Binding(get: { model.playlistReport != nil }, set: { if !$0 { model.playlistReport = nil } })) {
            Button("OK") { model.playlistReport = nil }
        } message: {
            Text(model.playlistReport ?? "")
        }
        .modifier(MissingSongsAlert())
        .sheet(isPresented: $model.showConnectServer) {
            ConnectServerSheet().environment(model)
        }
        .sheet(isPresented: $model.showFindMusic) {
            FindMusicSheet().environment(model)
        }
        .sheet(isPresented: $model.showLoopbackTest) {
            LoopbackTestSheet().environment(model)
        }
        .sheet(item: Binding(get: { model.dopSetup.target }, set: { if $0 == nil { model.dopSetup.close() } })) { target in
            DoPTestSheet(device: target.device).environment(model)
        }
        .sheet(isPresented: Binding(get: { model.transitionsNote.isShown(in: .main) }, set: { if !$0 { model.transitionsNote.dismiss() } })) {
            TransitionsExplainerSheet()
        }
        .sheet(isPresented: Binding(get: { model.enrichAlbumKeys != nil }, set: { if !$0 { model.enrichAlbumKeys = nil } })) {
            EnrichSheet(albumKeys: model.enrichAlbumKeys ?? []).environment(model)
        }
        .sheet(item: $model.smartEditorPlaylist) { playlist in
            SmartPlaylistEditor(playlist: playlist)
                .environment(model)
        }
        .overlay(alignment: .top) { ErrorBanner() }
        .task {
            model.runDeveloperHooks(openWindow: openWindow)
            if LaunchArguments().bool(forKey: "VespertineOpenSettings") { openSettings() }   // QA: -VespertineOpenSettings YES
        }
        .onOpenURL { model.openAudio($0) }
    }
}

/// The sheets that ask for an AirPlay receiver's password, or the code on its screen. Kept out of `MainWindow.body` for the same reason as the
/// alert below: one more modifier there and the type-checker gives up.
private struct AirPlayPasswordPrompt: ViewModifier {
    @Environment(AppModel.self) private var model

    private var request: Binding<AirPlayPasswordRequest?> {
        Binding(get: { model.airPlay?.passwordRequest }, set: { if $0 == nil { model.airPlay?.cancelPassword() } })
    }

    private var pairing: Binding<AirPlayPairingRequest?> {
        Binding(get: { model.airPlay?.pairingRequest }, set: { if $0 == nil { model.airPlay?.cancelPairing() } })
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: request) { (request: AirPlayPasswordRequest) in
                AirPlayPasswordSheet(request: request).environment(model)
            }
            .sheet(item: pairing) { (request: AirPlayPairingRequest) in
                AirPlayPairingSheet(request: request).environment(model)
            }
    }
}

/// "Remove Missing Songs…" confirmation. Kept out of `MainWindow.body`, whose modifier chain is
/// already at the type-checker's limit.
private struct MissingSongsAlert: ViewModifier {
    @Environment(AppModel.self) private var model

    private var title: String {
        guard let prompt = model.missingSongsPrompt else { return "" }
        return prompt.summary.songs == 0 ? String(localized: "No Missing Songs") : String(localized: "Remove Missing Songs?")
    }

    private var isPresented: Binding<Bool> {
        Binding(get: { model.missingSongsPrompt != nil }, set: { if !$0 { model.missingSongsPrompt = nil } })
    }

    func body(content: Content) -> some View {
        content.alert(title, isPresented: isPresented, presenting: model.missingSongsPrompt) { (prompt: AppModel.MissingSongsPrompt) in
            if prompt.summary.songs == 0 {
                Button("OK") {}
            } else {
                Button("Remove", role: .destructive) { Task { await model.library.removeMissingSongs() } }
                Button("Cancel", role: .cancel) {}
            }
        } message: { (prompt: AppModel.MissingSongsPrompt) in
            if prompt.summary.songs == 0 {
                Text("Every song in the library has its file.")
            } else {
                Text("Songs without a file: \(prompt.summary.songs)\nFavorites among them: \(prompt.summary.favorites)\nSongs with play counts: \(prompt.summary.played)\n\nThey leave the library, and their favorites and play counts are lost for good. Your music files are never deleted.")
            }
        }
    }
}

struct LookupRequest: Identifiable {
    let tracks: [Track]
    var id: String { tracks.compactMap(\.id).map(String.init).joined(separator: ",") }
}

/// Panel transitions can overlap across edges, or reverse on the same edge.
/// Only the current completion for each edge can release its hold on the page.
@Observable @MainActor
final class PanelTransitions {
    enum Edge { case sidebar, panel }

    @ObservationIgnored weak var sidebarTarget: NSView?
    var columnVisibility: NavigationSplitViewVisibility = .automatic
    var sidebarTitle: String {
        columnVisibility == .detailOnly ? String(localized: "Show Sidebar") : String(localized: "Hide Sidebar")
    }

    @ObservationIgnored private var sidebarLink: CADisplayLink? {
        didSet { oldValue?.invalidate() }
    }
    @ObservationIgnored var splitWidth: CGFloat? {
        didSet {
            // The slide changes the detail, not the enclosing split. Allow a point for rounding.
            if active[.sidebar] != nil, let splitWidth, let frozenWidth, abs(splitWidth - frozenWidth) > 1 {
                cancel()
            }
        }
    }
    @ObservationIgnored var detailWidth: CGFloat?
    private(set) var frozenWidth: CGFloat?
    private var active: [Edge: UUID] = [:]
    private let timeout: Duration

    init(timeout: Duration = .seconds(1)) {
        self.timeout = timeout
    }

    func begin(_ edge: Edge) -> @MainActor () -> Void {
        // The sidebar covers or reveals the full-width page. A right panel alone
        // keeps the detail width and takes its space once, at the start of the slide.
        if edge == .sidebar {
            sidebarLink = nil
            frozenWidth = splitWidth ?? frozenWidth ?? detailWidth
        } else if active.isEmpty {
            frozenWidth = detailWidth
        }
        let id = UUID()
        active[edge] = id
        let finish = { @MainActor [weak self] in
            guard let self, self.active[edge] == id else { return }
            if edge == .sidebar { self.sidebarLink = nil }
            self.active[edge] = nil
            if self.active.isEmpty { self.frozenWidth = nil }
        }
        Task { [timeout] in
            try? await Task.sleep(for: timeout)
            finish()
        }
        return finish
    }

    func cancel() {
        sidebarLink = nil
        active.removeAll()
        frozenWidth = nil
    }

    func toggleSidebar() {
        let action = #selector(NSSplitViewController.toggleSidebar(_:))
        let finish = begin(.sidebar)
        let id = active[.sidebar]
        let minimum = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.0 : 0.15
        let monitor = SidebarMonitor(transitions: self, earliestRelease: CACurrentMediaTime() + minimum, finish: finish)
        guard let sidebarTarget, sidebarTarget.tryToPerform(action, with: nil) else {
            NSApp.sendAction(action, to: nil, from: nil)
            finish()
            return
        }
        // The action can synchronously resize the window, cancelling this hold.
        guard active[.sidebar] == id else { return }
        let link = sidebarTarget.displayLink(target: monitor, selector: #selector(SidebarMonitor.tick))
        sidebarLink = link
        link.add(to: .main, forMode: .common)
    }
}

/// A native toggle need not join the caller's animation group. Wait for actual
/// movement, then two unchanged display frames. The hold timeout covers a lost slide.
@MainActor final class SidebarMonitor: NSObject {
    private weak var transitions: PanelTransitions?
    private let earliestRelease: CFTimeInterval
    private let finish: @MainActor () -> Void
    private var width: CGFloat?
    private var stableFrames: Int?

    init(transitions: PanelTransitions, earliestRelease: CFTimeInterval, finish: @escaping @MainActor () -> Void) {
        self.transitions = transitions
        self.earliestRelease = earliestRelease
        self.finish = finish
        width = transitions.detailWidth
    }

    @objc func tick(_ link: CADisplayLink) {
        guard transitions != nil else { link.invalidate(); return }
        sample(at: CACurrentMediaTime())
    }

    func sample(at time: CFTimeInterval) {
        guard let current = transitions?.detailWidth else { return }
        if width != current {
            width = current
            stableFrames = 0
        } else if let frames = stableFrames {
            stableFrames = frames + 1
            if frames + 1 >= 2, time >= earliestRelease { finish() }
        }
    }
}

/// Send the native action up the detail's responder chain even when focus is in the toolbar.
struct SidebarActionTarget: NSViewRepresentable {
    let transitions: PanelTransitions
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        transitions.sidebarTarget = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

struct LibraryDetail<Content: View, Queue: View, Inspector: View>: View {
    var showInspector: Bool
    var showQueue: Bool
    let reduceMotion: Bool
    let content: Content
    let queue: Queue
    let inspector: Inspector

    let transitions: PanelTransitions
    private let panelWidth: CGFloat = 348
    private let minimumWidth: CGFloat = 520

    private enum Panel { case closed, queue, inspector }
    private var requested: Panel { showQueue ? .queue : showInspector ? .inspector : .closed }
    @State private var presented: Panel?

    var body: some View {
        let panel = presented ?? requested
        let reserved = panel == .closed ? 0 : panelWidth + 1 // includes the hairline
        let pageWidth = transitions.frozenWidth.map { max(minimumWidth, $0 - reserved) }
        HStack(spacing: 0) {
            GeometryReader { proxy in
                // Keep measuring the viewport. Releasing the observable width reflows the page
                // even if the last resize arrived several frames before animation completion.
                content.frame(width: pageWidth ?? proxy.size.width)
                    .frame(width: proxy.size.width, alignment: .trailing)
                    .clipped()
            }
            .frame(minWidth: minimumWidth)
            .animation(nil, value: panel)
            if panel == .queue {
                Hairline(vertical: true)
                    .zIndex(1)
                queue
                    .frame(width: panelWidth)
                    .clipped()
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    .zIndex(1)
            } else if panel == .inspector {
                Hairline(vertical: true)
                    .zIndex(1)
                inspector
                    .frame(width: panelWidth)
                    .clipped()
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    .zIndex(1)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { transitions.detailWidth = $0 }
        .onChange(of: requested, initial: true) { _, next in
            guard presented != nil, !reduceMotion else {
                presented = next
                return
            }
            let finish = transitions.begin(.panel)
            withAnimation(.easeInOut(duration: 0.22), completionCriteria: .removed) {
                presented = next
            } completion: {
                finish()
            }
        }
    }
}

/// Picks the content for the current sidebar item, search and album/artist pages. Pages you
/// navigate away from stay alive underneath (hidden), so going back returns to exactly where you
/// were: scroll position, sort and filters.
struct ContentRouter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let searching = !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty
        let path = model.path
        Group {
            if model.library.stats.tracks == 0 && model.library.scanProgress == nil && model.library.sources.isEmpty
                && model.library.streamedAccounts.isEmpty && !searching {
                EmptyLibraryView()
            } else {
                ZStack {
                    RouteLayer(visible: !searching && path.isEmpty) { root.id(model.sidebar) }
                    if searching {
                        RouteLayer(visible: path.isEmpty) {
                            // While TIDAL is on, search can look in its catalogue instead of the library.
                            VStack(spacing: 0) {
                                if model.streaming.tidalShown { SearchScopeBar() }
                                if model.streaming.tidalShown && model.searchTidal {
                                    TidalSearchResultsView(query: model.searchText)
                                } else {
                                    SearchResultsView(query: model.searchText)
                                }
                            }
                        }
                    }
                    ForEach(Array(path.enumerated()), id: \.offset) { index, route in
                        RouteLayer(visible: index == path.count - 1) { page(route) }
                    }
                }
            }
        }
        .background(Palette.window)
    }

    @ViewBuilder private var root: some View {
        switch model.sidebar {
        case .albums: AlbumsGridView(scope: .sidebar(.albums), isLibrary: true)
        case .artists: ArtistsView()
        case .songs: SongsView()
        case .genres: GenresView()
        case .recentlyAdded: AlbumsGridView(scope: .sidebar(.recentlyAdded), title: String(localized: "Recently Added"))
        case .favorites: FavoritesView()
        case .playlist(let id): PlaylistView(playlistID: id)
        case .source(let id): SourceView(sourceID: id)
        case .folder(let id, let path): FolderView(sourceID: id, path: path)
        }
    }

    @ViewBuilder private func page(_ route: DetailRoute) -> some View {
        switch route {
        case .album(let key): AlbumDetailView(albumKey: key).id(key)
        case .albumFamily(let key): AlbumFamilyDetailView(memberKey: key).id(key)
        case .artist(let name): ArtistDetailView(name: name).id(name)
        case .genre(let key): GenreDetailView(genreKey: key).id(key)
        case .tidalAlbum(let id): TidalAlbumView(albumID: id).id(id)
        case .tidalArtist(let id): TidalArtistView(artistID: id).id(id)
        }
    }
}

/// One page in the navigation stack: shown on top, or kept (hidden) underneath with its state.
private struct RouteLayer<Content: View>: View {
    let visible: Bool
    @ViewBuilder var content: Content

    var body: some View {
        content
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
    }
}

struct ErrorBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        if let message = model.player.lastError ?? model.library.lastError {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Palette.copper)
                Text(message).font(Typeface.ui(12)).foregroundStyle(Palette.text).lineLimit(2)
                Button("Dismiss") { dismiss() }.buttonStyle(QuietButtonStyle(compact: true))
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Palette.raised, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.copper.opacity(0.4)))
            .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
            .padding(.top, 12)
            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            .task(id: message) {
                // Spoken as it appears, and left up for VoiceOver users (who may not reach it in 8 s) until dismissed.
                AccessibilityNotification.Announcement(message).post()
                guard !voiceOver else { return }
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                dismiss()
            }
        }
    }

    private func dismiss() {
        withAnimation { model.player.clearError(); model.library.clearError() }
    }
}

struct EmptyLibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "hifispeaker.2")
                .font(.system(size: 44, weight: .ultraLight))
                .foregroundStyle(Palette.brass)
            Text("Your library is empty")
                .font(Typeface.serif(30))
                .foregroundStyle(Palette.text)
            if !model.library.filesOn {
                // The local library is off: adding folders would add nothing that shows.
                Text(LocalLibrarySwitch.emptyExplanation)
                    .font(Typeface.ui(13))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Palette.text2)
                    .lineSpacing(3)
                    .frame(maxWidth: 520)
                Button("Open Settings") { model.settingsTab = .library; openSettings() }
                    .buttonStyle(BrassButtonStyle())
                    .padding(.top, 6)
            } else {
            Text("Vespertine can look through this Mac for music, check each file's real format, and bring in\nyour hi-res and lossless albums. You can also add folders yourself.")
                .font(Typeface.ui(13))
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.text2)
                .lineSpacing(3)
            HStack(spacing: 12) {
                Button { model.showFindMusic = true } label: { Label("Find Music on This Mac…", systemImage: "sparkle.magnifyingglass") }
                    .buttonStyle(BrassButtonStyle())
                Button("Add Folder…") { model.presentImporter(.reference) }
                    .buttonStyle(QuietButtonStyle())
                Button("Connect to Server…") { model.showConnectServer = true }
                    .buttonStyle(QuietButtonStyle())
                Button("Import & Organize…") { model.presentImporter(.copyAndOrganize) }
                    .buttonStyle(QuietButtonStyle())
            }
            .padding(.top, 6)
            Text("FLAC · ALAC · WAV · AIFF · DSD · APE · WavPack · Opus · MP3 · AAC · and more")
                .font(Typeface.mono(10.5))
                .foregroundStyle(Palette.text3)
                .padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
