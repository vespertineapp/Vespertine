// Vespertine: the menu bar panel's height (issue #586). With many outputs (three of them and three AirPlay receivers) the panel
// grew taller than the screen, hung off its bottom edge and couldn't be scrolled, so the Spatial Audio switch below the list
// was out of reach. The panel is now no taller than the visible part of the screen, and scrolls when what it holds is taller.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI
import Testing
@testable import Vespertine

@Suite("Menu bar panel height") @MainActor
struct MenuBarHeightTests {
    /// A stack of `height` points, like the panel's content, in a window cap of `cap`: how tall the hosting view comes out.
    private func fitted(content height: CGFloat, cap: CGFloat) -> CGSize {
        let host = NSHostingView(rootView: CappedHeight(maxHeight: cap) {
            VStack(spacing: 0) { Color.red.frame(height: height) }.frame(width: 360)
        })
        return host.fittingSize
    }

    @Test("Content that fits keeps its own height")
    func fittingContentIsUnchanged() {
        #expect(fitted(content: 300, cap: 800) == CGSize(width: 360, height: 300))
        #expect(fitted(content: 800, cap: 800) == CGSize(width: 360, height: 800))
    }

    @Test("Content taller than the cap is cut to it, to be scrolled")
    func tallContentIsCapped() {
        #expect(fitted(content: 1200, cap: 800) == CGSize(width: 360, height: 800))
    }

    @Test("The cap is the screen's visible height less a margin, from the screen the pointer is on")
    func capComesFromTheScreenUnderThePointer() {
        let small = CGRect(x: 0, y: 0, width: 1280, height: 700)
        let large = CGRect(x: 1280, y: 0, width: 2560, height: 1400)
        let frames = [(frame: CGRect(x: 0, y: 0, width: 1280, height: 720), visible: small),
                      (frame: CGRect(x: 1280, y: 0, width: 2560, height: 1440), visible: large)]
        #expect(MenuBarPanel.maxHeight(screens: frames, pointer: CGPoint(x: 100, y: 100)) == 700 - MenuBarPanel.margin)
        #expect(MenuBarPanel.maxHeight(screens: frames, pointer: CGPoint(x: 2000, y: 100)) == 1400 - MenuBarPanel.margin)
        #expect(MenuBarPanel.maxHeight(screens: frames, pointer: CGPoint(x: -50, y: 100)) == 700 - MenuBarPanel.margin, "off every screen: the first one")
        #expect(MenuBarPanel.maxHeight(screens: [], pointer: .zero) == MenuBarPanel.fallbackHeight, "no screens at all")
    }
}
