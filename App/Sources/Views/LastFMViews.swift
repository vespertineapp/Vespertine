//
// Vespertine: Settings › Online › Last.fm.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import SwiftUI
import VespertineLastFM

/// Always in Settings. Without an API key it asks for one (the listener's own, from last.fm/api/accounts); with one it
/// connects through the browser, then shows what is sent and how the queue stands (docs/LASTFM.md).
struct LastFMSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var apiKey = ""
    @State private var secret = ""
    @State private var changingKey = false

    var body: some View {
        @Bindable var s = model.settings
        let lastFM = model.player.lastFM
        let status = lastFM.status
        Section {
            if !lastFM.hasKey || changingKey {
                keyFields(lastFM)
            } else {
                accountRows(lastFM, status, $s.lastFMScrobble, $s.lastFMNowPlaying)
            }
        } header: {
            Text("Last.fm")
        } footer: {
            Text("A song counts once you’ve heard half of it or four minutes of it, and only if it’s longer than 30 seconds. Vespertine never sees your Last.fm password: you approve it on last.fm.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func accountRows(_ lastFM: LastFMModel, _ status: LastFMStatus, _ scrobble: Binding<Bool>, _ nowPlaying: Binding<Bool>) -> some View {
        switch status.account {
        case .connected(let user):
            HStack {
                Text("Signed in as \(user)")
                Spacer()
                if let url = lastFM.profileURL { Link("View profile on Last.fm", destination: url) }
                Button("Sign Out") { lastFM.disconnect() }
            }
            Toggle("Scrobble what I play", isOn: scrobble)
            Toggle("Show what’s playing now", isOn: nowPlaying)
                .disabled(!scrobble.wrappedValue)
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
                Text(lastFM.signInKeyProblem.map(keyMessage) ?? String(localized: "Couldn’t connect to Last.fm. Try again."))
                    .font(.caption).foregroundStyle(lastFM.signInKeyProblem == nil ? Color.secondary : Color.red)
            }
            keyLine(lastFM)
        }
    }

    /// Which key is in use, and the way to change it. Shown while not connected: an account belongs to the key that made it.
    @ViewBuilder private func keyLine(_ lastFM: LastFMModel) -> some View {
        HStack {
            if lastFM.keySource == .own, let key = lastFM.activeKey {
                Text("Using your API key \(key.maskedKey)").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Using the API key built into this version of Vespertine").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(lastFM.keySource == .own ? "Change Key…" : "Use My Own Key…") {
                apiKey = lastFM.keySource == .own ? lastFM.activeKey?.apiKey ?? "" : ""
                secret = lastFM.keySource == .own ? lastFM.activeKey?.secret ?? "" : ""
                lastFM.dismissKeyProblem()
                changingKey = true
            }
            .controlSize(.small)
            .disabled(lastFM.isSigningIn)
        }
    }

    /// The two fields, and how to get the values: Vespertine ships no key of its own.
    @ViewBuilder private func keyFields(_ lastFM: LastFMModel) -> some View {
        Text("Last.fm needs an API key of your own. A key you already have works. A new one needs Last.fm Pro when you make it, and keeps scrobbling after Pro ends. Any name will do, and the callback can stay empty. Paste the API key and the shared secret below. ListenBrainz, below, is free.")
            .font(.caption).foregroundStyle(.secondary)
        Link("Show your Last.fm API keys…", destination: LastFMKeyPage.existing)
        Link("Create a Last.fm API key…", destination: LastFMKeyPage.create)
        TextField("API key", text: $apiKey, prompt: Text("API key"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
        SecureField("Shared secret", text: $secret, prompt: Text("Shared secret"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
        HStack {
            Button("Save & Verify") {
                Task {
                    if await lastFM.saveKey(apiKey: apiKey, secret: secret) {
                        changingKey = false
                        apiKey = ""
                        secret = ""
                    }
                }
            }
            .disabled(lastFM.keyEntry == .checking || apiKey.isEmpty || secret.isEmpty)
            if lastFM.keyEntry == .checking {
                ProgressView().controlSize(.small)
                Text("Checking with Last.fm…").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if lastFM.keySource == .own {
                Button("Remove Key") {
                    Task { await lastFM.removeKey(); changingKey = false; apiKey = ""; secret = "" }
                }
                .disabled(lastFM.keyEntry == .checking)
            }
            if changingKey {
                Button("Cancel") { lastFM.dismissKeyProblem(); changingKey = false; apiKey = ""; secret = "" }
                    .disabled(lastFM.keyEntry == .checking)
            }
        }
        if let line = entryLine(lastFM.keyEntry) { Text(line).font(.caption).foregroundStyle(.red) }
        Text("Your key and secret are kept in the macOS Keychain and sent only to Last.fm.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func entryLine(_ entry: LastFMKeyEntry) -> String? {
        switch entry {
        case .idle, .checking: nil
        case .notEntered: String(localized: "Enter both the API key and the shared secret, each as one piece without spaces.")
        case .notSaved: String(localized: "Couldn’t save the key to the keychain")
        case .rejected(let check): keyMessage(check)
        }
    }

    private func keyMessage(_ check: LastFMKeyCheck) -> String {
        switch check {
        case .valid: ""
        case .invalidKey: String(localized: "Last.fm doesn’t know this API key. Check that you copied all of it.")
        case .invalidSecret: String(localized: "Last.fm didn’t accept the shared secret. Check that it belongs to this API key.")
        case .suspended: String(localized: "Last.fm has suspended this API key.")
        case .busy: String(localized: "Last.fm is busy right now. Try again in a minute.")
        case .unreachable: String(localized: "Couldn’t reach Last.fm to check the key. Check your connection and try again.")
        case .refused(let words): String(localized: "Last.fm refused the key: \(words)")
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

enum LastFMKeyPage {
    /// The keys a listener already has, with their shared secrets. Since 1 December 2026 Last.fm makes new keys only for Pro
    /// subscribers, while a key made before keeps scrobbling without Pro.
    static let existing = URL(string: "https://www.last.fm/api/accounts")!
    /// Where a listener makes the API key and shared secret (Last.fm Pro is needed at that moment).
    static let create = URL(string: "https://www.last.fm/api/account/create")!
}
