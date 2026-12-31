// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VespertineAudio

/// The signal path says what is heard: the object render with Automatic or Objects, the channel mix once it is heard when
/// chosen, and the channel mix while damaged object data holds the objects back.
@Suite("The signal path names the mix that is heard", .serialized)
struct SceneMixWordingTests {
    static func renders(_ path: SignalPath?) -> Bool {
        guard let path else { return false }
        return path.decoderName.contains("object render") && !path.channelMixHeard && path.heardLayoutName == "7.1.4"
    }

    @Test("Automatic, Objects and Channel mix, while waiting and once heard")
    func choices() throws {
        let url = try SceneMixTests.repeatedJOC(40)
        defer { try? FileManager.default.removeItem(at: url) }
        let run = SceneMixLatencyTests.Run()
        defer { run.engine.stopAndWait() }
        let engine = run.engine
        engine.play(PlayableItem(url: url))
        try #require(run.reached { (s: EngineSnapshot) -> Bool in s.state == .playing && s.signalPath?.sceneMix == .off })
        let bed = try #require(engine.snapshot.signalPath?.source.bedChannels)
        let bedName = ChannelLayouts.name(channels: bed)
        #expect(Self.renders(engine.snapshot.signalPath), "Automatic: \(engine.snapshot.signalPath?.decoderName ?? "-")")

        engine.setSceneMix(.channels)
        // While the choice waits, the objects still play and the path says so.
        var waitedOnObjects = true
        let chosen = Date()
        while Date().timeIntervalSince(chosen) < 5 {
            let s = engine.snapshot
            // The snapshot shows the choice from the engine's next turn on.
            guard s.signalPath?.sceneMix == .channels else { Thread.sleep(forTimeInterval: 0.002); continue }
            if s.signalPath?.sceneMixPending == false { break }
            if !Self.renders(s.signalPath) { waitedOnObjects = false }
            Thread.sleep(forTimeInterval: 0.002)
        }
        #expect(waitedOnObjects, "the channel mix was named before it was heard")
        try #require(run.reached { (s: EngineSnapshot) -> Bool in s.signalPath?.sceneMix == .channels && s.signalPath?.sceneMixPending == false })
        let heard = try #require(engine.snapshot.signalPath)
        #expect(heard.channelMixHeard)
        #expect(heard.decoderName == "FFmpeg E-AC-3 · \(bedName) · Channel mix", "Channel mix: \(heard.decoderName)")
        #expect(heard.heardLayoutName == bedName)
        #expect(heard.sceneMix == .channels)

        engine.setSceneMix(.objects)
        #expect(run.reached(5) { (s: EngineSnapshot) -> Bool in s.signalPath?.sceneMix == .objects && s.signalPath?.sceneMixPending == false && Self.renders(s.signalPath) },
                "Objects: \(engine.snapshot.signalPath?.decoderName ?? "-")")
        engine.setSceneMix(.off)
        #expect(run.reached(5) { (s: EngineSnapshot) -> Bool in s.signalPath?.sceneMix == .off && Self.renders(s.signalPath) },
                "Automatic again: \(engine.snapshot.signalPath?.decoderName ?? "-")")
    }

    @Test("While damaged object data holds the objects back, the channel mix is named, and the objects again after")
    func damage() throws {
        let clean = try SceneMixTests.repeatedJOC(20)
        defer { try? FileManager.default.removeItem(at: clean) }
        var data = try Data(contentsOf: clean)
        // A byte in the fourth repetition (about 2.4 s in) fails its packet's check.
        data[3 * 102_400 + 5_000] ^= 0x5a
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ec3")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let run = SceneMixLatencyTests.Run()
        defer { run.engine.stopAndWait() }
        let engine = run.engine
        engine.play(PlayableItem(url: url))
        try #require(run.reached { (s: EngineSnapshot) -> Bool in s.state == .playing })
        let bed = try #require(engine.snapshot.signalPath?.source.bedChannels)
        var onBed: SignalPath?
        var after = false
        let start = Date()
        while Date().timeIntervalSince(start) < 12 {
            let s = engine.snapshot
            if let path = s.signalPath, path.decoderName.contains("channel bed") { onBed = onBed ?? path }
            if onBed != nil, Self.renders(s.signalPath) { after = true; break }
            Thread.sleep(forTimeInterval: 0.002)
        }
        let held = try #require(onBed, "the damage never showed")
        #expect(held.channelMixHeard)
        #expect(held.heardLayoutName == ChannelLayouts.name(channels: bed))
        #expect(after, "the objects were never named again")
    }
}
