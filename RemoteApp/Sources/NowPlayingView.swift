//
// Vespertine Remote: what's playing, the transport, the position, and the volume (as the Mac allows it).
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI
import VespertinePhonePlayer
import VespertineRemoteClient
import VespertineRemoteProtocol

/// The player as it rises over the tabs on a phone: Now Playing in a sheet, with its own Play On and hand-off (a sheet
/// under it can't show them while it is up).
struct PlayerSheet: View {
    @Environment(RemoteAppModel.self) private var model
    let session: RemoteSession

    var body: some View {
        NowPlayingView(session: session, sheet: true)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationBackground(Palette.base)
            .handOff()
            .sheet(isPresented: Binding(get: { model.showingPlayOn }, set: { model.showingPlayOn = $0 })) {
                PlayOnView(session: session).withoutMiniPlayer()
            }
            .withoutMiniPlayer()
    }
}

struct NowPlayingView: View {
    @Environment(RemoteAppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    let session: RemoteSession
    /// Shown as the sheet that rises from the mini player (a phone): it has a button that closes it.
    var sheet = false
    @State private var feedback = CommandFeedback()
    @State private var scrub = Scrubber()
    @State private var showingLyrics = false
    @State private var showingPlayback = false
    @State private var showingQueue = false
    /// The queue is up as a sheet (where it can't take the cover's place).
    @State private var queueSheet = false

    private var player: PlayerState? { session.shownPlayer }

    var body: some View {
        GeometryReader { geometry in
            let wide = RemoteLayout.playerColumns(width: geometry.size.width, height: geometry.size.height, accessibilityText: typeSize.isAccessibilitySize)
            let tight = RemoteLayout.playerIsTight(height: geometry.size.height, columns: wide)
            let spacing = RemoteLayout.playerSpacing(tight: tight)
            // Stacked, the bar above the cover (close, Play On, more) takes its height from what the cover may have.
            let barHeight: CGFloat = wide ? 0 : RemoteLayout.playModeSwitchHeight(tight: tight)
            let side = RemoteLayout.coverSide(width: geometry.size.width, height: geometry.size.height - barHeight, columns: wide, tight: tight)
            // The queue comes where the cover is when there is room for it there; otherwise over the player.
            let queueInPlace = RemoteLayout.queueTakesCoversPlace(sheet: sheet, columns: wide, tight: tight, accessibilityText: typeSize.isAccessibilitySize)
            ScrollView {
                Group {
                    if wide {
                        HStack(alignment: .center, spacing: 32) {
                            cover.frame(width: side, height: side)
                            VStack(spacing: spacing.controls) {
                                topBar
                                controls(spacing: spacing.controls)
                            }
                        }
                    } else {
                        VStack(spacing: spacing.parts) {
                            // Where the music plays, the Mac or this device and through what: in sight before anything else,
                            // and one tap from changing it.
                            topBar.frame(maxWidth: RemoteLayout.controlsWidth(width: geometry.size.width))
                            ZStack {
                                if showingQueue && queueInPlace {
                                    QueuePanel(session: session)
                                        .frame(width: RemoteLayout.controlsWidth(width: geometry.size.width), height: side)
                                        .transition(reduceMotion ? .opacity : .scale(scale: 0.96).combined(with: .opacity))
                                } else {
                                    cover.frame(width: side, height: side)
                                        .transition(reduceMotion ? .opacity : .scale(scale: 0.96).combined(with: .opacity))
                                }
                            }
                            controls(spacing: spacing.controls)
                        }
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, tight ? 6 : 12)
                .frame(maxWidth: 1160)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            // What plays next, over the player where it can't take the cover's place. The sheet follows the queue and
            // the room there is: turned upright again it goes because the queue has its place back, and only a sheet
            // closed while it is the queue's place closes the queue.
            .sheet(isPresented: $queueSheet) {
                QueueView(session: session, sheet: true).withoutMiniPlayer()
            }
            .onChange(of: showingQueue && !queueInPlace, initial: true) { _, over in queueSheet = over }
            .onChange(of: queueSheet) { _, up in
                if !up, !queueInPlace { showingQueue = false }
            }
        }
        .background(backdrop)
        .accessibilityIdentifier("now-playing")
        .feedback(feedback)
        .onAppear {
            _ = session.phone?.readOutput?(.shown)
            // A launch straight to the lyrics, the queue or the playback controls (screenshots, UI tests): they open
            // over Now Playing.
            if model.startScreen == "lyrics" { model.startScreen = nil; showingLyrics = true }
            if model.startScreen == "playback" { model.startScreen = nil; showingPlayback = true }
            if model.startScreen == "queue", sheet { model.startScreen = nil; showingQueue = true }
        }
        .readsNowPlayingLyrics(model, session: session)
        // The song's lyrics, big, over a blur of its cover: the Mac's Lyrics window.
        .fullScreenCover(isPresented: $showingLyrics) { LyricsScreen(session: session) }
        .sheet(isPresented: $showingPlayback) {
            NavigationStack {
                PlaybackView(session: session)
                    .solidTopEdge()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingPlayback = false } } }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: player?.playback)
        .sensoryFeedback(.selection, trigger: player?.nowPlaying?.entry)
    }

    /// The cover's colours, far out of focus, over obsidian.
    private var backdrop: some View {
        ZStack {
            Palette.base
            ArtworkView(key: player?.nowPlaying?.track.artworkKey, size: 160, cornerRadius: 0, placeholder: false)
                .scaleEffect(1.6)
                .blur(radius: 70)
                .opacity(0.24)
            LinearGradient(colors: [Palette.base.opacity(0.15), Palette.base.opacity(0.9)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: player?.nowPlaying?.track.artworkKey)
        .accessibilityHidden(true)
    }

    /// Above the cover: the button that closes the player (a phone), where the music plays, and what else can be done
    /// with the song.
    private var topBar: some View {
        HStack(spacing: 8) {
            if sheet {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down").font(.body.weight(.semibold))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.text2)
                .accessibilityLabel(Text("Close"))
                .accessibilityIdentifier("player-close")
            } else {
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            PlayOnButton(session: session)
            Spacer(minLength: 0)
            moreMenu
        }
    }

    /// What is done less often: the song's album and artist, transitions, and Stop.
    private var moreMenu: some View {
        Menu {
            if let track = player?.nowPlaying?.track {
                if !track.albumKey.isEmpty {
                    Button { model.showInLibrary(.album(track)) } label: { Label("Go to Album", systemImage: "square.stack") }
                }
                if !track.artist.isEmpty {
                    Button { model.showInLibrary(.artist(track.artist)) } label: { Label("Go to Artist", systemImage: "music.mic") }
                }
                Divider()
            }
            if let transitions = player?.transitions {
                Toggle(isOn: Binding(get: { transitions }, set: { feedback.run(session, .setTransitions(on: $0)) })) {
                    Label("Transitions", systemImage: "arrow.triangle.merge")
                }
            }
            Button { feedback.run(session, .stop) } label: { Label("Stop", systemImage: "stop.fill") }
        } label: {
            Image(systemName: "ellipsis").font(.body.weight(.semibold))
                .frame(width: 44, height: 44).contentShape(Rectangle())
                .foregroundStyle(Palette.text2)
        }
        .disabled(!session.canControl)
        .accessibilityLabel(Text("More"))
        .accessibilityIdentifier("player-more")
    }

    /// The record or the flat cover: the same picture either way, and a tap anywhere on it switches between them. There is no
    /// button for it; VoiceOver gets the same switch as the element's action.
    private var cover: some View {
        Group {
            if model.settings.vinyl {
                VinylView(session: session)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
            } else {
                ArtworkView(key: player?.nowPlaying?.track.artworkKey, size: NowPlayingArt.flatSize, cornerRadius: 10)
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairlineStrong, lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.55), radius: 24, y: 14)
                    // The cover draws back a little while the music is paused, and comes forward when it plays.
                    .scaleEffect(player?.playback == .playing || reduceMotion ? 1 : 0.9)
                    .animation(reduceMotion ? nil : .spring(duration: 0.5, bounce: 0.25), value: player?.playback == .playing)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: switchCover)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("now-playing-art")
        .accessibilityLabel(Text(NowPlayingArt.label(vinyl: model.settings.vinyl)))
        .accessibilityValue(model.settings.vinyl ? VinylView.turningValue(turning: VinylView.isTurning(player, reduceMotion: reduceMotion)) : Text(verbatim: ""))
        .accessibilityHint(Text(NowPlayingArt.switchHint(vinyl: model.settings.vinyl)))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, switchCover)
        .accessibilityAction(named: Text(NowPlayingArt.switchHint(vinyl: model.settings.vinyl)), switchCover)
        .sensoryFeedback(.selection, trigger: model.settings.vinyl)
    }

    private func switchCover() {
        withAnimation(reduceMotion ? nil : .spring(duration: 0.45)) { model.settings.vinyl = NowPlayingArt.toggled(vinyl: model.settings.vinyl) }
    }

    private func controls(spacing: CGFloat) -> some View {
        VStack(spacing: spacing) {
            titles
            scrubber
            transport
            volume
            if let preparing = session.phone?.playback.preparing {
                Label(PlayTarget.preparing(preparing.kind, progress: preparing.progress, share: session.isShare), systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption).foregroundStyle(Palette.brass)
                    .accessibilityIdentifier("converting")
                // A DSD song that is being made PCM says why, while it is.
                if case .dsdAsPCM(let reason?) = preparing.kind {
                    Text(verbatim: PlayTarget.pcmReason(reason)).font(.caption).foregroundStyle(Palette.text2)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("dsd-as-pcm-reason")
                }
            } else if let reason = session.phone?.playback.dsdAsPCM {
                // And while it plays: nothing falls back to PCM without a word.
                Text(verbatim: PlayTarget.dsdAsPCM + " · " + PlayTarget.pcmReason(reason)).font(.caption).foregroundStyle(Palette.text2)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("dsd-as-pcm")
            }
            if let waiting = player?.waitingFor {
                Text("Waiting for “\(waiting)” to connect").font(.caption).foregroundStyle(Palette.copper)
            }
            if let error = player?.error, !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            shortcuts
        }
        .frame(maxWidth: 560)
    }

    @ViewBuilder private var titles: some View {
        if let track = player?.nowPlaying?.track {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title).font(.serif(.title2, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(2)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("player-title")
                        // The artist in brass, as the Mac has it; a tap goes to the artist, and the album's name to the album.
                        Button { model.showInLibrary(.artist(track.artist)) } label: {
                            Text(track.artist).font(.subheadline.weight(.medium)).foregroundStyle(Palette.brass)
                                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(Text("Go to Artist"))
                        .accessibilityIdentifier("player-artist")
                        if !track.album.isEmpty {
                            Button { model.showInLibrary(.album(track)) } label: {
                                Text(track.album).font(.subheadline).foregroundStyle(Palette.text2)
                                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(Text("Go to Album"))
                            .accessibilityIdentifier("player-album")
                        }
                    }
                    Spacer(minLength: 8)
                    if let id = track.id {
                        Button {
                            feedback.run(session, .setFavorite(ids: [id], on: !track.favorite))
                        } label: {
                            Image(systemName: track.favorite ? "heart.fill" : "heart")
                                .font(.title3)
                                .foregroundStyle(track.favorite ? Palette.brass : Palette.text2)
                                .frame(width: 44, height: 44, alignment: .trailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(track.favorite ? Text("Remove from Favorites") : Text("Add to Favorites"))
                        .sensoryFeedback(.success, trigger: track.favorite)
                    }
                }
                signalPath(track)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(spacing: 6) {
                Text("Nothing playing").font(.serif(.title3)).foregroundStyle(Palette.text2)
                Text("Choose something in the Library.").font(.footnote).foregroundStyle(Palette.text3)
            }
        }
    }

    /// The signal path, as the Mac's badge says it: what the file is, what the DAC receives, and where it plays.
    private func signalPath(_ track: TrackSummary) -> some View {
        FlowLayout(spacing: 6, lineSpacing: 6) { signalChips(track, output: true) }
        .padding(.top, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func signalChips(_ track: TrackSummary, output: Bool) -> some View {
        Chip(text: track.format)
        if let signal = player?.signal {
            Badge(text: signal.badge, kind: .verdict(bitPerfect: signal.bitPerfect))
            if !signal.deviceFormat.isEmpty, !track.format.hasSuffix(signal.deviceFormat) {
                Chip(text: "→ " + signal.deviceFormat)
            }
        }
        // Away from normal speed it says so, and a tap opens the controls: a song at a speed nobody remembers choosing sounds like a fault.
        if output, let speed = player?.speed {
            Button { showingPlayback = true } label: { Chip(text: PlaybackWords.speed(speed), highlighted: true) }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Speed"))
                .accessibilityValue(Text(verbatim: PlaybackWords.spokenSpeed(speed)))
                .accessibilityIdentifier("speed-chip")
        }
        // A timer that is running shows its countdown; a tap opens the controls.
        if output, let deadline = session.phone?.playback.sleepDeadline {
            Button { showingPlayback = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: "moon.zzz")
                    Text(deadline, style: .timer).monospacedDigit()
                }
                .font(.signal(.caption2).weight(.medium)).foregroundStyle(Palette.brassHi)
                // The badge's shape, as the facts beside it have.
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background(Palette.brass.opacity(0.10), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.brass.opacity(0.40), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Sleep Timer"))
            .accessibilityIdentifier("sleep-chip")
        } else if output, session.phone?.playback.sleepMode == .endOfSong {
            Button { showingPlayback = true } label: {
                Image(systemName: "moon.zzz").font(.caption2).foregroundStyle(Palette.brassHi)
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(Palette.brass.opacity(0.10), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.brass.opacity(0.40), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Sleep Timer"))
            .accessibilityValue(Text("End of Song"))
        }
        if output, let name = player?.output {
            Label(name, systemImage: "hifispeaker").font(.caption2).foregroundStyle(Palette.text3).lineLimit(1)
        }
        // Where this device's songs come from right now: the Mac over the home network or Tailscale, or this device itself.
        if output, session.phone != nil, let source = Self.source(reach: session.reach, connected: session.isConnected, demo: session.isDemo,
                                                                  share: session.isShare ? model.shareStatus?.reachable ?? true : nil, folder: session.isFolder) {
            Label(source, systemImage: "arrow.down.left.circle").font(.caption2).foregroundStyle(Palette.text3).lineLimit(1)
                .accessibilityLabel(Text("Songs arrive over: \(source)"))
        }
    }

    private var scrubber: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = max(player?.duration ?? 0, 0)
            let position = max(0, scrub.shown(position: player?.expectedPosition(at: context.date) ?? 0))
            VStack(spacing: 2) {
                BrassSlider(value: Binding(get: { min(position, duration) }, set: { scrub.drag(to: min($0, duration)) }),
                       in: 0...max(duration, 1), onEditingChanged: { editing in
                    if !editing { scrub.end() }
                })
                .disabled(duration <= 0 || !session.canControl)
                .accessibilityLabel(Text("Position"))
                .accessibilityValue(Text("\(formatTime(position)) of \(formatTime(duration))"))
                .accessibilityIdentifier("position")
                HStack {
                    Text(formatTime(position))
                    Spacer()
                    Text("-" + formatTime(max(duration - position, 0)))
                }
                .font(.signal(.caption2)).foregroundStyle(Palette.text2)
                .accessibilityHidden(true)
            }
        }
        .playbackDirection()
        .onAppear { scrub.commit = { [session, feedback] target in feedback.run(session, .seek(seconds: target)) } }
        // The player's word on where the song is lets go of the knob once it is where the finger put it.
        .onChange(of: player?.position) { _, _ in
            if let player { scrub.reported(position: player.expectedPosition(at: Date())) }
        }
        // Another song: a place in the last one means nothing in this one.
        .onChange(of: player?.nowPlaying?.entry) { _, _ in scrub.expire() }
    }

    /// Shuffle, previous, play, next, repeat: the Mac's transport, in its order.
    private var transport: some View {
        HStack(spacing: 0) {
            modeButton("shuffle", on: player?.shuffle == true, label: Text("Shuffle")) {
                .setShuffle(on: !(player?.shuffle ?? false))
            }
            Spacer(minLength: 0)
            HStack(spacing: 20) {
                Button { feedback.run(session, .previous) } label: {
                    Image(systemName: "backward.end.fill").frame(width: 56, height: 56).contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Previous"))
                Button { feedback.run(session, .playPause) } label: {
                    PlayPauseFace(playing: player?.playback == .playing, loading: player?.loading == true)
                }
                .accessibilityLabel(player?.playback == .playing ? Text("Pause") : Text("Play"))
                Button { feedback.run(session, .next) } label: {
                    Image(systemName: "forward.end.fill").frame(width: 56, height: 56).contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Next"))
            }
            .font(.title)
            .foregroundStyle(Palette.text)
            Spacer(minLength: 0)
            modeButton(player?.repeatMode == .one ? "repeat.1" : "repeat", on: !(player?.repeatMode == .off || player == nil), label: Text("Repeat"),
                       value: Self.repeatValue(player?.repeatMode ?? .off)) {
                .setRepeat(mode: Self.nextRepeat(after: player?.repeatMode ?? .off))
            }
        }
        .buttonStyle(.plain)
        .disabled(!session.canControl)
        .opacity(session.canControl ? 1 : 0.5)
        .playbackDirection()
    }

    private func modeButton(_ symbol: String, on: Bool, label: Text, value: Text? = nil, command: @escaping () -> RemoteCommand) -> some View {
        Button { feedback.run(session, command()) } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.body.weight(.medium)).foregroundStyle(on ? Palette.brassHi : Palette.text2)
                // On is also a dot under the symbol, not only a colour.
                Circle().fill(on ? Palette.brassHi : .clear).frame(width: 3, height: 3)
            }
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityValue(value ?? (on ? Text("On") : Text("Off")))
    }

    /// Under the volume: the song's lyrics, what plays next, and this device's playback controls.
    private var shortcuts: some View {
        HStack(spacing: 0) {
            if let track = player?.nowPlaying?.track, model.lyrics.hasLyrics(track) {
                shortcut("quote.bubble", label: Text("Lyrics"), id: "lyrics-button") { showingLyrics = true }
            }
            // A second tap puts the cover back (the queue as a sheet has its own Done).
            shortcut("list.bullet", label: Text("Queue"), id: "queue-button", on: showingQueue) {
                withAnimation(reduceMotion ? nil : .spring(duration: 0.4)) { showingQueue.toggle() }
            }
            // Speed, the equalizer, the sleep timer and crossfade are this device's: there while it plays.
            if session.phone != nil {
                shortcut("slider.horizontal.3", label: Text("Playback"), id: "playback-button") { showingPlayback = true }
            }
        }
        .buttonStyle(.plain)
    }

    /// `on`: what the button brings is showing (brass, with the dot the shuffle and repeat buttons have); nil for a
    /// button that only opens something.
    private func shortcut(_ symbol: String, label: Text, id: String, on: Bool? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.body.weight(.medium)).foregroundStyle(on == true ? Palette.brassHi : Palette.text2)
                // On is also a dot under the symbol, not only a colour.
                Circle().fill(on == true ? Palette.brassHi : .clear).frame(width: 3, height: 3)
            }
            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(on == true ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    /// What Now Playing says while the Mac turns a song into a form this device can play (DSD, WavPack, Vorbis and the like),
    /// with how far along it is when the Mac knows.
    static func converting(progress: Double?) -> String {
        guard let progress, progress > 0 else { return String(localized: "Converting on the Mac…", comment: "Now Playing on the iPhone: the Mac is converting the song before it can send it.") }
        let percent = min(max(progress, 0), 1).formatted(.percent.precision(.fractionLength(0)))
        return String(localized: "Converting on the Mac… \(percent)", comment: "Now Playing on the iPhone: the Mac is converting the song; %@ is how far along, e.g. “42%”.")
    }

    /// The network this device's songs arrive over, in a word or two; nil for the demo. `share`: the songs come from
    /// an SMB share this device reads itself, and whether it answers (nil: they come from a Mac).
    /// `folder`: that share is a folder on this device.
    static func source(reach: RemoteSession.Reach?, connected: Bool, demo: Bool, share: Bool? = nil, folder: Bool = false) -> String? {
        if demo { return nil }
        if let share, folder {
            return share && connected ? String(localized: "Folder", comment: "On the iPhone or iPad: a folder of music on the device itself (chosen in the Files app). Used as a row label, a section title and, in Now Playing, as where the song's bytes come from.")
                                      : String(localized: "On this device", comment: "Now Playing on the iPhone: the song plays from a copy kept on the device; the Mac isn't connected.")
        }
        if let share {
            return share && connected ? String(localized: "SMB share", comment: "Now Playing on the iPhone: where the song's bytes come from: a network folder (SMB share) the iPhone reads itself, with no Mac. “SMB” is the file-sharing protocol; keep it.")
                                      : String(localized: "On this device", comment: "Now Playing on the iPhone: the song plays from a copy kept on the device; the Mac isn't connected.")
        }
        guard connected, let reach else { return String(localized: "On this device", comment: "Now Playing on the iPhone: the song plays from a copy kept on the device; the Mac isn't connected.") }
        return reachName(reach)
    }

    static func reachName(_ reach: RemoteSession.Reach) -> String {
        switch reach {
        case .sameNetwork: String(localized: "Home network", comment: "How the iPhone reaches the Mac: on the Mac's own network.")
        case .tailscale: String(localized: "Tailscale", comment: "How the iPhone reaches the Mac: over Tailscale, a VPN. A product name.")
        case .elsewhere: String(localized: "Another network", comment: "How the iPhone reaches the Mac: over some other address or VPN.")
        }
    }

    static func nextRepeat(after mode: RepeatModeValue) -> RepeatModeValue {
        switch mode {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }

    static func repeatValue(_ mode: RepeatModeValue) -> Text {
        switch mode {
        case .off: Text("Off")
        case .all: Text("All")
        case .one: Text("One Song")
        }
    }

    @ViewBuilder private var volume: some View {
        if let volume = player?.volume {
            switch volume.route {
            case .fixed where session.phone != nil:
                DeviceVolumeRow(reported: volume.level,
                                onDAC: session.phone.map { DoPGate.level($0.output, dacs: $0.dopDACs) == .dac } ?? false)
            case .fixed:
                Label("Fixed volume: set the level on your amplifier or DAC", systemImage: "speaker.slash")
                    .font(.caption).foregroundStyle(Palette.text2)
            case .hardware, .software:
                HStack(spacing: 12) {
                    Button { feedback.run(session, .volume(action: .mute)) } label: {
                        Image(systemName: volume.muted ? "speaker.slash.fill" : "speaker.fill")
                            .frame(width: 36, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(volume.muted ? Text("Unmute") : Text("Mute"))
                    if let level = volume.level {
                        // Sent while it moves (the newest level only), and shown where the finger put it until the Mac agrees.
                        BrassSlider(value: Binding(get: { session.volume.shown(reported: level) }, set: { session.volume.drag(to: $0) }), in: 0...1, tint: Palette.text2,
                                    onEditingChanged: { editing in if !editing { session.volume.end() } })
                        .accessibilityLabel(Text("Volume"))
                        Image(systemName: "speaker.wave.3.fill").foregroundStyle(Palette.text3).accessibilityHidden(true)
                    } else {
                        Spacer()
                        Button { feedback.run(session, .volume(action: .down)) } label: {
                            Image(systemName: "minus").frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel(Text("Volume Down"))
                        Button { feedback.run(session, .volume(action: .up)) } label: {
                            Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel(Text("Volume Up"))
                    }
                }
                .font(.footnote)
                .foregroundStyle(Palette.text2)
                .buttonStyle(.plain)
                .disabled(!session.isConnected)
            }
        }
    }
}
