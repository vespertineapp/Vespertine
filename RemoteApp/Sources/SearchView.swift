//
// Vespertine Remote: Search, a tab of its own: the field is always in sight, and what the library finds is listed in the
// groups the Mac's own search shows. Before anything is typed, the genres are there to browse.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI
import VespertineRemoteClient
import VespertineRemoteProtocol

/// What Search shows for what is typed.
nonisolated enum SearchRules {
    /// The words to look for: what was typed without the spaces around it; nil when that is nothing.
    static func query(_ typed: String) -> String? {
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? nil : words
    }
}

struct SearchView: View {
    @Environment(RemoteAppModel.self) private var model
    let session: RemoteSession
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Group {
                if let query = SearchRules.query(text) {
                    SearchPage(session: session, text: query)
                } else {
                    GenresGrid(session: session, titled: false)
                }
            }
            .obsidianBackground()
            .navigationTitle("Search")
            .screenTitleStyle()
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Songs, artists, albums"))
            .autocorrectionDisabled()
            .onAppear {
                #if DEBUG
                if model.startScreen == "search" { text = "Harbor"; model.startScreen = nil }
                #endif
            }
        }
        .accessibilityIdentifier("search")
    }
}
