// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import Testing
import VespertineAudio
@testable import Vespertine

@MainActor
struct TransportLayoutTests {
    @Test func outputFits() {
        // At 1080 points the title, transport, margins, spacers and four
        // trailing buttons leave 418 points for the device and volume stack.
        func height(_ width: CGFloat) -> CGFloat {
            let row = TransportBar.fittedOutput { compact in
                Color.clear.frame(width: compact ? 116 : 194, height: compact ? 20 : 30)
                Color.clear.frame(width: compact ? 196 : 310, height: 12)
            }.frame(width: width)
            return NSHostingView(rootView: row).fittingSize.height
        }
        #expect(height(418) == 20)
        #expect(height(550) == 30)
    }

    @Test func savedBalance() {
        let value = BalanceLaw.caption(0.35)
        #expect(BalanceChip.spoken(0.35, bypass: nil) == value)
        let inactive = BalanceChip.spoken(0.35, bypass: .passthrough)
        #expect(inactive.contains(value))
        #expect(inactive.contains(BalanceBypass.passthrough.explanation))
    }
}
