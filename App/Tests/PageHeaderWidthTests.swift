// Vespertine: a page's header fits its column at the smallest window, in every language.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import Testing
@testable import Vespertine

@Suite("Page header width") @MainActor
struct PageHeaderWidthTests {
    /// The Albums page in German at the smallest window: a 530-point column, and a sort control, the display picker,
    /// Shuffle and Play that together are wider than the column even below the title. Their sizes are those measured there.
    private func header() -> some View {
        PageHeader(title: "Alben", meta: "17 Alben · 17 Editionen · 61 Titel · 1,89 GB") {
            Color.red.frame(width: 288, height: 24)
            Color.green.frame(width: 24, height: 24)
            Color.blue.frame(width: 100, height: 32)
            Color.yellow.frame(width: 132, height: 32)
        }
    }

    @Test("Controls too wide for the column take two rows instead of pushing the page out of it")
    func narrowColumn() {
        let host = NSHostingController(rootView: header())
        let size = host.sizeThatFits(in: CGSize(width: 530, height: 10_000))
        #expect(size.width <= 530, "the header asks for \(size.width) points in a 530-point column")
    }

    @Test("Where there is room the controls stay one row beside the title")
    func wideColumn() {
        let host = NSHostingController(rootView: header())
        let wide = host.sizeThatFits(in: CGSize(width: 1100, height: 10_000))
        let narrow = host.sizeThatFits(in: CGSize(width: 530, height: 10_000))
        #expect(wide.height < narrow.height, "beside the title the header is one row high")
    }
}
