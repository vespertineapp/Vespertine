// SPDX-License-Identifier: GPL-3.0-or-later

import CoreAudio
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
}
