// SPDX-License-Identifier: GPL-3.0-or-later
import CoreAudio
import Foundation
import Testing
@testable import VespertineAudio

extension ReceiverSessionTests {
    @Test("With both HDMI options on, exhausted native MAT goes straight to PCM and remembers each rejection")
    func nativeExhaustion() throws {
        let rig = Rig { $0.carrier == nil ? nil : kAudioDeviceUnsupportedFormatError }
        let a = TrueHDOutputTests.mat(768_000, channels: 2)
        let b = TrueHDOutputTests.mat(192_000, channels: 8)
        rig.settings.packTrueHDDeviceUIDs = ["port"]
        rig.engine.update(settings: rig.settings)
        try rig.plug(Self.output(TrueHDOutputTests.receiver([a, b])))
        for _ in 0..<2 {
            let local = try rig.play("truehd-tones.mka")
            #expect(local.mode == .pcm && local.packed == nil && local.receiverFallback == .refused)
        }
        let plans = rig.attempts.withLock { $0 }
        #expect(plans.map(\.deviceSampleRate) == [768_000, 192_000, 48_000, 48_000])
        #expect(plans.allSatisfy { $0.packed == nil })
    }

    @Test("A packed song retries a different MAT ID at the fixed music rate, leaving native MAT independent")
    func packedAlternate() throws {
        let first = BitstreamFormat.trueHDFormatID, alternate = BitstreamFormat.trueHDThirdFormatID
        let rig = Rig { $0.packed?.formatID == first ? kAudioDeviceUnsupportedFormatError : nil }
        let formats = [first, alternate].flatMap { LinkFormatTests.encoded($0, [768_000]) }
        rig.settings.packTrueHDDeviceUIDs = ["port"]
        rig.settings.ratePolicies["port"] = .fixed(96_000)
        rig.engine.update(settings: rig.settings)
        try rig.plug(Self.output(TrueHDOutputTests.receiver(formats)))
        for _ in 0..<2 {
            let packed = try rig.play("truehd-source.flac")
            #expect(packed.deviceSampleRate == 96_000 && packed.packed?.formatID == alternate)
        }
        #expect(rig.attempts.withLock { $0.compactMap { $0.packed?.formatID } } == [first, alternate, alternate])
        #expect(try rig.play("truehd-tones.mka").encodedFormatID == first)
    }

    @Test("After a seek the first rendered words and playhead both start at the enclosing Dolby burst",
          arguments: ["dolby-digital-tones.ac3", "dolby-digital-plus-tones.ec3"])
    func renderedSeek(_ name: String) throws {
        let rig = Rig()
        let plan = try rig.play(name)
        try #require(plan.mode == .bitstream)
        let frames = Int(plan.deviceSampleRate * 0.032)
        let original = try #require(rig.engine.currentSessionForTesting?.simulated)
        original.captures = true
        try #require(original.advance(seconds: 0.128))
        let expected = Array(original.captured[(frames * 4)..<(frames * 6)])
        original.captures = false
        rig.engine.seek(to: 0.081)
        try rig.sync()
        let output = try #require(rig.engine.currentSessionForTesting?.simulated)
        output.captures = true
        try #require(output.advance(seconds: 0.032))
        let actual = output.captured
        #expect(actual.prefix(2).map { $0 * 32_768 } == [Float(Int16(bitPattern: 0xf872)), Float(0x4e1f)])
        #expect(actual.elementsEqual(expected))
        #expect(rig.wait { abs(rig.engine.snapshot.position - 0.096) < 0.0001 })
    }

    @Test("A rejected legacy link never becomes a second burst path and a new connection clears it")
    func legacyRefusal() throws {
        let rejected = Locked(true)
        let rig = Rig { plan in
            plan.mode == .bitstream && rejected.withLock { $0 } ? kAudioDeviceUnsupportedFormatError : nil
        }
        let port = Self.output(TrueHDOutputTests.receiver(nil))
        try rig.plug(port)
        let file = "dolby-digital-tones.ac3"
        #expect(try rig.play(file).receiverFallback == .refused)
        rejected.withLock { $0 = false }
        #expect(try rig.play(file).receiverFallback == .refused)
        #expect(rig.attempts.withLock { $0.map(\.mode) } == [.bitstream, .pcm, .pcm])
        try rig.plug(nil)
        try rig.plug(port)
        #expect(try rig.play(file).carrier == .iecOverPCM(rate: 48_000))
    }
}

extension DACSweepTests {
    @Test("An unsupported DoP format converts once, while reconnecting restores native DSD")
    func dopReadbackRefusal() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = try SweepTrack.dsd64.make(in: directory)
        let engine = PlaybackEngine()
        defer { engine.stopAndWait() }
        let dac = SweepDAC.dop64
        let output = dac.device()
        let present = Locked(true)
        let attempts = Locked<[OutputPlan.Mode]>([])
        let refuse = Locked(true)
        engine.outputListing = { present.withLock { $0 ? [output] : [] } }
        engine.sessionFactory = { device, plan in
            attempts.withLock { $0.append(plan.mode) }
            if plan.mode == .dop, refuse.withLock({ $0 }) {
                throw CoreAudioError(kAudioDeviceUnsupportedFormatError, "DoP format")
            }
            return try dac.open(device, plan, exclusive: false)
        }
        var settings = EngineSettings()
        settings.deviceUID = output.uid
        settings.dopDeviceUIDs = [output.uid]
        engine.update(settings: settings)
        for _ in 0..<2 {
            engine.play(item)
            try #require(engine.waitForCommandsForTesting(timeout: 10))
            let plan = try #require(engine.currentSessionForTesting?.plan)
            #expect(plan.dsdConvertedToPCM && !plan.dopAvailable && plan.reason.contains("DoP"))
            engine.stopAndWait()
            refuse.withLock { $0 = false }
        }
        for state in [false, true] {
            present.withLock { $0 = state }
            engine.devicesChanged()
            try #require(engine.waitForCommandsForTesting(timeout: 10))
        }
        engine.play(item)
        try #require(engine.waitForCommandsForTesting(timeout: 10))
        #expect(attempts.withLock { $0 } == [.dop, .pcm, .pcm, .dop])
        #expect(engine.currentSessionForTesting?.applied.exclusive == true)
    }
}
