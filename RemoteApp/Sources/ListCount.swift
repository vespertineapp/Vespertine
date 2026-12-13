//
// Vespertine Remote: the small line under a list's title that says how much is in it ("18 artists"), in the signal
// face, as the Mac's pages have under theirs.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI

/// What a list says about how much is in it.
nonisolated enum ListCount {
    enum Kind: Sendable { case albums, artists, songs, genres, playlists }

    /// The line, or nil when there is nothing true to say yet: before the library has answered, and for an empty list
    /// (the page says that itself). `shown` is how many are listed while a search narrows the list.
    static func line(_ kind: Kind, total: Int?, shown: Int? = nil) -> String? {
        guard let total, total > 0 else { return nil }
        switch kind {
        case .albums: return String(localized: "\(total) albums")
        case .artists:
            if let shown, shown < total { return String(localized: "\(shown) of \(total) artists") }
            return String(localized: "\(total) artists")
        case .songs: return String(localized: "\(total) songs")
        case .genres: return String(localized: "\(total) genres")
        case .playlists: return String(localized: "\(total) playlists")
        }
    }
}

/// The line itself: over a list's first rows (as their section's header) or at the top of a grid. Nothing while there
/// is nothing to say.
struct CountLine: View {
    let text: String?
    @Environment(\.horizontalSizeClass) private var sizeClass

    init(_ text: String?) { self.text = text }

    var body: some View {
        if let text {
            Text(verbatim: text)
                .font(.signal(.caption))
                .foregroundStyle(Palette.text3)
                .textCase(nil)
                // From the title's own edge, close under it, as on the Mac: not set in with the rows' words.
                // In a wide window the title is in the bar, and the line needs air under the bar instead.
                .listRowInsets(EdgeInsets(top: sizeClass == .regular ? 14 : 0, leading: 0, bottom: 8, trailing: 0))
                .accessibilityIdentifier("count-line")
        }
    }
}

/// The line at the top of a grid of covers, from the grid's leading edge.
struct GridCountLine: View {
    let text: String?
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if text != nil {
            CountLine(text)
                .frame(maxWidth: 1200, alignment: .leading)
                .padding(.horizontal)
                .padding(.top, sizeClass == .regular ? 14 : 0)
                .frame(maxWidth: .infinity)
        }
    }
}
