// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Darwin
import Foundation
import SFBAudioEngine
import Testing
@testable import VespertineAudio

/// Song-length measurements of the mix comparison and of the return after damage. Minutes of decoding per input,
/// so they run only when `VESPERTINE_LONG_SCENES` is set. The inputs repeat the short fixtures into one stream of
/// at least three minutes; their dynamics are only what the fixtures hold. Results go to standard output and, when
/// `VESPERTINE_LONG_OUT` names a folder, to a text file there.
@Suite("Song-length comparison and return", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["VESPERTINE_LONG_SCENES"] != nil, "Set VESPERTINE_LONG_SCENES"))
struct SceneLongTests {
    struct Input: Sendable, CustomTestStringConvertible {
        let name: String
        let ext: String
        let layout: ImmersiveLayout
        let unit: Int?          // bytes per packet, for damage (nil: TrueHD access units)
        var testDescription: String { name }
    }

    static let inputs: [Input] = {
        var list = [Input(name: "joc-714.ec3", ext: "ec3", layout: .surround714, unit: 4096),
                    Input(name: "joc-916.ec3", ext: "ec3", layout: .surround916, unit: 4096)]
        if TrueHDScene.available { list.append(Input(name: "scene", ext: "mlp", layout: .surround714, unit: nil)) }
        return list
    }()

    static func source(_ input: Input) throws -> Data {
        if input.name == "scene" { return try Data(contentsOf: try #require(TrueHDScene.url)) }
        let url = try #require(Bundle.module.url(forResource: input.name, withExtension: nil, subdirectory: "Fixtures/Formats"))
        return try Data(contentsOf: url)
    }

    /// At least 180 s: whole copies of the fixture, back to back.
    static func long(_ input: Input) throws -> (data: Data, copies: Int) {
        let one = try source(input)
        let seconds = input.name == "scene" ? 2.0 : 0.8
        let copies = Int((180 / seconds).rounded(.up))
        var data = Data(capacity: one.count * copies)
        for _ in 0..<copies { data.append(one) }
        return (data, copies)
    }

    static func write(_ data: Data, ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        try data.write(to: url)
        return url
    }

    static func open(_ url: URL, _ input: Input) throws -> PCMDecoding {
        if input.ext == "mlp" { return try SourceOpener.pcmDecoder(for: url) }
        let decoder = JOCDecoder(url: url, source: try ElementaryDolbySource(url: url), stream: nil, sceneLayout: input.layout)
        try decoder.open()
        return decoder
    }

    static func threadCPU() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }

    /// Bytes allocated and not yet freed, in every malloc zone (the decoders' C and Rust allocations included).
    static func allocated() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    /// One decoder read in steps, with its own CPU time, K-weighted energy per 100 ms and channel weights.
    final class Stream {
        let decoder: PCMDecoding
        let channels: Int
        let weights: [Double]
        let pcm: AVAudioPCMBuffer
        var cpu = 0.0
        var segments: [Double] = []
        private var partial = 0.0, count = 0
        private var state: [Double]

        init(_ decoder: PCMDecoding, weights: [Double]) throws {
            self.decoder = decoder
            channels = Int(decoder.processingFormat.channelCount)
            self.weights = weights
            pcm = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 4096))
            state = Array(repeating: 0, count: 6 * channels)
        }

        func read(_ frames: Int) throws -> Int {
            let start = SceneLongTests.threadCPU()
            try decoder.decode(into: pcm, length: UInt32(frames))
            cpu += SceneLongTests.threadCPU() - start
            let n = Int(pcm.frameLength)
            for i in 0..<n {
                var sum = 0.0
                for c in 0..<channels where weights[c] > 0 {
                    let k = 6 * c
                    let v = Double(pcm.floatChannelData![c][i])
                    let y = 1.53512485958697 * v - 2.69169618940638 * state[k] + 1.19839281085285 * state[k + 1]
                        + 1.69065929318241 * state[k + 2] - 0.73248077421585 * state[k + 3]
                    let w = y - 2 * state[k + 2] + state[k + 3] + 1.99004745483398 * state[k + 4] - 0.99007225036621 * state[k + 5]
                    state[k + 1] = state[k]; state[k] = v
                    state[k + 3] = state[k + 2]; state[k + 2] = y
                    state[k + 5] = state[k + 4]; state[k + 4] = w
                    sum += weights[c] * w * w
                }
                partial += sum
                count += 1
                if count == 4_800 { segments.append(partial / 4_800); partial = 0; count = 0 }
            }
            return n
        }

        func sample(_ c: Int, _ i: Int) -> Float { pcm.floatChannelData![c][i] }
    }

    /// BS.1770-4 integrated loudness of 100 ms segments: 400 ms blocks every 100 ms, -70 LKFS absolute and
    /// -10 LU relative gates.
    static func loudness(_ segments: ArraySlice<Double>) -> Double {
        let s = Array(segments)
        guard s.count >= 4 else { return -.infinity }
        let blocks: [Double] = (0...(s.count - 4)).map { (i: Int) -> Double in
            let sum: Double = s[i..<(i + 4)].reduce(0, +)
            return sum / 4
        }
        func lufs(_ p: Double) -> Double { -0.691 + 10 * log10(max(p, 1e-30)) }
        let absolute = blocks.filter { lufs($0) > -70 }
        guard !absolute.isEmpty else { return -.infinity }
        let relative = lufs(absolute.reduce(0, +) / Double(absolute.count)) - 10
        let gated = absolute.filter { lufs($0) > relative }
        guard !gated.isEmpty else { return -.infinity }
        return lufs(gated.reduce(0, +) / Double(gated.count))
    }

    /// Largest difference between two runs over 10 s windows (both measurable), and how many windows.
    static func windows(_ a: [Double], _ b: [Double], lines: inout [String], label: (String, String)?) -> (worst: Double, count: Int) {
        var worst = 0.0, count = 0
        var start = 0
        while start + 100 <= min(a.count, b.count) {
            let x = loudness(a[start..<(start + 100)]), y = loudness(b[start..<(start + 100)])
            if x.isFinite, y.isFinite { worst = max(worst, abs(x - y)); count += 1 }
            if let label {
                lines.append(String(format: "window %3d s: %@ %.3f LUFS, %@ %.3f LUFS, difference %+.4f LU", start / 10, label.0, x, label.1, y, y - x))
            }
            start += 100
        }
        return (worst, count)
    }

    static func weights(_ layout: ImmersiveLayout) -> [Double] {
        layout.roles.map {
            switch $0 {
            case .lfe: 0
            case .sideLeft, .sideRight, .wideLeft, .wideRight: 1.41
            default: 1
            }
        }
    }

    static func report(_ lines: [String], name: String) throws {
        for line in lines { print("LONG \(name): \(line)") }
        if let folder = ProcessInfo.processInfo.environment["VESPERTINE_LONG_OUT"], !folder.isEmpty {
            let url = URL(fileURLWithPath: folder).appendingPathComponent("long-\(name).txt")
            try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }

    @Test("Three-minute inputs: loudness in 10 s windows, switches, cost and memory", arguments: inputs)
    func comparison(_ input: Input) throws {
        let (data, copies) = try Self.long(input)
        let url = try Self.write(data, ext: input.ext)
        defer { try? FileManager.default.removeItem(at: url) }
        let w = Self.weights(input.layout)
        let off = try Stream(try Self.open(url, input), weights: w)
        let objects = try Stream(try Self.open(url, input), weights: w)
        let mix = try Stream(try Self.open(url, input), weights: w)
        let switched = try Stream(try Self.open(url, input), weights: w)
        let frames = Int(off.decoder.length)
        let channels = off.channels
        try #require(frames >= 180 * 48_000, "only \(frames) frames")
        try #require((off.decoder as? SceneMixDecoding)?.canCompare == true)
        (objects.decoder as? SceneMixDecoding)?.comparison.mode = .objects
        (mix.decoder as? SceneMixDecoding)?.comparison.mode = .channels
        (switched.decoder as? SceneMixDecoding)?.comparison.mode = .objects
        var lines = ["input: \(copies) copies of \(input.name), \(frames) frames (\(Double(frames) / 48_000) s), \(channels) channels"]
        // Switches at seeded random places all through the input, 0.1 to 10 s apart.
        var seed: UInt64 = 0x5EED
        var events: [Int] = []
        var at = 24_000
        while at < frames - 48_000 {
            events.append(at)
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            at += 4_800 + Int(seed >> 33) % 475_200
        }
        var same = true
        var outside = 0.0, inside = 0.0, step = 0.0
        var target = 0, cursor = 0, phase = 0
        var last = [Float](repeating: 0, count: channels)
        var marks: [Int] = []
        var offset = 0
        while offset < frames {
            if cursor < events.count, events[cursor] == offset {
                (switched.decoder as? SceneMixDecoding)?.comparison.mode = cursor.isMultiple(of: 2) ? .channels : .objects
            }
            let next = cursor + (cursor < events.count && events[cursor] == offset ? 1 : 0)
            let want = min(4096, (next < events.count ? events[next] : frames) - offset)
            let n = try off.read(want)
            try #require(n == want, "ended at \(offset) of \(frames)")
            let a = try objects.read(want), b = try mix.read(want), c = try switched.read(want)
            try #require(a == n && b == n && c == n)
            for i in 0..<n {
                if cursor < events.count, events[cursor] == offset + i { target = cursor.isMultiple(of: 2) ? 240 : 0; cursor += 1 }
                if phase != target { phase += phase < target ? 1 : -1 }
                let t = Float(phase) / 240
                for c in 0..<channels {
                    let a = off.sample(c, i), b = mix.sample(c, i), x = switched.sample(c, i)
                    if objects.sample(c, i) != a { same = false }
                    let expected = phase == 0 ? a : phase == 240 ? b : a * (1 - t) + b * t
                    let error = Double(abs(x - expected))
                    if phase == 0 || phase == 240 { outside = max(outside, error) } else { inside = max(inside, error) }
                    if offset + i > 0 { step = max(step, Double(abs(x - last[c]))) }
                    last[c] = x
                }
            }
            offset += n
            if offset % 480_000 < n { marks.append(Self.allocated()) }
        }
        let seconds = Double(frames) / 48_000
        for (name, run) in [("off", off), ("objects", objects), ("channel mix", mix), ("switching", switched)] {
            lines.append(String(format: "cpu %@: %.2f ms per audio second", name, run.cpu * 1000 / seconds))
        }
        lines.append("allocated memory while decoding four streams, change from 20 s to the end: \((marks.count > 2 ? marks.last! - marks[1] : 0) / 1024) KiB, largest above 20 s: \((marks.count > 2 ? marks[1...].max()! - marks[1] : 0) / 1024) KiB")
        lines.append("objects equal off sample for sample: \(same)")
        if let bed = (off.decoder as? SceneRecoveryReporting)?.bedStart { lines.append("fallback in the clean input at \(bed)") }
        #expect(same)
        let (worst, count) = Self.windows(off.segments, mix.segments, lines: &lines, label: ("objects", "channel mix"))
        let whole = abs(Self.loudness(off.segments[...]) - Self.loudness(mix.segments[...]))
        lines.append(String(format: "largest 10 s difference %.4f LU over %d windows; whole input %.4f LU", worst, count, whole))
        lines.append(String(format: "%d switches: largest error outside fades %.3g, inside fades %.3g (full scale); largest sample step %.4f", events.count, outside, inside, step))
        #expect(count >= 18)
        #expect(worst <= 1, "stop: more than 1 LU apart")
        #expect(outside < 1e-6 && inside < 1e-5)
        try Self.report(lines, name: input.name)
    }

    @Test("Three-minute inputs: allocated memory of one decoder per mode", arguments: inputs)
    func memory(_ input: Input) throws {
        let (data, copies) = try Self.long(input)
        let url = try Self.write(data, ext: input.ext)
        defer { try? FileManager.default.removeItem(at: url) }
        var lines = ["input: \(copies) copies of \(input.name)"]
        for mode in [SceneMix.off, .channels] {
            let stream = try Stream(try Self.open(url, input), weights: Self.weights(input.layout))
            (stream.decoder as? SceneMixDecoding)?.comparison.mode = mode
            let frames = Int(stream.decoder.length)
            var marks: [Int] = []
            var offset = 0
            while offset < frames {
                let n = try stream.read(min(4096, frames - offset))
                try #require(n > 0)
                offset += n
                if offset % 480_000 < n { marks.append(Self.allocated()) }
            }
            try #require(marks.count > 2)
            let steps = zip(marks.dropFirst(2), marks.dropFirst(1)).map { ($0 - $1) / 1024 }
            lines.append("\(mode): change from 20 s to the end \((marks.last! - marks[1]) / 1024) KiB; per 10 s \(steps.map(String.init).joined(separator: " "))")
        }
        try Self.report(lines, name: "memory-" + input.name)
    }

    @Test("Three-minute inputs: damage at several places", arguments: inputs)
    func damage(_ input: Input) throws {
        let (data, copies) = try Self.long(input)
        let clean = try Self.write(data, ext: input.ext)
        defer { try? FileManager.default.removeItem(at: clean) }
        let w = Self.weights(input.layout)
        var lines = ["input: \(copies) copies of \(input.name)"]
        let units: [Int]
        if let size = input.unit {
            units = Array(stride(from: 0, to: data.count, by: size))
        } else {
            var offset = 0
            var starts: [Int] = []
            for unit in TrueHDUnits.split(Array(data)).units { starts.append(offset); offset += unit.count }
            try #require(offset == data.count)
            units = starts
        }
        // One place per run, then one run with all five.
        let places = [0.08, 0.3, 0.52, 0.74, 0.93]
        for plan in places.map({ [$0] }) + [places] {
            var bytes = data
            for p in plan {
                let index = Int(Double(units.count) * p)
                let end = index + 1 < units.count ? units[index + 1] : data.count
                bytes[end - 1] ^= 1
            }
            let url = try Self.write(bytes, ext: input.ext)
            defer { try? FileManager.default.removeItem(at: url) }
            let reference = try Stream(try Self.open(clean, input), weights: w)
            let run = try Stream(try Self.open(url, input), weights: w)
            let frames = Int(reference.decoder.length)
            var error = [Float](repeating: 0, count: frames)
            // Allocated memory every 10 s of audio; growth after the opening 20 s says whether memory follows the length.
            var marks: [Int] = []
            var offset = 0
            while offset < frames {
                let want = min(4096, frames - offset)
                let a = try reference.read(want), b = try run.read(want)
                try #require(a == want && b == want, "ended at \(offset)")
                for i in 0..<want {
                    var e: Float = 0
                    for c in 0..<run.channels { e = max(e, abs(run.sample(c, i) - reference.sample(c, i))) }
                    error[offset + i] = e
                }
                offset += want
                if offset % 480_000 < want { marks.append(Self.allocated()) }
            }
            let late = marks.count > 2 ? (marks.last! - marks[1]) / 1024 : 0
            let handoffs = try #require(run.decoder as? SceneRecoveryReporting).handoffs
            var tail: Float = 0
            if let back = handoffs.objectStart {
                // A later fault fades to channels over the 240 frames before it.
                let end = handoffs.finalBed.map { Int($0) - 240 } ?? frames
                if Int(back) + 240 < end { tail = error[(Int(back) + 240)..<end].max() ?? 0 }
            }
            var ignored: [String] = []
            let (worst, _) = Self.windows(reference.segments, run.segments, lines: &ignored, label: nil)
            func at(_ v: Int64?) -> String { v.map { String(format: "%.2f s", Double($0) / 48_000) } ?? "-" }
            let places: [String] = plan.map { (part: Double) -> String in
                let seconds: Double = part * Double(frames) / 48_000
                return String(format: "%.1f s", seconds)
            }
            lines.append("damage at \(places.joined(separator: ", ")): channels from \(at(handoffs.bedStart)), objects back at \(at(handoffs.objectStart)), channels to the end from \(at(handoffs.finalBed)); largest error after the return \(tail); largest 10 s loudness change against the clean input \(String(format: "%.4f", worst)) LU; allocated memory change from 20 s to the end \(late) KiB; cpu \(String(format: "%.2f", run.cpu * 1000 / (Double(frames) / 48_000))) ms per audio second")
            #expect(handoffs.bedStart != nil)
            #expect(tail < 1e-6)
        }
        try Self.report(lines, name: "damage-" + input.name)
    }
}
