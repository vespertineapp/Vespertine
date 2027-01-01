// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import Testing
import VespertineLibrary
@testable import Vespertine

@MainActor
struct QuickChipTests {
    @Test func partialGroups() {
        var filter = LibraryFilter(selections: [.format: ["wav", "dts", "mp3", "aac"]])
        #expect(QuickChip.pcm.label(in: filter) == "WAV")
        #expect(QuickChip.surround.label(in: filter) == "DTS")
        #expect(QuickChip.lossy.label(in: filter) == "MP3 / AAC")
        QuickChip.pcm.toggle(&filter)
        #expect(!QuickChip.pcm.isOn(filter))
        #expect(QuickChip.surround.isOn(filter))
        QuickChip.pcm.toggle(&filter)
        #expect(QuickChip.pcm.label(in: filter) == QuickChip.pcm.label)
    }

    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func wraps(_ direction: LayoutDirection) {
        let row = WrappingRow {
            ForEach(QuickChip.allCases) { chip in
                Chip(title: chip.label, symbol: chip.symbol, isOn: false) {}
            }
        }
        .frame(width: 552)
        .environment(\.layoutDirection, direction)
        #expect(NSHostingView(rootView: row).fittingSize.height > 40)
    }
}
