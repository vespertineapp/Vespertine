//
// Vespertine Remote: the Mac's queue: playing now, playing next, and what continues after.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI
import VespertineRemoteClient
import VespertineRemoteProtocol

struct QueueView: View {
    @Environment(\.dismiss) private var dismiss
    let session: RemoteSession
    /// Shown over the player (a phone that has no room for it in the cover's place), with Done; on an iPad it is a
    /// page of the sidebar.
    var sheet = false
    @State private var feedback = CommandFeedback()

    var body: some View {
        NavigationStack {
            QueueList(session: session, feedback: feedback)
                .obsidianList()
                .navigationTitle("Queue").screenTitleStyle()
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { EditButton() }
                    ToolbarItem(placement: .topBarTrailing) { QueueClearButton(session: session, feedback: feedback) }
                    if sheet {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { dismiss() }.accessibilityIdentifier("queue-done")
                        }
                    }
                }
                .feedback(feedback)
        }
    }
}

/// The queue where the cover was, in the player on a phone: the song stays under it with the transport, and the Queue
/// button that brought it puts the cover back.
struct QueuePanel: View {
    let session: RemoteSession
    @State private var feedback = CommandFeedback()
    @State private var editMode = EditMode.inactive

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                SectionLabel("Queue")
                Spacer(minLength: 0)
                EditButton()
                QueueClearButton(session: session, feedback: feedback)
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            Rectangle().fill(Palette.hairlineStrong).frame(height: 0.5).accessibilityHidden(true)
            QueueList(session: session, feedback: feedback, inPlace: true)
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
        }
        .environment(\.editMode, $editMode)
        .background(Palette.surface.opacity(0.78))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairlineStrong, lineWidth: 0.5))
        .feedback(feedback)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("queue-panel")
    }
}

/// Clear: what plays next and what continues go; the song that plays stays.
struct QueueClearButton: View {
    let session: RemoteSession
    let feedback: CommandFeedback

    var body: some View {
        Button("Clear") { feedback.run(session, .clearUpcoming) }
            .disabled((session.shownQueue?.playingNext.isEmpty ?? true) && (session.shownQueue?.continuing.isEmpty ?? true))
            .accessibilityIdentifier("queue-clear")
    }
}

/// The queue's rows: playing now, playing next, and what continues after.
struct QueueList: View {
    let session: RemoteSession
    let feedback: CommandFeedback
    /// In the cover's place in the player: rows on the panel's own ground, not on cards.
    var inPlace = false

    var body: some View {
        List {
            Group {
                if let queue = session.shownQueue {
                    // In the cover's place the song that plays is named right under the panel, with the transport: the
                    // panel is for what follows it (and shows the song only when nothing does, rather than nothing).
                    if let current = queue.current, QueueNotice.listsCurrent(inPlace: inPlace, upcoming: queue.playingNext.count + queue.continuing.count) {
                        Section(label: "Now Playing") { row(current, current: true) }
                    }
                    if !queue.playingNext.isEmpty {
                        Section(label: "Playing Next") {
                            ForEach(queue.playingNext, id: \.entry) { row($0) }
                                .onDelete { remove(queue.playingNext, $0) }
                                .onMove { move(queue.playingNext, from: $0, to: $1) }
                        }
                    }
                    if !queue.continuing.isEmpty {
                        Section {
                            ForEach(queue.continuing, id: \.entry) { row($0) }
                                .onDelete { remove(queue.continuing, $0) }
                                .onMove { move(queue.continuing, from: $0, to: $1) }
                        } header: {
                            SectionLabel(queue.playingNext.isEmpty ? "Up Next" : "Continue Playing")
                        } footer: {
                            if queue.continuingTotal > queue.continuing.count {
                                Text("And \(queue.continuingTotal - queue.continuing.count) more")
                            }
                        }
                    }
                    if queue.current == nil && queue.playingNext.isEmpty && queue.continuing.isEmpty {
                        Text("The queue is empty.").font(.serif(.title3)).foregroundStyle(Palette.text2)
                            .frame(maxWidth: .infinity).padding(.vertical, 36)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .accessibilityIdentifier("queue-empty")
                    }
                } else {
                    // No queue to show: a library that isn't connected says so, rather than a spinner that never ends.
                    Group {
                        switch QueueNotice.shown(hasQueue: false, connected: session.isConnected) {
                        case .notConnected: Text("Not connected").font(.serif(.title3)).foregroundStyle(Palette.text2)
                        default: ProgressView()
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 36)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("queue-notice")
                }
            }
            .listRowBackground(inPlace ? Color.clear : nil)
        }
        .environment(\.defaultMinListHeaderHeight, inPlace ? 30 : 0)
        .contentMargins(.top, inPlace ? 0 : nil, for: .scrollContent)
        .accessibilityIdentifier("queue-list")
    }

    /// A song in the queue; the one that plays is the brass row with its bars, as in every other list.
    private func row(_ item: QueueItem, current: Bool = false) -> some View {
        let playing = current && session.shownPlayer?.playback == .playing
        return Button { feedback.run(session, .jump(entry: item.entry)) } label: {
            MediaRow(title: item.track.title, subtitle: item.track.artist, titleStyle: current ? Palette.brassHi : nil) {
                ArtworkView(key: item.track.artworkKey, size: 120, cornerRadius: 4).frame(width: 44)
                    .overlay {
                        if current {
                            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.black.opacity(0.55))
                            PlayingBars(moving: playing)
                        }
                    }
            } trailing: {
                Text(formatTime(item.track.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("queue-row")
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    private func remove(_ items: [QueueItem], _ offsets: IndexSet) {
        feedback.run(session, .removeFromQueue(entries: offsets.map { items[$0].entry }))
    }

    private func move(_ items: [QueueItem], from offsets: IndexSet, to destination: Int) {
        let moving = offsets.map { items[$0].entry }
        let before = destination < items.count ? items[destination].entry : nil
        feedback.run(session, .moveInQueue(entries: moving, before: before))
    }
}
