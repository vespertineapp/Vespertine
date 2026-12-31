// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import CVespertineDTS
import Foundation
import SFBAudioEngine
import Testing
import VespertineAnalysisCore
@testable import VespertineAudio

@Suite("Switch between aligned renders", .serialized)
struct SceneMixTests {
    @Test(arguments: TrueHDScene.available ? [0, 1, 2] : [1, 2])
    func compare(_ index: Int) throws {
        let url: URL
        if index == 0 { url = try #require(TrueHDScene.url) }
        else {
            url = try #require(Bundle.module.url(forResource: index == 1 ? "joc-714.ec3" : "joc-916.ec3",
                                                 withExtension: nil, subdirectory: "Fixtures/Formats"))
        }
        let layout: ImmersiveLayout = index == 2 ? .surround916 : .surround714
        let channels = layout.roles.count
        let frames = index == 0 ? 96_000 : 38_400
        let order = index == 0 ? Array(0..<8) : [0, 1, 2, 3, 6, 7]
        func open() throws -> PCMDecoding {
            if index == 0 { return try SourceOpener.pcmDecoder(for: url) }
            let decoder = JOCDecoder(url: url, source: try ElementaryDolbySource(url: url), stream: nil, sceneLayout: layout)
            try decoder.open()
            return decoder
        }
        func read(_ decoder: PCMDecoding, map: [Int], events: [Int] = []) throws -> [Float] {
            let format = decoder.processingFormat
            try #require(Int(format.channelCount) == map.count && format.sampleRate == 48_000)
            let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 997))
            var result = [Float](repeating: 0, count: frames * channels)
            var offset = 0, step = 0
            while offset < frames {
                if step < events.count, events[step] == offset {
                    let source = try #require(decoder as? SceneMixDecoding)
                    source.comparison.mode = step.isMultiple(of: 2) ? .channels : .objects
                    step += 1
                }
                let limit = step < events.count ? events[step] : frames
                let want = min(997, limit - offset)
                try #require(want > 0)
                try decoder.decode(into: pcm, length: UInt32(want))
                try #require(Int(pcm.frameLength) == want && decoder.processingFormat == format)
                for (c, target) in map.enumerated() {
                    for i in 0..<want { result[(offset + i) * channels + target] = pcm.floatChannelData![c][i] }
                }
                offset += want
                try #require(decoder.position == Int64(offset))
            }
            try decoder.decode(into: pcm)
            try #require(step == events.count && pcm.frameLength == 0 && decoder.position == Int64(frames))
            try #require(result.allSatisfy { $0.isFinite })
            return result
        }
        let all = Array(0..<channels)
        let clean = try open()
        let control = try #require(clean as? SceneMixDecoding)
        try #require(control.canCompare && control.comparison.mode == .off)
        let scene = try read(clean, map: all)
        // Compare off with the packet renderer before routing or gain.
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let size = index == 0 ? 546_456 : 102_400
        let bytes = try #require(try input.read(upToCount: size + 1))
        try #require(bytes.count == size)
        var block = [Float](repeating: 0, count: 4096 * channels)
        var offset = 0
        func match(_ n: Int32) throws {
            guard (0...4096).contains(n) else { throw DTSError.decoding }
            let end = offset + Int(n) * channels
            guard end <= scene.count, block.prefix(end - offset).elementsEqual(scene[offset..<end]) else {
                throw DTSError.decoding
            }
            offset = end
        }
        if index == 0 {
            let handle = try #require(vthd_open())
            defer { vthd_close(handle) }
            let units = TrueHDUnits.split(Array(bytes)).units
            try #require(units.count == 2400)
            for unit in units {
                guard (8...8190).contains(unit.count) else { throw DTSError.decoding }
                try match(vthd_push(handle, unit, Int32(unit.count), &block, 40))
            }
        } else {
            let handle = try #require(vjoc_open_scene(layout.wide))
            defer { vjoc_close(handle) }
            for i in stride(from: 0, to: size, by: 4096) {
                try match(vjoc_push(handle, Array(bytes[i..<(i + 4096)]), 4096, &block, 4096))
            }
            try match(vjoc_push(handle, nil, 0, &block, 4096))
        }
        try #require(offset == scene.count)
        let selected = try open()
        let source = try #require(selected as? SceneMixDecoding)
        source.comparison.mode = .channels
        let matched = try read(selected, map: all)
        let reference: PCMDecoding
        if index == 0 { reference = try SourceOpener.pcmDecoder(for: url, renderDolbyObjects: false) }
        else {
            let reader = FFmpegDecoder(url: url)
            try reader.open()
            reference = reader
        }
        let bed = try read(reference, map: order)
        // Fit each level away from its ramp to a separate channel decode.
        var bedError = 0.0
        for start in stride(from: 0, to: frames, by: 2400) {
            let range = ((start + 240) * channels)..<((start + 2400) * channels)
            var xy = 0.0, xx = 0.0
            for i in range {
                xy += Double(bed[i]) * Double(matched[i])
                xx += Double(bed[i]) * Double(bed[i])
            }
            let gain = xx > 1e-12 ? min(2, max(0.5, xy / xx)) : 1
            for i in range { bedError = max(bedError, abs(Double(matched[i]) - Double(bed[i]) * gain)) }
        }
        try #require(bedError < 0.000001)
        let weights: [Double] = all.map { c in
            if c == 3 { return 0 }
            return [6, 7, 12, 13].contains(c) ? 1.41 : 1
        }
        func steps(_ x: [Float]) -> [Double] {
            var meter = LoudnessMeter(sampleRate: 48_000, channels: channels, weights: weights)
            x.withUnsafeBufferPointer { meter.add($0.baseAddress!, frames: frames) }
            return meter.steps
        }
        let a = steps(scene), b = steps(matched)
        let delta = try #require(LoudnessMeter.integrated(a)) - (try #require(LoudnessMeter.integrated(b)))
        let peak = try #require(zip(LoudnessMeter.blocks(a), LoudnessMeter.blocks(b)).map { abs(10 * log10($0 / $1)) }.max())
        print("Mix input \(index), channel residual \(bedError), integrated \(delta) LU, max block \(peak) LU")
        try #require(abs(delta) <= 0.5 && peak <= 0.5)
        var seed: UInt32 = 0x5a18
        var points: [Int] = []
        for i in 0..<20 {
            seed = 1_664_525 &* seed &+ 1_013_904_223
            points.append(i * frames / 20 + Int(seed) % (frames / 20 - 240))
        }
        for commands in [points, (0..<200).map { 530 + 71 * $0 }] {
            let decoder = try open()
            let live = try #require(decoder as? SceneMixDecoding)
            live.comparison.mode = .objects
            let output = try read(decoder, map: all, events: commands)
            var target = 0, phase = 0, event = 0
            var residual: Float = 0, step: Float = 0, fade: Float = 0
            var last = [Float](repeating: 0, count: channels)
            for f in 0..<frames {
                if event < commands.count && f == commands[event] {
                    target = 240 - target
                    event += 1
                }
                phase += target > phase ? 1 : target < phase ? -1 : 0
                let t = Double(phase) / 240
                for c in all {
                    let i = f * channels + c
                    let ideal = Double(scene[i]) * (1 - t) + Double(matched[i]) * t
                    let error = output[i] - Float(ideal)
                    if phase == target {
                        residual = max(residual, abs(error))
                        step = max(step, abs(error - last[c]))
                    } else { fade = max(fade, abs(error)) }
                    last[c] = error
                }
            }
            print("Mix input \(index), commands \(event), outside \(residual), step \(step), fade \(fade)")
            try #require(step <= 0.001 && residual <= 0.001 && fade <= 0.000001)
        }
        for position in [7200, 37_950, 0] {
            try selected.seek(to: Int64(position))
            try #require(source.comparison.mode == .channels)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: selected.processingFormat, frameCapacity: 187))
            try selected.decode(into: buffer)
            try #require(buffer.frameLength == 187)
            for c in all {
                let expected = (0..<187).map { matched[(position + $0) * channels + c] }
                let actual = UnsafeBufferPointer(start: buffer.floatChannelData![c], count: 187)
                #expect(expected.elementsEqual(actual))
            }
        }
    }
}

extension SceneMixTests {
    @Test("A partial or invalid pair cannot be mixed")
    func invalid() throws {
        let comparison = SceneComparison(layout: .surround714)
        comparison.mode = .channels
        let valid = [Float](repeating: 0.1, count: 12)
        var seed: UInt32 = 221
        for n in [0, 1, 11, 13, 35, 2401 * 12] {
            let data: [Float] = (0..<n).map { _ in
                seed = 1_664_525 &* seed &+ 1_013_904_223
                return Float(bitPattern: seed)
            }
            #expect(throws: DTSError.self) { try comparison.append(data[...], mix: valid[...]) }
        }
        for bad in [Float.infinity, -.infinity, .nan, .greatestFiniteMagnitude] {
            var corrupt = valid
            corrupt[3] = bad
            #expect(throws: DTSError.self) { try comparison.append(valid[...], mix: corrupt[...]) }
            #expect(throws: DTSError.self) { try comparison.append(corrupt[...], mix: valid[...]) }
        }
        let recovery = try SceneRecovery(trueHD: false, layout: .surround714)
        try recovery.enqueue([], frames: 1536)
        _ = try recovery.output([Float](repeating: 0, count: 1536 * 12), frames: 1536)
        #expect(!recovery.canCompare)
    }

    @Test("Only intact pairs remain selectable during playback")
    func damage() throws {
        let url = try #require(Bundle.module.url(forResource: "joc-714.ec3", withExtension: nil, subdirectory: "Fixtures/Formats"))
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var data = try #require(try input.read(upToCount: 25 * 4096 + 1))
        try #require(data.count == 25 * 4096)
        data[10 * 4096 - 1] ^= 16
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ec3")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        let decoder = try #require(SourceOpener.pcmDecoder(for: file) as? JOCDecoder)
        try #require(decoder.canCompare)
        decoder.comparison.mode = .channels
        let buf = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 38_400))
        try decoder.decode(into: buf)
        try #require(buf.frameLength == 38_400 && decoder.canCompare)
        for c in 0..<12 {
            let samples = UnsafeBufferPointer(start: buf.floatChannelData![c], count: 38_400)
            try #require(samples.allSatisfy { $0.isFinite })
            if c >= 8 { #expect(samples.suffix(20_000).allSatisfy { $0 == 0 }) }
        }
        let normal = try #require(SourceOpener.pcmDecoder(for: file) as? JOCDecoder)
        let reference = try #require(AVAudioPCMBuffer(pcmFormat: normal.processingFormat, frameCapacity: 38_400))
        try normal.decode(into: reference)
        try #require(reference.frameLength == buf.frameLength)
        let start = Int(try #require(normal.bedStart))
        let back = Int(try #require(normal.objectStart))
        try #require(start > 0 && start < back && back + 240 < 38_400)
        #expect(normal.objectStart == decoder.objectStart)
        for c in 0..<12 {
            let actual = UnsafeBufferPointer(start: buf.floatChannelData![c] + start, count: back - start)
            let expected = UnsafeBufferPointer(start: reference.floatChannelData![c] + start, count: back - start)
            #expect(actual.elementsEqual(expected))
        }
        try decoder.seek(to: 0)
        #expect(decoder.canCompare && decoder.comparison.mode == .channels)
    }
}

extension SceneMixTests {
    @Test("Selection follows pause, seek, output change and a gapless join", .enabled(if: TrueHDScene.available))
    func playback() throws {
        func device(_ id: UInt32) -> OutputDevice {
            let caps = DeviceCapabilities(sampleRates: [48_000], physicalFormats: [], outputChannels: 12, supportsDoP: false)
            return OutputDevice(id: id, uid: "sim-\(id)", name: "Simulated", manufacturer: "", modelUID: nil,
                                transport: .usb, nominalSampleRate: 48_000, capabilities: caps,
                                hasHardwareVolume: false, isDefault: id == 1)
        }
        let a = device(1), b = device(2)
        let engine = PlaybackEngine()
        defer { engine.stopAndWait() }
        let outputs = Locked<[SimulatedOutput]>([])
        engine.outputListing = { [a, b] }
        engine.sessionFactory = { _, plan in
            let session = try OutputSession(simulating: plan, rate: plan.deviceSampleRate, bufferFrames: 480)
            let output = try #require(session.simulated)
            output.captures = true
            outputs.withLock { $0.append(output) }
            return session
        }
        let url = try #require(TrueHDScene.url)
        let one = PlayableItem(url: url), two = PlayableItem(url: url)
        engine.nextItemProvider = { $0.id == one.id ? two : nil }
        func reached(_ check: (EngineSnapshot) -> Bool) -> Bool {
            // Generous: a loaded machine can take seconds to seek, replay and reopen the output.
            let end = Date().addingTimeInterval(20)
            repeat {
                if check(engine.snapshot) { return true }
                Thread.sleep(forTimeInterval: 0.005)
            } while Date() < end
            return false
        }
        var settings = EngineSettings()
        settings.deviceUID = a.uid
        engine.update(settings: settings)
        // Chosen before the song starts, so the short lead applies from its start (off queues the whole song).
        engine.setSceneMix(.objects)
        engine.play(one)
        try #require(reached { $0.signalPath?.sceneMix == .objects && $0.position > 0.1 })
        let captured = try #require(outputs.withLock { $0.last })
        // Where the output stands, exactly (the snapshot's position can lag it under load).
        let asked = captured.rendered
        engine.setSceneMix(.channels)
        // Heard within the lead, a decoded chunk, one device buffer and the fade, wherever the playhead stood.
        let lead = PlaybackEngine.sceneMixLead(rate: 48_000, bufferFrames: 480)
        let quiet = asked + lead + 4_096 + 480 + 240
        try #require(quiet + 4_800 < 96_000)
        try #require(reached { $0.signalPath?.sceneMix == .channels && captured.rendered > quiet + 4_800 })
        try #require(captured.channelCount == 12)
        let samples = captured.captured
        try #require(samples.count >= (quiet + 4_800) * 12)
        func height(_ range: Range<Int>) -> Float {
            range.reduce(Float.zero) { max($0, abs(samples[$1 * 12 + 8])) }
        }
        #expect(height(2500..<4600) > 0.001)
        #expect(height(quiet..<(quiet + 4_800)) < 0.000001)
        #expect(outputs.withLock { $0.count } == 1)
        engine.pause()
        try #require(reached { $0.state == .paused && $0.signalPath?.sceneMix == .channels })
        engine.seek(to: 1.1)
        try #require(reached { $0.state == .paused && abs($0.position - 1.1) < 0.04 && $0.signalPath?.sceneMix == .channels })
        settings.deviceUID = b.uid
        engine.update(settings: settings)
        engine.resume()
        try #require(reached { $0.state == .playing && $0.signalPath?.deviceUID == b.uid && $0.signalPath?.sceneMix == .channels })
        let sessions = outputs.withLock { $0.count }
        try #require(reached { $0.item?.id == two.id && $0.signalPath?.sceneMix == .channels && $0.position > 0.2 })
        #expect(outputs.withLock { $0.count } == sessions)
        #expect(engine.snapshot.underruns == 0)
        engine.setSceneMix(.off)
        try #require(reached { $0.signalPath?.sceneMix == .off })
        let plain = try #require(Bundle.module.url(forResource: "truehd-tones.thd", withExtension: nil, subdirectory: "Fixtures"))
        engine.play(PlayableItem(url: plain))
        #expect(reached { $0.item?.url == plain && $0.signalPath != nil && $0.signalPath?.sceneMix == nil })
    }
}

extension SceneMixTests {
    /// The 0.8 s JOC fixture, repeated into one elementary stream long enough that the output ring cannot hold all of it.
    static func repeatedJOC(_ count: Int) throws -> URL {
        let url = try #require(Bundle.module.url(forResource: "joc-714.ec3", withExtension: nil, subdirectory: "Fixtures/Formats"))
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let bytes = try #require(try input.read(upToCount: 102_401))
        try #require(bytes.count == 102_400 && (1...1_000).contains(count))
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ec3")
        try Data(repeating: 0, count: 0).write(to: copy)
        let out = try FileHandle(forWritingTo: copy)
        defer { try? out.close() }
        for _ in 0..<count { try out.write(contentsOf: bytes) }
        return copy
    }

    @Test("Off keeps the ordinary output lead; a chosen mix shortens it without a gap")
    func lead() throws {
        let caps = DeviceCapabilities(sampleRates: [48_000], physicalFormats: [], outputChannels: 12, supportsDoP: false)
        let device = OutputDevice(id: 1, uid: "sim-1", name: "Simulated", manufacturer: "", modelUID: nil, transport: .usb,
                                  nominalSampleRate: 48_000, capabilities: caps, hasHardwareVolume: false, isDefault: true)
        let engine = PlaybackEngine()
        defer { engine.stopAndWait() }
        let outputs = Locked<[SimulatedOutput]>([])
        engine.outputListing = { [device] }
        engine.sessionFactory = { _, plan in
            let session = try OutputSession(simulating: plan, rate: plan.deviceSampleRate, bufferFrames: 480)
            let output = try #require(session.simulated)
            output.captures = true
            outputs.withLock { $0.append(output) }
            return session
        }
        let url = try Self.repeatedJOC(40)
        defer { try? FileManager.default.removeItem(at: url) }
        let total = 40 * 38_400
        let probe = try SourceOpener.pcmDecoder(for: url)
        try #require(probe is JOCDecoder && Int(probe.length) == total, "opened \(type(of: probe)), length \(probe.length)")
        let capacity = Double(OutputSession.ringFrames(rate: 48_000, channels: 12))
        func queued() -> Int { Int((engine.snapshot.bufferFill * capacity).rounded()) }
        func reached(_ seconds: Double = 20, _ check: (EngineSnapshot) -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            repeat {
                if check(engine.snapshot) { return true }
                Thread.sleep(forTimeInterval: 0.005)
            } while Date() < end
            return false
        }
        let failures = Locked<[String]>([])
        engine.eventHandler = { event in if case .failed(_, let m) = event { failures.withLock { $0.append(m) } } }
        var settings = EngineSettings()
        settings.deviceUID = device.uid
        // The player renders the JOC objects itself (by default macOS does, with no comparison).
        settings.atmosBySystem = false
        engine.update(settings: settings)
        engine.play(PlayableItem(url: url))
        let started = reached { $0.state == .playing && $0.signalPath?.sceneMix == .off }
        try #require(started, "state \(engine.snapshot.state), mix \(String(describing: engine.snapshot.signalPath?.sceneMix)), path \(engine.snapshot.signalPath?.decoderName ?? "none"), queued \(queued()), failures \(failures.withLock { $0 })")
        let output = try #require(outputs.withLock { $0.last })
        // Off: the ring fills as for any other file (seconds, not a third of one).
        try #require(reached { _ in queued() >= 10 * 48_000 }, "queued \(queued()) frames with the comparison off")
        try #require(reached { $0.position >= 0.5 })
        let lead = PlaybackEngine.sceneMixLead(rate: 48_000, bufferFrames: 480)
        // The test file repeats a 0.8 s clip (38,400 frames), and a fresh decoder can't start within two packets after a
        // join: a choice there waits for the queue. Half a second in plus the lead is just such a place, so wait until the
        // switch falls clear of a join.
        try #require(reached { _ in
            let place: Int = (output.rendered + lead) % 38_400
            return place >= 3_400 && place <= 32_000
        })
        let deep = queued()
        let chosenAt = output.rendered
        engine.setSceneMix(.channels)
        // What was queued past a short lead is decoded again with the mix (no gap), then the short lead applies.
        try #require(reached(40) { _ in output.rendered > chosenAt + 3 * 48_000 })
        #expect(queued() <= lead + 4_096 + 480, "a chosen mix keeps a short lead")
        let secondCall = output.rendered
        engine.setSceneMix(.objects)
        try #require(reached(5) { _ in output.rendered > secondCall + 48_000 })
        let captured = output.captured
        let rendered = captured.count / 12
        #expect(engine.snapshot.underruns == 0)
        try #require(captured.count >= (secondCall + 48_000) * 12)
        // The reference: the same file decoded with the comparison off. Objects equal it sample for sample.
        let decoder = JOCDecoder(url: url, source: try ElementaryDolbySource(url: url), stream: nil, sceneLayout: .surround714)
        try decoder.open()
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 4_096))
        var differs = [Bool]()
        let frames = min(rendered, captured.count / 12, total)
        while differs.count < frames {
            try decoder.decode(into: pcm, length: UInt32(min(4_096, frames - differs.count)))
            try #require(pcm.frameLength > 0)
            let offset = differs.count
            for i in 0..<Int(pcm.frameLength) {
                differs.append((0..<12).contains { (c: Int) -> Bool in
                    let difference: Float = captured[(offset + i) * 12 + c] - pcm.floatChannelData![c][i]
                    return abs(difference) > 1e-6
                })
            }
        }
        // Skip the opening 50 ms, where a start may ramp in.
        let heard = try #require((2_400..<frames).firstIndex { differs[$0] }, "the chosen mix was never heard")
        #expect(heard >= chosenAt && heard - chosenAt <= 24_000, "heard within half a second of the choice")
        // Back on objects once 480 frames in a row match the reference again.
        let again = try #require((secondCall..<(frames - 480)).firstIndex { f in !differs[f..<(f + 480)].contains(true) })
        #expect(again - secondCall <= lead + 4_096 + 480 + 240)
        print("Queued when the mix was chosen \(deep) frames; heard after \(heard - chosenAt) frames; next switch heard after \(again - secondCall) frames (lead \(lead)); underruns \(engine.snapshot.underruns)")
    }
}
