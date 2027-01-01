// SPDX-License-Identifier: GPL-3.0-or-later

import CoreAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Receiver sessions")
struct ReceiverSessionTests {
    static func output(_ caps: DeviceCapabilities = LinkFormatTests.receiver, transport: Transport = .hdmi) -> OutputDevice {
        OutputDevice(id: 4290, uid: "port", name: "Display", manufacturer: "", modelUID: nil, transport: transport,
                     nominalSampleRate: 48_000, capabilities: caps, hasHardwareVolume: false, isDefault: true)
    }

    // An output that can change its format list without changing either identifier.
    final class Rig {
        let engine = PlaybackEngine()
        let listed = Locked([output()])
        let attempts = Locked<[OutputPlan]>([])
        var settings = EngineSettings()

        init(refuse: @Sendable @escaping (OutputPlan) -> OSStatus? = { _ in nil }) {
            engine.outputListing = { [listed] in listed.withLock { $0 } }
            engine.sessionFactory = { [attempts] _, plan in
                attempts.withLock { $0.append(plan) }
                if let status = refuse(plan) { throw CoreAudioError(status, "open") }
                if let pack = plan.packed {
                    let carrier = try TrueHDCarrier(simulating: pack, rate: plan.deviceSampleRate)
                    return try OutputSession(simulatingPacked: plan, carrier: carrier)
                }
                let session = try OutputSession(simulating: plan, rate: plan.deviceSampleRate)
                session.simulated?.held = true
                return session
            }
            settings.deviceUID = "port"
            settings.exclusive = false
            settings.bitstreamDeviceUIDs = ["port"]
            engine.update(settings: settings)
        }

        deinit { engine.stopAndWait() }

        func sync() throws { try #require(engine.waitForCommandsForTesting(timeout: 10)) }

        func play(_ name: String) throws -> OutputPlan {
            engine.stopAndWait()
            engine.play(PlayableItem(url: TrueHDBitstreamTests.url(name)))
            try sync()
            return try #require(engine.currentSessionForTesting?.plan)
        }

        func plug(_ output: OutputDevice?) throws {
            listed.withLock { $0 = output.map { [$0] } ?? [] }
            engine.devicesChanged()
            try sync()
        }

        func wait(_ test: () -> Bool) -> Bool {
            let until = Date().addingTimeInterval(10)
            while Date() < until { if test() { return true }; Thread.sleep(forTimeInterval: 0.01) }
            return test()
        }
    }

    @Test("Refusals stick only to the rejected carrier until the switch changes or the output returns")
    func refusal() throws {
        let reject = Locked(true)
        let rig = Rig { plan in
            plan.encodedFormatID == kAudioFormat60958AC3 && reject.withLock { $0 } ? kAudioDeviceUnsupportedFormatError : nil
        }
        let dd = "dolby-digital-tones.ac3"
        let local = try rig.play(dd)
        #expect(local.mode == .pcm && local.reason.contains("decoded here"))
        let decoded = try #require(rig.engine.currentSessionForTesting?.simulated)
        decoded.captures = true
        try #require(decoded.advance(seconds: 0.2))
        let samples = decoded.captured
        #expect(decoded.audible > 0)
        let preamble = zip(samples, samples.dropFirst()).contains { a, b in
            a * 32_768 == Float(Int16(bitPattern: 0xF872)) && b * 32_768 == Float(Int16(bitPattern: 0x4E1F))
        }
        #expect(!preamble)
        reject.withLock { $0 = false }
        #expect(try rig.play("dolby-digital-plus-tones.ec3").encodedFormatID == BitstreamFormat.eac3LinkFormatID)
        #expect(try rig.play("dts-cd-tones.wav").encodedFormatID == kAudioFormat60958AC3)
        #expect(try rig.play(dd).mode == .pcm)
        rig.settings.bitstreamDeviceUIDs = []
        rig.engine.update(settings: rig.settings)
        try rig.sync()
        rig.settings.bitstreamDeviceUIDs = ["port"]
        rig.engine.update(settings: rig.settings)
        try rig.sync()
        #expect(rig.engine.currentSessionForTesting?.plan.encodedFormatID == kAudioFormat60958AC3)
        reject.withLock { $0 = true }
        #expect(try rig.play(dd).mode == .pcm)
        try rig.plug(nil)
        reject.withLock { $0 = false }
        try rig.plug(Self.output())
        #expect(try rig.play(dd).encodedFormatID == kAudioFormat60958AC3)
    }

    @Test("The picker follows a refused link for this connection and returns to the listed link on reconnect")
    func forecastRefusal() throws {
        let reject = Locked(true)
        let rig = Rig { plan in
            plan.encodedFormatID != nil && reject.withLock { $0 } ? kAudioDeviceUnsupportedFormatError : nil
        }
        let file = "dolby-digital-plus-tones.ec3"
        let item = PlayableItem(url: TrueHDBitstreamTests.url(file))
        let source = TrueHDOutputTests.source(codec: "Dolby Digital Plus", channels: 6)
        func forecast() -> OutputPlan {
            rig.engine.forecastPlan(source: source, item: item, device: Self.output(), settings: rig.settings, bitstream: true)
        }
        #expect(forecast().encodedFormatID == BitstreamFormat.eac3LinkFormatID)
        let playing = try rig.play(file)
        #expect(forecast().mode == playing.mode && forecast().receiverFallback == .refused)
        try rig.plug(nil)
        // Reconnecting resumes playback immediately. Let the new connection accept DD+.
        reject.withLock { $0 = false }
        try rig.plug(Self.output())
        #expect(rig.attempts.withLock { $0.map(\.mode) } == [.bitstream, .pcm, .bitstream])
        #expect(rig.engine.currentSessionForTesting?.plan.encodedFormatID == BitstreamFormat.eac3LinkFormatID)
        #expect(forecast().encodedFormatID == BitstreamFormat.eac3LinkFormatID)
    }

    @Test("A busy device decodes for this open and can take the next bitstream")
    func busy() throws {
        let busy = Locked(true)
        let rig = Rig { plan in plan.encodedFormatID != nil && busy.withLock { $0 } ? kAudioHardwareIllegalOperationError : nil }
        let dd = "dolby-digital-tones.ac3"
        #expect(try rig.play(dd).mode == .pcm)
        busy.withLock { $0 = false }
        #expect(try rig.play(dd).encodedFormatID == kAudioFormat60958AC3)
    }

    @Test("A refused pack leaves native MAT available and switching another output leaves playback alone")
    func independent() throws {
        let rig = Rig { $0.packed == nil ? nil : kAudioDeviceUnsupportedFormatError }
        rig.settings.packTrueHDDeviceUIDs = ["port"]
        rig.engine.update(settings: rig.settings)
        let plain = try rig.play("truehd-source.flac")
        #expect(plain.mode == .pcm && plain.packed == nil)
        #expect(rig.attempts.withLock { $0.first?.packed != nil })
        #expect(try rig.play("truehd-tones.mka").encodedFormatID == BitstreamFormat.trueHDThirdFormatID)
        let same = rig.engine.currentSessionForTesting
        rig.settings.packTrueHDDeviceUIDs.insert("other")
        rig.settings.bitstreamDeviceUIDs.insert("other")
        rig.engine.update(settings: rig.settings)
        try rig.sync()
        #expect(rig.engine.currentSessionForTesting === same)
        let count = rig.attempts.withLock { $0.count }
        _ = try rig.play("truehd-source.flac")
        #expect(rig.attempts.withLock { $0.count } == count + 1)
        rig.settings.packTrueHDDeviceUIDs.remove("port")
        rig.engine.update(settings: rig.settings)
        try rig.sync()
        rig.settings.packTrueHDDeviceUIDs.insert("port")
        rig.engine.update(settings: rig.settings)
        try rig.sync()
        #expect(rig.attempts.withLock { $0.suffix(2).first?.packed != nil })
    }

    @Test("A refused link on the next song falls back just like a direct play")
    func queued() throws {
        let rig = Rig { $0.encodedFormatID == nil ? nil : kAudioDeviceUnsupportedFormatError }
        let intro = try TrueHDPackingTests.writeWAV(rate: 48_000, channels: 2, seconds: 0.4)
        defer { rig.engine.stopAndWait(); try? FileManager.default.removeItem(at: intro) }
        let next = PlayableItem(url: TrueHDBitstreamTests.url("dolby-digital-tones.ac3"))
        rig.engine.nextItemProvider = { $0.url == intro ? next : nil }
        rig.engine.play(PlayableItem(url: intro))
        try rig.sync()
        let first = try #require(rig.engine.currentSessionForTesting?.simulated)
        try #require(rig.wait { rig.engine.snapshot.state == .playing })
        try #require(rig.wait {
            if rig.engine.currentSessionForTesting?.simulated === first { _ = first.advance(seconds: 0.1) }
            return rig.engine.snapshot.item?.id == next.id || rig.engine.snapshot.state == .stopped
        })
        #expect(rig.engine.snapshot.item?.id == next.id)
        #expect(rig.engine.currentSessionForTesting?.plan.mode == .pcm)
        #expect(rig.attempts.withLock { $0.map(\.mode) } == [.pcm, .bitstream, .pcm])
    }

    private static func wideOnly() -> OutputDevice {
        var caps = TrueHDOutputTests.receiver(nil)
        caps.physicalFormats.removeAll { $0.channels == 2 }
        return output(caps)
    }

    @Test("A TV with only wide PCM replacing the receiver at the same address gets decoded audio")
    func replaced() throws {
        let rig = Rig()
        #expect(try rig.play("dolby-digital-plus-tones.ec3").encodedFormatID != nil)
        try rig.plug(Self.wideOnly())
        #expect(rig.engine.currentSessionForTesting?.plan.mode == .pcm)
    }

    @Test("A different output that reuses the Core Audio ID cannot inherit a playing bitstream")
    func replacedUID() throws {
        let rig = Rig()
        #expect(try rig.play("dolby-digital-tones.ac3").encodedFormatID != nil)
        let tv = OutputDevice(id: 4290, uid: "tv", name: "TV", manufacturer: "", modelUID: nil, transport: .hdmi,
                              nominalSampleRate: 48_000, capabilities: LinkFormatTests.receiver, hasHardwareVolume: false, isDefault: true)
        try rig.plug(tv)
        #expect(rig.engine.currentSessionForTesting == nil)
    }

    @Test("Resume checks the current receiver even without a format notification")
    func wake() throws {
        let rig = Rig()
        #expect(try rig.play("dolby-digital-plus-tones.ec3").encodedFormatID != nil)
        rig.engine.pause()
        try rig.sync()
        rig.listed.withLock { $0 = [Self.wideOnly()] }
        rig.engine.resume()
        try rig.sync()
        #expect(rig.engine.currentSessionForTesting?.plan.mode == .pcm)
    }

    @Test("The available list while carrying DD+ is stable across repeated notifications")
    func configuredListing() throws {
        let rig = Rig()
        let active = Self.output(TrueHDOutputTests.receiver(LinkFormatTests.encoded(BitstreamFormat.eac3LinkFormatID, [192_000])))
        rig.engine.sessionFactory = { [listed = rig.listed, attempts = rig.attempts] _, plan in
            attempts.withLock { $0.append(plan) }
            if plan.mode == .bitstream { listed.withLock { $0 = [active] } }
            let session = try OutputSession(simulating: plan, rate: plan.deviceSampleRate)
            session.simulated?.held = true
            return session
        }
        #expect(try rig.play("dolby-digital-plus-tones.ec3").mode == .bitstream)
        for _ in 0..<5 { try rig.plug(active) }
        #expect(rig.attempts.withLock { $0.count } == 1)
        try rig.plug(Self.wideOnly())
        #expect(rig.engine.currentSessionForTesting?.plan.mode == .pcm)
        #expect(rig.attempts.withLock { $0.count } == 2)
    }

    @Test("The packing option applies to HDMI only, including in simulation")
    func displayPort() throws {
        let rig = Rig()
        rig.settings.packTrueHDDeviceUIDs = ["port"]
        rig.engine.update(settings: rig.settings)
        try rig.plug(Self.output(transport: .displayPort))
        #expect(try rig.play("truehd-source.flac").packed == nil)
    }

    @Test("An encoder failure resumes the same song as PCM and packing retries on a toggle or reconnect", arguments: [true, false])
    func recovery(toggle: Bool) throws {
        let rig = Rig()
        let fail = Locked(false)
        let failures = Locked(0)
        rig.engine.sessionFactory = { _, plan in
            guard let pack = plan.packed else { return try OutputSession(simulating: plan, rate: plan.deviceSampleRate) }
            let carrier = try TrueHDCarrier(simulating: pack, rate: plan.deviceSampleRate) { encoder, input in
                if fail.withLock({ $0 }), failures.withLock({ $0 += 1; return $0 }) <= 144 { throw TrueHDPackError.encoder }
                return try encoder.add(input)
            }
            return try OutputSession(simulatingPacked: plan, carrier: carrier)
        }
        rig.settings.packTrueHDDeviceUIDs = ["port"]
        rig.engine.update(settings: rig.settings)
        let song = try TrueHDPackingTests.writeWAV(rate: 48_000, channels: 2, seconds: 30)
        defer { rig.engine.stopAndWait(); try? FileManager.default.removeItem(at: song) }
        let item = PlayableItem(url: song)
        rig.engine.play(item)
        try #require(rig.wait { rig.engine.snapshot.position > 0.25 })
        let old = try #require(rig.engine.currentSessionForTesting?.carrier)
        let at = rig.engine.snapshot.position
        fail.withLock { $0 = true }
        try #require(rig.wait { rig.engine.snapshot.signalPath?.plan.packed == nil && rig.engine.snapshot.position > at + 0.2 })
        #expect(rig.engine.snapshot.item?.id == item.id && rig.engine.snapshot.state == .playing)
        #expect(rig.engine.snapshot.signalPath?.plan.mode == .pcm && !old.isAlive)
        #expect(failures.withLock { $0 } <= 3)
        fail.withLock { $0 = false }
        func forecast() -> OutputPlan {
            rig.engine.forecastPlan(source: TrueHDPackingTests.source(48_000, channels: 2), item: item, device: Self.output(),
                                    settings: rig.settings, bitstream: false)
        }
        #expect(forecast().packed == nil && forecast().receiverFallback == .packing)
        rig.engine.play(item)
        try rig.sync()
        #expect(rig.engine.currentSessionForTesting?.plan.packed == nil)
        if toggle {
            rig.settings.packTrueHDDeviceUIDs.insert("other")
            rig.engine.update(settings: rig.settings)
            try rig.sync()
            #expect(rig.engine.currentSessionForTesting?.plan.packed == nil)
            rig.settings.packTrueHDDeviceUIDs.remove("port")
            rig.engine.update(settings: rig.settings)
            try rig.sync()
            rig.settings.packTrueHDDeviceUIDs.insert("port")
            rig.engine.update(settings: rig.settings)
            try rig.sync()
            #expect(rig.engine.currentSessionForTesting?.plan.packed != nil)
            #expect(forecast().packed != nil)
            return
        }
        try rig.plug(nil)
        try rig.plug(Self.output())
        try #require(rig.wait { rig.engine.currentSessionForTesting?.carrier?.isAlive == true })
    }

    @Test("Pausing, losing the link, reconnecting and parking release the packed stream")
    func pauseAndReconnect() throws {
        let rig = Rig()
        rig.settings.packTrueHDDeviceUIDs = ["port"]
        rig.settings.releaseExclusiveAfterPause = 0.5
        rig.engine.update(settings: rig.settings)
        let song = try TrueHDPackingTests.writeWAV(rate: 48_000, channels: 2, seconds: 20)
        defer { rig.engine.stopAndWait(); try? FileManager.default.removeItem(at: song) }
        rig.engine.play(PlayableItem(url: song))
        try #require(rig.wait { rig.engine.snapshot.position > 0.1 })
        let first = try #require(rig.engine.currentSessionForTesting?.carrier)
        rig.engine.pause()
        try rig.sync()
        try rig.plug(nil)
        #expect(!first.isAlive)
        try rig.plug(Self.output())
        #expect(rig.engine.currentSessionForTesting == nil)
        rig.engine.resume()
        try rig.sync()
        let second = try #require(rig.engine.currentSessionForTesting?.carrier)
        try rig.plug(nil)
        #expect(!second.isAlive)
        try rig.plug(Self.output())
        try #require(rig.wait { rig.engine.snapshot.state == .playing && rig.engine.currentSessionForTesting?.carrier != nil })
        let third = try #require(rig.engine.currentSessionForTesting?.carrier)
        rig.engine.pause()
        #expect(rig.wait { !third.isAlive && rig.engine.currentSessionForTesting == nil })
        rig.engine.resume()
        try rig.sync()
        #expect(rig.engine.currentSessionForTesting?.carrier?.isAlive == true)
    }
}
