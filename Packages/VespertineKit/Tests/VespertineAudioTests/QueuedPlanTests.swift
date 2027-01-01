// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VespertineAudio

struct QueuedPlanTests {
    enum Change: CaseIterable, Sendable { case mute, balance, speed, equalizer, room }

    @Test(arguments: [16, 24].flatMap { bits in Change.allCases.map { (bits, $0) } } + [(0, Change.mute)])
    func whileDraining(_ bits: Int, _ change: Change) throws {
        let rig = ReceiverSessionTests.Rig()
        let first = TrueHDPackingTests.temporary("wav")
        let second = try writeWAV("queued", rate: 48_000, bits: max(bits, 16), seconds: 0.5) { _, _ in 0.5 }
        defer {
            rig.engine.stopAndWait()
            for url in [first, second] { try? FileManager.default.removeItem(at: url) }
        }
        let signal = [Float](repeating: 0.25, count: 24_000)
        try GoldenFixtures.writeWAV(floats: [signal, signal], bits: 32, rate: 48_000, to: first)
        if bits != 0 {
            let formats = [16, 32].map { PhysicalFormat(minRate: 48_000, maxRate: 48_000, bitDepth: $0, isInteger: true, isMixable: false, channels: 2) }
            let caps = DeviceCapabilities(sampleRates: [48_000], physicalFormats: formats, outputChannels: 2, supportsDoP: false)
            rig.listed.withLock { $0 = [ReceiverSessionTests.output(caps, transport: .usb)] }
            rig.settings.bitstreamDeviceUIDs = []
            rig.settings.exclusive = true
            rig.settings.integerMode = bits == 24
            rig.settings.matchSixteenBit = bits == 16
            rig.engine.update(settings: rig.settings)
        }
        let next = PlayableItem(url: bits == 0 ? TrueHDBitstreamTests.url("dolby-digital-tones.ac3") : second)
        let asked = Locked(false)
        rig.engine.nextItemProvider = {
            guard $0.url == first else { return nil }
            asked.withLock { $0 = true }
            return next
        }
        rig.engine.play(PlayableItem(url: first))
        try rig.sync()
        let out = try #require(rig.engine.currentSessionForTesting?.simulated)
        try #require(rig.wait { asked.withLock { $0 } })
        try rig.sync()
        switch change {
        case .mute: rig.settings.digitalVolumeDB = -120
        case .balance: rig.settings.deviceBalances["port"] = -0.5
        case .speed: rig.settings.playbackSpeed = 1.25
        case .equalizer: rig.settings.equalizers["port"] = EQPreset(name: "Quiet", preampDB: -6)
        case .room:
            rig.settings.roomCorrections["port"] = RoomCorrectionPlayback(profileID: UUID(), name: "Desk", preampDB: -3, bands: [[], []])
        }
        rig.engine.update(settings: rig.settings)
        try rig.sync()
        _ = out.advance(seconds: 0.6)
        try #require(rig.wait { rig.engine.snapshot.item?.id == next.id })
        let plan = try #require(rig.engine.currentSessionForTesting?.plan)
        #expect(!plan.integerSamples)
        #expect(plan.sixteenBit != .requested)
        #expect(plan.mode == .pcm)
    }
}
