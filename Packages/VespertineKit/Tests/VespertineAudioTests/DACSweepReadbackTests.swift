// SPDX-License-Identifier: GPL-3.0-or-later

import CoreAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("DAC readback")
struct DACSweepReadbackTests {
    @Test("DoP needs exclusive access even with no other app playing")
    func sharedCarrier() {
        let source = DoPUnplayedCarrierTests.dsd(2_822_400)
        let plan = FormatPlanner.plan(source: source, device: DoPUnplayedCarrierTests.dac(unplayed: nil))
        let format = AppliedFormat(sampleRate: 176_400, physicalBitDepth: 24, physicalIsInteger: true,
                                   virtualChannels: 2, exclusive: true, bufferFrames: 480)
        var path = SignalPath(source: source, decoderName: "DSF", plan: plan, applied: format,
                              deviceName: "DAC", deviceUID: "sim", deviceProfile: DeviceProfile(
                                kind: .usbDAC, tag: "USB", canBeBitPerfect: true, symbol: "hifispeaker"), volume: .fixed)
        #expect(path.isBitPerfect)
        #expect(path.statusLine == "NATIVE DSD · DoP")
        path.applied.exclusive = false
        #expect(!path.isBitPerfect)
        #expect(!path.statusLine.contains("NATIVE"))
    }

    @Test("Confirm the settled rate, including the final poll", arguments: [50_000, 500_000, 3_000_000])
    func slowClock(delay: Int) throws {
        var elapsed = 0
        try DeviceControl.waitForRate(96_000, now: { Double(elapsed) / 1e6 }, sleep: { elapsed += Int($0) }) {
            elapsed == 0 || elapsed >= delay ? 96_000 : 48_000
        }
        #expect(elapsed >= delay)
        #expect(elapsed <= delay + 60_000)
    }

    @Test("An early success that settles elsewhere fails in bounded time")
    func wrongClock() {
        var elapsed = 0
        #expect(throws: CoreAudioError.self) {
            try DeviceControl.waitForRate(96_000, now: { Double(elapsed) / 1e6 }, sleep: { elapsed += Int($0) }) {
                elapsed == 0 ? 96_000 : 44_100
            }
        }
        #expect(elapsed == 3_000_000)
    }
}
