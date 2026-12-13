//
// Vespertine Remote: the pieces shared with the Mac app's look: the brass slider's travel, the signal badge's verdict,
// the line of facts over a title, and which languages take letter spacing.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI
import Testing
import VespertineRemoteProtocol
@testable import VespertineRemote

@Suite struct BrassSliderTravel {
    @Test("The knob stays on the track: its centre is half a knob in at each end")
    func theKnobStaysOnTheTrack() {
        #expect(SliderTravel.centre(fraction: 0, width: 300, knob: 14) == 7)
        #expect(SliderTravel.centre(fraction: 1, width: 300, knob: 14) == 293)
        #expect(SliderTravel.centre(fraction: 0.5, width: 300, knob: 14) == 150)
        #expect(SliderTravel.centre(fraction: 7, width: 300, knob: 14) == 293)
    }

    @Test("A drag moves the value by how far the finger went, wherever it began")
    func aDragMovesTheValueByItsDistance() {
        // 286 points of travel for 200 seconds: 143 points is 100 seconds.
        #expect(SliderTravel.value(start: 50, translation: 143, width: 300, knob: 14, in: 0...200) == 150)
        #expect(SliderTravel.value(start: 50, translation: -143, width: 300, knob: 14, in: 0...200) == 0)
        #expect(SliderTravel.value(start: 150, translation: 400, width: 300, knob: 14, in: 0...200) == 200)
    }

    @Test("A slider with steps lands on a step")
    func aSteppedSliderLandsOnAStep() {
        let value = SliderTravel.value(start: 0, translation: 30, width: 300, knob: 14, in: -12...12, step: 0.5)
        #expect(value == 2.5)
        #expect(SliderTravel.value(start: -12, translation: 1, width: 300, knob: 14, in: -12...12, step: 0.5) == -12)
    }

    @Test("A song with no length yet, or a value that isn't a number, puts the knob at the start")
    func nothingToMeasurePutsTheKnobAtTheStart() {
        #expect(SliderTravel.fraction(of: 5, in: 0...0) == 0)
        #expect(SliderTravel.fraction(of: .nan, in: 0...10) == 0)
        #expect(SliderTravel.fraction(of: 12, in: 0...10) == 1)
        #expect(SliderTravel.fraction(of: 2.5, in: 0...10) == 0.25)
    }
}

@Suite struct SignalBadges {
    @Test("What reaches the output untouched is the brass badge with the dot; anything else is the copper one")
    func theVerdictHasItsOwnBadge() {
        #expect(BadgeKind.verdict(bitPerfect: true) == .perfect)
        #expect(BadgeKind.verdict(bitPerfect: false) == .converted)
    }

    @Test("A line of facts leaves out the ones that are empty")
    func aLineOfFactsLeavesOutEmptyOnes() {
        #expect(Overline.line(["Album", "", "2021", " ", "8 songs"]) == "Album · 2021 · 8 songs")
        #expect(Overline.line([]).isEmpty)
    }

    @Test("Scripts whose letters join or stack get no letter spacing and no fixed-width letters")
    func joinedScriptsGetNoLetterSpacing() {
        for language in ["ar", "fa", "ur", "hi", "bn", "ta", "th"] { #expect(!Locale.spacesLetters(language: language)) }
        for language in ["en", "de", "ja", "zh-Hans", "pt-BR", "ru"] { #expect(Locale.spacesLetters(language: language)) }
    }
}

@Suite struct StatusDots {
    @Test("In the Play On list the output the music plays on is lit, one that could take it is quiet, and one that can't is in trouble")
    func anOutputsDotSaysHowItStands() {
        #expect(Standing.output(ready: true, checked: true) == .inUse)
        #expect(Standing.output(ready: true, checked: false) == .ready)
        #expect(Standing.output(ready: false, checked: false) == .trouble)
        // An output that is chosen but can't play is in trouble, not lit.
        #expect(Standing.output(ready: false, checked: true) == .trouble)
    }

    @Test("A Mac or a share that doesn't answer is in trouble; one that answers is lit")
    func aConnectionsDotSaysWhetherItAnswers() {
        #expect(Standing.connection(answers: true) == .inUse)
        #expect(Standing.connection(answers: false) == .trouble)
    }
}

@Suite struct MiniPlayerSignal {
    @Test("The mini player says what the output receives, with whether it arrived untouched, as the Mac's does")
    func theMiniPlayerSaysWhatTheOutputReceives() {
        let untouched = SignalSummary(bitPerfect: true, badge: "BIT-PERFECT", deviceFormat: "24/96", exclusive: true)
        #expect(MiniPlayerFacts.signal(untouched) == .init(format: "24/96", bitPerfect: true))
        let converted = SignalSummary(bitPerfect: false, badge: "RESAMPLED", deviceFormat: "24/48", exclusive: false)
        #expect(MiniPlayerFacts.signal(converted) == .init(format: "24/48", bitPerfect: false))
    }

    @Test("With nothing known about the output the mini player says nothing about the signal: no mark by itself")
    func nothingKnownSaysNothing() {
        #expect(MiniPlayerFacts.signal(nil) == nil)
        #expect(MiniPlayerFacts.signal(SignalSummary(bitPerfect: true, badge: "BIT-PERFECT", deviceFormat: " ", exclusive: true)) == nil)
    }
}
