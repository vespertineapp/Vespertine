//
// Vespertine: Settings › Online › Last.fm.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import SwiftUI
import VespertineLastFM

/// Connect through the browser, then what is sent and how the queue stands. Settings shows it only in a build with the
/// Last.fm application key (docs/LASTFM.md).
struct LastFMSettingsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var s = model.settings
        let lastFM = model.player.lastFM
        let status = lastFM.status
        Section {
            switch status.account {
            case .connected(let user):
                HStack {
                    Text("Signed in as \(user)")
                    Spacer()
                    if let url = lastFM.profileURL { Link("View profile on Last.fm", destination: url) }
                    Button("Sign Out") { lastFM.disconnect() }
                }
                Toggle("Scrobble what I play", isOn: $s.lastFMScrobble)
                Toggle("Show what’s playing now", isOn: $s.lastFMNowPlaying)
                    .disabled(!s.lastFMScrobble)
                LabeledContent("Waiting to send") {
                    if status.queued == 0 { Text("None") } else { Text(status.queued.formatted()) }
                }
                if let line = problemLine(status) { Text(line).font(.caption).foregroundStyle(.secondary) }
            case .awaitingApproval:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Waiting for you to approve Vespertine in your browser…")
                    Spacer()
                    Button("Cancel") { lastFM.cancelConnect() }
                }
            case .signedOut:
                HStack {
                    Button("Connect to Last.fm…") { lastFM.connect() }
                        .disabled(!lastFM.ready)
                    Spacer()
                }
                if status.problem == .sessionExpired {
                    Text("Last.fm no longer accepts the saved sign-in. Connect again to keep scrobbling. The songs still waiting are kept.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if lastFM.signInFailed {
                    Text("Couldn’t connect to Last.fm. Try again.").font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Last.fm")
        } footer: {
            Text("A song counts once you’ve heard half of it or four minutes of it, and only if it’s longer than 30 seconds. Vespertine never sees your Last.fm password: you approve it on last.fm.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func problemLine(_ status: LastFMStatus) -> String? {
        switch status.problem {
        case .unreachable: String(localized: "Last.fm isn’t answering. Vespertine tries again by itself.")
        case .rateLimited: String(localized: "Last.fm asked Vespertine to slow down. It tries again by itself.")
        case .applicationRejected: String(localized: "Last.fm turned this version of Vespertine away, so nothing is sent for now.")
        case .sessionExpired, nil: nil
        }
    }
}
