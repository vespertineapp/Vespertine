// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VespertineAudio

struct IncomingMixTests {
    @Test(arguments: [false, true])
    func firstFrame(_ smart: Bool) throws {
        let url = try SceneMixTests.repeatedJOC(6)
        defer { try? FileManager.default.removeItem(at: url) }
        let item = PlayableItem(url: url)
        let next = PlayableItem(url: url)
        let device = ReceiverSessionTests.output()
        let probe = try SourceOpener.probe(url)
        let plan = FormatPlanner.plan(source: probe.format, device: device.planningCapabilities)
        let applied = AppliedFormat(sampleRate: 48_000, physicalBitDepth: 24, physicalIsInteger: true,
                                    virtualChannels: plan.channels, exclusive: true, bufferFrames: 512)
        let path = SignalPath(source: probe.format, decoderName: "", plan: plan, applied: applied, deviceName: "test",
                              deviceUID: "port", deviceProfile: device.profile, volume: .fixed)
        let decoder = try SourceOpener.decoder(for: probe, plan: plan, item: item)
        let scene = try #require(decoder as? SceneMixDecoding)
        scene.comparison.mode = .channels
        let a = try Decoding(item: item, probed: probe, decoder: decoder, path: path, chunk: 4096, layout: nil)
        let incoming = try SourceOpener.probe(url)
        let fade: Crossfade?
        if smart {
            fade = try Crossfade.prepareSmart(outgoing: a, total: 230_400, next: next, probed: incoming, plan: plan,
                path: path, ditherBits: 0, chunk: 4096, layout: nil, stored: (nil, nil),
                decide: { _, _ in .mix(SmartMix(kind: .crossfade, seconds: 1, outCurve: .equalPower, inSeconds: 1, inCurve: .equalPower, matchDB: 0)) },
                reopenOutgoing: { try SourceOpener.pcmDecoder(for: url) }).crossfade
        } else {
            fade = try Crossfade.prepare(outgoing: a, total: 230_400, next: next, probed: incoming, plan: plan,
                path: path, seconds: 1, curve: .equalPower, trimSilence: false, ditherBits: 0, chunk: 4096, layout: nil,
                reopenOutgoing: { try SourceOpener.pcmDecoder(for: url) })
        }
        let b = try #require(fade?.incoming.decoder as? SceneMixDecoding)
        #expect(b.comparison.mode == .channels)
    }
}
