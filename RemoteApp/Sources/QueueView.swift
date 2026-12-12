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
    /// Shown over the player (a phone), with Done; on an iPad it is a page of the sidebar.
    var sheet = false
    @State private var feedback = CommandFeedback()

    var body: some View {
        NavigationStack {
            List {
                if let queue = session.shownQueue {
                    if let current = queue.current {
                        Section("Now Playing") { row(current) }
                    }
                    if !queue.playingNext.isEmpty {
                        Section("Playing Next") {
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
                            Text(queue.playingNext.isEmpty ? "Up Next" : "Continue Playing")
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
                    .accessibilityIdentifier("queue-notice")
                }
            }
            .obsidianList()
            .accessibilityIdentifier("queue-list")
            .navigationTitle("Queue").screenTitleStyle()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear") { feedback.run(session, .clearUpcoming) }
                        .disabled((session.shownQueue?.playingNext.isEmpty ?? true) && (session.shownQueue?.continuing.isEmpty ?? true))
                }
                if sheet {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }.accessibilityIdentifier("queue-done")
                    }
                }
            }
            .feedback(feedback)
        }
    }

    private func row(_ item: QueueItem) -> some View {
        Button { feedback.run(session, .jump(entry: item.entry)) } label: {
            MediaRow(title: item.track.title, subtitle: item.track.artist) {
                ArtworkView(key: item.track.artworkKey, size: 120, cornerRadius: 4).frame(width: 44)
            } trailing: {
                Text(formatTime(item.track.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("queue-row")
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
