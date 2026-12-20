// Vespertine: panel transitions must not animate adaptive grid layout (#597).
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

    @Test("The grid gets only the destination width, even when the panel slides", arguments: [false, true])
    func toggle(reduceMotion: Bool) {
        let samples = Measurements()
        let grid = ScrollView {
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
        let host = NSHostingController(rootView: LibraryDetail(
            showInspector: false, showQueue: false, reduceMotion: reduceMotion,
            content: grid, queue: Color.blue, inspector: Color.green
        ))
        host.view.frame = CGRect(x: 0, y: 0, width: 1200, height: 720)

        // Step the SwiftUI clock past 0.22 s without relying on the machine's refresh rate or load.
        func check(_ width: CGFloat, columns: Int) {
            for _ in 0..<20 { host._render(seconds: 1.0 / 60) }
            let side = (width + 22) / CGFloat(columns) - 22
            #expect(samples.widths == [width])
            #expect(samples.sides.count == 1)
            #expect(abs((samples.sides.last ?? 0) - side) < 1)  // allow pixel rounding
            samples.widths.removeAll()
            samples.sides.removeAll()
        }

        check(1152, columns: 6)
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
        check(803, columns: 4)
        host.rootView.showInspector = false
        check(1152, columns: 6)
    }
}
