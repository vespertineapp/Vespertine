// Vespertine: panel transitions must not animate adaptive grid layout (#597, #604).
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import Testing
@testable import Vespertine

@Suite("Library panel layout") @MainActor
struct PanelLayoutTests {
    private final class Measurements {
        var widths: [CGFloat] = []
        var sides: [CGFloat] = []
    }

    private func grid(_ samples: Measurements) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 70)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 164, maximum: 220), spacing: 22)], spacing: 28) {
                    ForEach(0..<60, id: \.self) { index in
                        Color.red.aspectRatio(1, contentMode: .fit)
                            .overlay {
                                if index == 0 {
                                    GeometryReader { proxy in
                                        Color.clear.onChange(of: proxy.size.width, initial: true) { _, side in
                                            samples.sides.append(side)
                                        }
                                    }
                                }
                            }
                    }
                }
                .background {
                    GeometryReader { proxy in
                        Color.clear.onChange(of: proxy.size.width, initial: true) { _, width in
                            samples.widths.append(width)
                        }
                    }
                }
                .padding(.horizontal, 24)
            }
        }
    }

    @Test("The grid gets only the destination width, even when the panel slides", arguments: [false, true])
    func toggle(reduceMotion: Bool) {
        let samples = Measurements()
        let transitions = PanelTransitions()
        let host = NSHostingController(rootView: LibraryDetail(
            showInspector: false, showQueue: false, reduceMotion: reduceMotion,
            content: grid(samples), queue: Color.blue, inspector: Color.green, transitions: transitions
        ))
        host.view.frame = CGRect(x: 0, y: 0, width: 1200, height: 720)

        // Step the SwiftUI clock past 0.22 s without relying on the machine's refresh rate or load.
        func check(_ width: CGFloat, columns: Int, toggling: Bool = true) {
            for frame in 0..<20 {
                host._render(seconds: 1.0 / 60)
                if frame == 3 && toggling && !reduceMotion {
                    #expect(transitions.frozenWidth == 1200)
                }
            }
            #expect(transitions.frozenWidth == nil)
            let side = (width + 22) / CGFloat(columns) - 22
            #expect(samples.widths == [width])
            #expect(samples.sides.count == 1)
            #expect(abs((samples.sides.last ?? 0) - side) < 1)  // allow pixel rounding
            samples.widths.removeAll()
            samples.sides.removeAll()
        }

        check(1152, columns: 6, toggling: false)
        host.rootView.showInspector = true
        check(803, columns: 4)
        host.rootView.showInspector = false
        check(1152, columns: 6)
        host.rootView.showQueue = true
        check(803, columns: 4)
        host.rootView.showQueue = false
        check(1152, columns: 6)
        host.rootView.showQueue = true
        check(803, columns: 4)
        // A direct swap keeps the same space. Window resizes still reach the grid live.
        var detail = host.rootView
        detail.showQueue = false
        detail.showInspector = true
        host.rootView = detail
        for _ in 0..<20 { host._render(seconds: 1.0 / 60) }
        #expect(samples.widths.isEmpty && samples.sides.isEmpty)
        for width: CGFloat in [1100, 1000, 850, 980] {
            host.view.frame.size.width = width
            host._render(seconds: 1.0 / 60)
            #expect(samples.widths.last == max(520, width - 349) - 48)
        }
        samples.widths.removeAll()
        samples.sides.removeAll()
        host.view.frame.size.width = 1200
        check(803, columns: 4, toggling: false)
        host.rootView.showInspector = false
        check(1152, columns: 6)
    }

    @Test("A settled detail waits for the sidebar, then uses its measured width", arguments: [false, true])
    func sidebar(inspector: Bool) {
        let samples = Measurements()
        let transitions = PanelTransitions()
        let host = NSHostingController(rootView: LibraryDetail(
            showInspector: inspector, showQueue: false, reduceMotion: false,
            content: grid(samples), queue: Color.blue, inspector: Color.green, transitions: transitions
        ))
        func layout(_ width: CGFloat) {
            host.view.frame = CGRect(x: 0, y: 0, width: width, height: 720)
            host.view.layoutSubtreeIfNeeded()
        }
        transitions.splitWidth = 1330
        layout(1100)
        for destination: CGFloat in [1330, 1082] {
            let start = host.view.frame.width
            samples.widths.removeAll()
            samples.sides.removeAll()
            let finish = transitions.begin(.sidebar)
            for step in 1...16 { layout(start + (destination - start) * CGFloat(step) / 16) }
            // The last geometry change can precede completion. No resize follows it.
            let width = destination - (inspector ? 349 : 0) - 48
            let hiding = destination > start
            #expect(samples.widths == (hiding ? [width] : []))
            #expect(samples.sides.count == (hiding ? 1 : 0))
            finish()
            host.view.layoutSubtreeIfNeeded()
            let columns = floor((width + 22) / (164 + 22))
            #expect(samples.widths == [width])
            #expect(samples.sides.count == 1)
            #expect(abs((samples.sides.last ?? 0) - ((width + 22) / columns - 22)) < 1)
        }
        layout(1160)
        #expect(samples.widths.last == CGFloat(1112) - (inspector ? 349 : 0))
    }

    @Test("Both edges must finish, and a superseded completion cannot release the page", arguments: [false, true])
    func overlap(sidebarFirst: Bool) {
        let samples = Measurements()
        let transitions = PanelTransitions()
        let host = NSHostingController(rootView: LibraryDetail(
            showInspector: false, showQueue: false, reduceMotion: false,
            content: grid(samples), queue: Color.blue, inspector: Color.green, transitions: transitions
        ))
        func layout(_ width: CGFloat) {
            host.view.frame = CGRect(x: 0, y: 0, width: width, height: 720)
            host.view.layoutSubtreeIfNeeded()
        }
        transitions.splitWidth = 1200
        layout(1200)
        let first = transitions.begin(.sidebar)
        layout(1160)
        let reversal = transitions.begin(.sidebar)
        let other = transitions.begin(.panel)
        first()
        layout(1190)
        let (earlier, later) = sidebarFirst ? (reversal, other) : (other, reversal)
        earlier()
        layout(1139)
        #expect(samples.widths == [1152])
        later()
        host.view.layoutSubtreeIfNeeded()
        #expect(samples.widths == [1152, 1091])
    }

    @Test("Cancellation and missing completions release the measured width")
    func interrupted() async throws {
        let samples = Measurements()
        let transitions = PanelTransitions(timeout: .milliseconds(20))
        let host = NSHostingController(rootView: LibraryDetail(
            showInspector: false, showQueue: false, reduceMotion: false,
            content: grid(samples), queue: Color.blue, inspector: Color.green, transitions: transitions
        ))
        host.view.frame = CGRect(x: 0, y: 0, width: 1200, height: 720)
        host.view.layoutSubtreeIfNeeded()
        let stale = transitions.begin(.sidebar)
        host.view.frame.size.width = 1170
        host.view.layoutSubtreeIfNeeded()
        transitions.cancel()
        host.view.layoutSubtreeIfNeeded()
        #expect(samples.widths == [1152, 1122])
        transitions.splitWidth = 1170
        _ = transitions.begin(.sidebar)
        stale()
        host.view.frame.size.width = 1012
        host.view.layoutSubtreeIfNeeded()
        #expect(samples.widths.last == 1122)
        let deadline = ContinuousClock.now + .seconds(2)
        while transitions.frozenWidth != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        host.view.layoutSubtreeIfNeeded()
        #expect(samples.widths == [1152, 1122, 964])
    }
}
