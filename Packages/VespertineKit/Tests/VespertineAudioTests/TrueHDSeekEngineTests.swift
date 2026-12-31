// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VespertineAudio

/// The engine's side of a seek in TrueHD objects, on a simulated output: sound at the new place within a quarter second
/// however far into the song, the time said never the old one, the channel mix named while it plays, the objects back, and
/// nothing left catching up once another song plays. In the decoder tests' suite, so no other render catches up meanwhile.
extension TrueHDSeekTests {
    struct Watch {
        var sound: Double?
        var oldShown = 0
        var mixNamed = false
        var damageNamed = false
        var objectsBack: Double?
        /// When the render that caught up took over in the decoder, which can be ahead of what is heard.
        var handedOver: Double?
        /// Polls, from the first new sound until the objects were back, that said the objects play.
        var objectsClaimed = 0
        var notes: [String] = []
    }

    @Test("A seek far into a five-minute song is heard within a quarter second, says the channel mix until the objects are back, and never shows the old time")
    func engineSeek() throws {
        let url = try TrueHDSeekTests.song(copies: 150)
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = PlaybackEngine()
        let outputs = Locked<[SimulatedOutput]>([])
        let caps = DeviceCapabilities(sampleRates: [48_000], physicalFormats: [], outputChannels: 2, supportsDoP: false)
        let device = OutputDevice(id: 1, uid: "sim-1", name: "Simulated", manufacturer: "", modelUID: nil, transport: .usb,
                                  nominalSampleRate: 48_000, capabilities: caps, hasHardwareVolume: false, isDefault: true)
        engine.outputListing = { [device] }
        engine.sessionFactory = { [outputs] (_: OutputDevice, plan: OutputPlan) throws -> OutputSession in
            let session = try OutputSession(simulating: plan, rate: plan.deviceSampleRate, bufferFrames: 480)
            outputs.withLock { (list: inout [SimulatedOutput]) in list.append(session.simulated!) }
            return session
        }
        var settings = EngineSettings()
        settings.deviceUID = device.uid
        settings.atmosBySystem = false
        engine.update(settings: settings)
        defer { engine.stopAndWait() }
        func audible() -> Int { outputs.withLock { (list: inout [SimulatedOutput]) -> Int in list.last?.audible ?? 0 } }
        engine.play(PlayableItem(url: url))
        let start = Date().addingTimeInterval(30)
        while Date() < start, !(engine.snapshot.state == .playing && engine.snapshot.position > 2) { Thread.sleep(forTimeInterval: 0.01) }
        try #require(engine.snapshot.state == .playing, "the song never played")
        try #require(engine.snapshot.signalPath?.decoderName.contains("object render") == true)
        var watches: [Watch] = []
        // Far forwards, backwards, and forwards again while the objects catch up.
        for (k, target) in [250.0, 40.0, 200.0].enumerated() {
            var watch = Watch()
            let before = audible()
            let t0 = Date()
            engine.seek(to: target)
            var sawCatchUp = false
            // The objects take as long as the render from the start takes to get there: a few seconds on an idle Mac,
            // much longer on a busy test machine.
            while Date().timeIntervalSince(t0) < 120 {
                let ms = Date().timeIntervalSince(t0) * 1000
                // What is heard first, then what is said: a snapshot is never older than the sound it is checked against.
                let heard = audible()
                let s = engine.snapshot
                if s.position < target - 1 || s.position > target + 40 { watch.oldShown += 1 }
                if watch.sound == nil, heard > before + 48 { watch.sound = ms }
                let running = TrueHDCatchUp.running.withLock { (n: inout Int) -> Int in n }
                if running > 0 { sawCatchUp = true } else if sawCatchUp, watch.handedOver == nil { watch.handedOver = ms }
                if let path = s.signalPath {
                    if path.channelMixHeard, path.decoderName == "FFmpeg TrueHD · 7.1 · Channel mix" { watch.mixNamed = true }
                    if path.decoderName.contains("interrupted") { watch.damageNamed = true }
                    if watch.mixNamed, watch.objectsBack == nil, !path.channelMixHeard, path.decoderName.contains("object render") {
                        watch.objectsBack = ms
                    }
                    if watch.sound != nil, watch.objectsBack == nil, !path.channelMixHeard { watch.objectsClaimed += 1 }
                }
                // The last seek is made while the objects are still catching up from the one before.
                if k == 1, ms > 300 { break }
                if watch.objectsBack != nil, ms > (watch.objectsBack ?? 0) + 200 { break }
                Thread.sleep(forTimeInterval: 0.002)
            }
            watches.append(watch)
            print("TrueHD engine seek to \(target) s: first sound \(watch.sound.map { "\(Int($0)) ms" } ?? "never"), objects back \(watch.objectsBack.map { "\(Int($0)) ms" } ?? "not yet") (taken over in the decoder \(watch.handedOver.map { "\(Int($0)) ms" } ?? "not yet")), old time shown \(watch.oldShown)x")
        }
        for (watch, target) in zip(watches, [250.0, 40.0, 200.0]) {
            #expect((watch.sound ?? .infinity) <= 250, "a seek to \(target) s was heard after \(watch.sound.map { "\(Int($0)) ms" } ?? "never")")
            #expect(watch.oldShown == 0, "a seek to \(target) s showed another time \(watch.oldShown) times")
            #expect(watch.mixNamed, "the channel mix wasn't named after a seek to \(target) s")
            #expect(!watch.damageNamed, "a seek to \(target) s was named as damage")
            #expect(watch.objectsClaimed == 0, "the objects were said to play \(watch.objectsClaimed) times before they were back after a seek to \(target) s")
        }
        #expect(watches[0].objectsBack != nil && watches[2].objectsBack != nil, "the objects never came back")
        // Only a short queue of the channel mix is ahead of what is heard while they catch up, not the whole ring.
        for watch in [watches[0], watches[2]] {
            if let back = watch.objectsBack, let over = watch.handedOver {
                #expect(back - over < 1500, "the objects were heard \(Int(back - over)) ms after they were back")
            }
        }
        // Another song while the objects catch up: the render catching up is gone within a step.
        engine.seek(to: 280)
        let seeking = Date().addingTimeInterval(5)
        while Date() < seeking, !(engine.snapshot.signalPath?.channelMixHeard == true) { Thread.sleep(forTimeInterval: 0.01) }
        let catching = TrueHDCatchUp.running.withLock { (n: inout Int) -> Int in n }
        let other = try #require(Bundle.module.url(forResource: "cue-tag.flac", withExtension: nil, subdirectory: "Fixtures/Formats"))
        engine.play(PlayableItem(url: other))
        let changing = Date().addingTimeInterval(5)
        while Date() < changing, TrueHDCatchUp.running.withLock({ (n: inout Int) -> Int in n }) > 0 { Thread.sleep(forTimeInterval: 0.01) }
        let left = TrueHDCatchUp.running.withLock { (n: inout Int) -> Int in n }
        #expect(catching == 1 && left == 0, "catching up: \(catching) after the seek, \(left) once another song played")
    }
}
