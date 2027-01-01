// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VespertineAudio

@Suite(.serialized)
struct ModePairTests {
    enum Route: CaseIterable, Sendable {
        case pcm, integer, sixteen, packed, bitstream, dop

        init(_ plan: OutputPlan) {
            if plan.mode == .dop { self = .dop }
            else if plan.mode == .bitstream { self = .bitstream }
            else if plan.packed != nil { self = .packed }
            else if plan.sixteenBit == .requested { self = .sixteen }
            else if plan.integerSamples { self = .integer }
            else { self = .pcm }
        }

        func file() throws -> URL {
            if self == .bitstream { return TrueHDBitstreamTests.url("dts-tones.dts") }
            if self == .dop {
                let url = TrueHDPackingTests.temporary("dsf")
                try DSDFiles.writeDSF(GoldenFixtures.dsdPlanes(bits: 1_693_440, channels: 2, seed: 7), rate: 2_822_400, to: url)
                return url
            }
            let url = TrueHDPackingTests.temporary("wav")
            if self == .pcm {
                let signal = [Float](repeating: 0.125, count: 48_000)
                try GoldenFixtures.writeWAV(floats: .init(repeating: signal, count: 8), bits: 32, rate: 48_000, to: url)
            } else {
                let signal = [Int32](repeating: 4096, count: 48_000)
                try GoldenFixtures.writeWAV(ints: .init(repeating: signal, count: self == .integer ? 8 : 2),
                                            bits: self == .sixteen ? 16 : 24, rate: 48_000, to: url)
            }
            return url
        }
    }

    @Test(arguments: Route.allCases, Route.allCases)
    func automaticAdvance(_ from: Route, _ to: Route) throws {
        let rig = ReceiverSessionTests.Rig()
        let engine = rig.engine
        var caps = LinkFormatTests.receiver
        caps.supportsDoP = true
        caps.speakerLabels = ChannelLayouts.standardLabels(channels: 8)
        caps.physicalFormats.append(PhysicalFormat(minRate: 48_000, maxRate: 48_000, bitDepth: 32, isInteger: true,
                                                  isMixable: false, channels: 8))
        rig.listed.withLock { $0 = [ReceiverSessionTests.output(caps)] }
        rig.settings.exclusive = true
        rig.settings.matchSixteenBit = true
        rig.settings.integerMode = true
        rig.settings.packTrueHDDeviceUIDs = ["port"]
        rig.settings.dopDeviceUIDs = ["port"]
        engine.update(settings: rig.settings)
        let first = PlayableItem(url: try from.file())
        defer { if from != .bitstream { try? FileManager.default.removeItem(at: first.url) } }
        let next = PlayableItem(url: try to.file())
        defer {
            engine.stopAndWait()
            if to != .bitstream { try? FileManager.default.removeItem(at: next.url) }
        }
        engine.nextItemProvider = { $0.id == first.id ? next : nil }
        engine.play(first)
        try rig.sync()
        let session = try #require(engine.currentSessionForTesting)
        try #require(Route(session.plan) == from)
        try #require(rig.wait { engine.snapshot.item?.id == first.id })
        try #require(rig.wait {
            if let out = session.simulated, !out.isShutDown { _ = out.advance(seconds: 0.05) }
            return engine.snapshot.item?.id == next.id
        })
        let plan = try #require(engine.currentSessionForTesting?.plan)
        #expect(Route(plan) == to)
        #expect(engine.snapshot.state == .playing)
        #expect(rig.wait { (engine.snapshot.bedMeters != nil) == (to == .bitstream) })
    }
}
