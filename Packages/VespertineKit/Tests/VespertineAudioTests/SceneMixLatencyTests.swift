// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import Testing
@testable import VespertineAudio

/// A mix chosen during ordinary playback, with the whole ring queued, is heard as soon as a later switch, and the
/// objects around it are the uninterrupted decode's own samples: nothing repeated, lost or moved.
@Suite("Choosing a mix during ordinary playback", .serialized)
struct SceneMixLatencyTests {
    final class Run {
        let engine = PlaybackEngine()
        let outputs = Locked<[SimulatedOutput]>([])
        let capacity = Double(OutputSession.ringFrames(rate: 48_000, channels: 12))
        var output: SimulatedOutput { outputs.withLock { $0.last! } }

        init() {
            let caps = DeviceCapabilities(sampleRates: [48_000], physicalFormats: [], outputChannels: 12, supportsDoP: false)
            let device = OutputDevice(id: 1, uid: "sim-1", name: "Simulated", manufacturer: "", modelUID: nil, transport: .usb,
                                      nominalSampleRate: 48_000, capabilities: caps, hasHardwareVolume: false, isDefault: true)
            engine.outputListing = { [device] }
            engine.sessionFactory = { [outputs] _, plan in
                let session = try OutputSession(simulating: plan, rate: plan.deviceSampleRate, bufferFrames: 480)
                let output = session.simulated!
                output.captures = true
                outputs.withLock { $0.append(output) }
                return session
            }
            var settings = EngineSettings()
            settings.deviceUID = device.uid
            settings.atmosBySystem = false
            engine.update(settings: settings)
        }

        func queued() -> Int { Int((engine.snapshot.bufferFill * capacity).rounded()) }

        func reached(_ seconds: Double = 20, _ check: (EngineSnapshot) -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            repeat {
                if check(engine.snapshot) { return true }
                Thread.sleep(forTimeInterval: 0.002)
            } while Date() < end
            return false
        }
    }

    /// The file decoded with the comparison off, interleaved like the capture.
    static func reference(_ urls: [URL]) throws -> [Float] {
        var all: [Float] = []
        for url in urls {
            let decoder = JOCDecoder(url: url, source: try ElementaryDolbySource(url: url), stream: nil, sceneLayout: .surround714)
            try decoder.open()
            let pcm = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 4_096))
            while true {
                try decoder.decode(into: pcm, length: 4_096)
                let n = Int(pcm.frameLength)
                if n == 0 { break }
                for i in 0..<n { for c in 0..<12 { all.append(pcm.floatChannelData![c][i]) } }
            }
        }
        return all
    }

    /// The reference frame each captured frame should be. Silence the output adds while it holds (a pause mutes before it
    /// stops) takes no music frame; every other captured frame takes the next one. So a lost or repeated frame shows as a
    /// difference from there on, while a held output does not.
    static func alignment(_ captured: [Float], _ reference: [Float]) -> (map: [Int?], held: [Range<Int>]) {
        func silent(_ x: [Float], _ f: Int) -> Bool { (0..<12).allSatisfy { x[f * 12 + $0] == 0 } }
        var map: [Int?] = []
        var held: [Range<Int>] = []
        var r = 0
        for f in 0..<(captured.count / 12) {
            if r >= reference.count / 12 {
                map.append(nil)
            } else if silent(captured, f), !silent(reference, r) {
                map.append(nil)
                if let last = held.last, last.upperBound == f { held[held.count - 1] = last.lowerBound..<(f + 1) } else { held.append(f..<(f + 1)) }
            } else {
                map.append(r)
                r += 1
            }
        }
        return (map, held)
    }

    static func differs(_ captured: [Float], _ reference: [Float], _ map: [Int?], _ f: Int) -> Bool {
        guard f < map.count, let r = map[f] else { return false }
        return (0..<12).contains { (c: Int) -> Bool in
            let difference: Float = captured[f * 12 + c] - reference[r * 12 + c]
            return abs(difference) > 1e-6
        }
    }

    /// The earliest captured frame at or after `from` whose music differs from the reference.
    static func firstDifference(_ captured: [Float], _ reference: [Float], _ map: [Int?], from: Int, to: Int) -> Int? {
        (from..<min(to, map.count)).firstIndex { differs(captured, reference, map, $0) }
    }

    @Test("A choice during ordinary playback is heard within half a second at many places, paused and repeated; near the end it waits")
    func latency() throws {
        let url = try SceneMixTests.repeatedJOC(60)
        defer { try? FileManager.default.removeItem(at: url) }
        let reference = try Self.reference([url])
        let run = Run()
        defer { run.engine.stopAndWait() }
        let engine = run.engine
        engine.play(PlayableItem(url: url))
        try #require(run.reached { $0.state == .playing && $0.signalPath?.sceneMix == .off })
        // Each choice: when it was made (rendered frames) and what to expect.
        var firstChoices: [(at: Int, label: String)] = []
        var pendingSeen = 0
        // The test file repeats a 0.8 s clip (38,400 frames). Within two packets after each join a fresh decoder can't start
        // (the join isn't a continuous stream), so there, as after damage, the choice waits for the queue. The switch frame
        // is the playhead plus the 16,800-frame lead plus up to a few buffers: wait for a moment that puts it clear of that.
        func clearOfJoin(_ burst: Int = 0) {
            _ = run.reached(1) { _ in
                let r: Int = (run.output.rendered + 16_800) % 38_400
                return r >= 3_400 && r + burst <= 32_000
            }
        }
        func choose(_ label: String) {
            clearOfJoin()
            let at = run.output.rendered
            engine.setSceneMix(.channels)
            firstChoices.append((at, label))
        }
        func backToAutomatic() throws {
            // Heard (or given up on) before the next choice, so one choice can't overtake another unheard.
            _ = run.reached(3) { _ in run.output.rendered > firstChoices.last!.at + 24_000 }
            // Timed from the switch back itself, as on a busy Mac it is made late: it is heard within half a second too, and
            // the samples compared below (the last 0.2 s before the next choice) all come after that.
            clearOfJoin()
            let back = run.output.rendered
            engine.setSceneMix(.objects)
            try #require(run.reached(5) { _ in run.output.rendered > back + 24_000 + 2 * 48_000 / 10 })
            engine.setSceneMix(.off)
            // Ordinary playback again: the ring fills past the short lead (seconds, as fast as the decoder goes).
            try #require(run.reached(40) { _ in run.queued() >= 2 * 48_000 }, "queued \(run.queued()) after Automatic")
        }
        // Near the start: as soon as the song plays.
        try #require(run.reached { $0.position > 0 })
        choose("start")
        if run.reached(0.2, { $0.signalPath?.sceneMixPending == true }) { pendingSeen += 1 }
        try #require(run.reached(5) { $0.signalPath?.sceneMixPending == false })
        try backToAutomatic()
        // Many places in the song.
        for i in 0..<5 {
            Thread.sleep(forTimeInterval: 0.05 * Double(i))
            choose("place \(i + 1)")
            try backToAutomatic()
        }
        // Paused: heard soon after resuming.
        clearOfJoin()
        engine.pause()
        try #require(run.reached { $0.state == .paused })
        engine.setSceneMix(.channels)
        let paused = run.output.rendered
        engine.resume()
        try #require(run.reached { $0.state == .playing })
        firstChoices.append((max(paused, run.output.rendered), "paused"))
        try backToAutomatic()
        // Rapid repeated choices, ending on the channel mix.
        var rapid = 0
        clearOfJoin(4_800)
        // On a busy Mac the sleeps stretch, so the first of them can be heard before the last is made.
        let rapidBegan = run.output.rendered
        for mix in [SceneMix.channels, .objects, .off, .channels, .off, .objects, .channels] {
            rapid = run.output.rendered
            engine.setSceneMix(mix)
            Thread.sleep(forTimeInterval: 0.01)
        }
        // Timed from the last of them.
        firstChoices.append((rapid, "rapid"))
        try backToAutomatic()
        // Near the end: less than a lead left after the choice is still heard, and the song ends normally.
        let total = reference.count / 12
        try #require(run.reached(60) { _ in run.output.rendered >= total - 30_000 })
        choose("end")
        // The last song has finished decoding: what is queued plays out, and the control says the choice is waiting.
        #expect(run.reached(0.5) { $0.signalPath?.sceneMixPending == true }, "the choice near the end is shown as waiting")
        try #require(run.reached(10) { $0.state != .playing || run.output.rendered >= total + 48_000 })
        engine.setSceneMix(.off)

        let captured = run.output.captured
        #expect(run.engine.snapshot.underruns == 0)
        let (map, held) = Self.alignment(captured, reference)
        var report: [String] = []
        var latencies: [(String, Int?)] = []
        for (n, choice) in firstChoices.enumerated() {
            let next = n + 1 < firstChoices.count ? firstChoices[n + 1].at : captured.count / 12
            // Up to the switch the objects are the uninterrupted decode's samples (nothing repeated, lost or moved).
            let heard = Self.firstDifference(captured, reference, map, from: max(2_400, choice.at), to: next)
            let latency = heard.map { $0 - choice.at }
            report.append("\(choice.label): chosen at \(choice.at), heard after \(latency.map(String.init) ?? "never") frames")
            latencies.append((choice.label, latency))
        }
        // The output held only while paused (no underruns): nothing else adds silence.
        let pause = (firstChoices.last { $0.label == "paused" }?.at ?? 0)
        #expect(held.allSatisfy { $0.upperBound <= 4_800 || ($0.upperBound <= pause + 48_000 && $0.lowerBound >= pause - 4 * 48_000) }, "held \(held)")
        print("SCENE-LATENCY " + report.joined(separator: "; ") + "; pending shown \(pendingSeen); output held \(held.map { "\($0.lowerBound)-\($0.upperBound)" })")
        for (label, latency) in latencies where label != "end" || latency != nil {
            #expect(latency != nil && latency! <= 24_000, "\(label): heard after \(latency.map(String.init) ?? "never") frames")
        }
        // Back on objects or Automatic after each choice: the same samples at the same place as the uninterrupted decode.
        for (n, choice) in firstChoices.enumerated() where n + 1 < firstChoices.count {
            let next = firstChoices[n + 1]
            let end = next.label == "rapid" ? rapidBegan : next.at
            let window = (end - 2 * 48_000 / 10) ..< end
            let wrong = window.filter { Self.differs(captured, reference, map, $0) }.count
            #expect(wrong == 0, "\(choice.label): \(wrong) frames differ before the next choice")
        }
    }

    @Test("Across a gapless join the choice starts with the next song and waits until then")
    func join() throws {
        let one = try SceneMixTests.repeatedJOC(10)
        let two = try SceneMixTests.repeatedJOC(30)
        defer { for url in [one, two] { try? FileManager.default.removeItem(at: url) } }
        let reference = try Self.reference([one, two])
        let a = PlayableItem(url: one), b = PlayableItem(url: two)
        let run = Run()
        defer { run.engine.stopAndWait() }
        let engine = run.engine
        engine.nextItemProvider = { $0.id == a.id ? b : nil }
        engine.play(a)
        let join = 10 * 38_400
        // The opening song (8 s) is decoded to its end and a second of the next one is queued behind it.
        try #require(run.reached { $0.state == .playing && $0.item?.id == a.id && $0.signalPath?.sceneMix == .off })
        try #require(run.reached(20) { _ in run.queued() > join - run.output.rendered + 48_000 && run.output.rendered > 48_000 })
        let chosenAt = run.output.rendered
        engine.setSceneMix(.channels)
        #expect(run.reached(1) { $0.signalPath?.sceneMixPending == true }, "shown as waiting")
        try #require(run.reached(20) { $0.item?.id == b.id && $0.signalPath?.sceneMixPending == false })
        try #require(run.reached(5) { _ in run.output.rendered > join + 48_000 })
        engine.setSceneMix(.off)
        try #require(run.reached(10) { _ in run.output.rendered > join + 3 * 48_000 })
        let captured = run.output.captured
        let (map, _) = Self.alignment(captured, reference)
        let heard = try #require(Self.firstDifference(captured, reference, map, from: chosenAt, to: map.count), "never heard")
        print("SCENE-JOIN chosen at \(chosenAt), heard after \(heard - chosenAt) frames, join at \(join); underruns \(engine.snapshot.underruns)")
        // Heard from the next song's opening frames (its fade in), not earlier, and nothing before it changed.
        #expect(heard >= join - 480 && heard <= join + 24_000)
        #expect(engine.snapshot.underruns == 0)
    }
}
