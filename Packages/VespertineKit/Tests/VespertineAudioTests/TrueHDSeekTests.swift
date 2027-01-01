// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import Testing
@testable import VespertineAudio

/// A seek far from where the TrueHD object render is plays the stream's own channel mix from the new place at once, while a
/// render from the start catches up on a background thread; the objects then come back with a fade, and from there the
/// samples are those of playing through. The songs are the authored scene (`VESPERTINE_TRUEHD_SCENE`) repeated.
@Suite("Seeking in rendered TrueHD objects", .serialized,
       .enabled(if: TrueHDScene.available, "Set VESPERTINE_TRUEHD_SCENE (scripts/fetch-truehd-scene.sh)"))
struct TrueHDSeekTests {
    static let channels = 12

    /// The two-second scene `copies` times back to back, in a temporary raw stream. `damage`: the access unit (counted over
    /// the whole song) whose last byte is flipped, its object substream's check.
    static func song(copies: Int, damage: Int? = nil) throws -> URL {
        let one = try Data(contentsOf: try #require(TrueHDScene.url))
        var data = Data(capacity: one.count * copies)
        for _ in 0..<copies { data.append(one) }
        if let damage {
            let units = TrueHDUnits.split(Array(one)).units
            let copy = damage / units.count, index = damage % units.count
            data[copy * one.count + units.prefix(index + 1).reduce(0) { $0 + $1.count } - 1] ^= 1
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".thd")
        try data.write(to: url)
        return url
    }

    static func open(_ url: URL, mix: SceneMix, quick: Bool) throws -> TrueHDObjectDecoder {
        let decoder = try #require(try SourceOpener.pcmDecoder(for: url) as? TrueHDObjectDecoder)
        decoder.seeksQuickly = quick
        decoder.comparison.mode = mix
        return decoder
    }

    /// What one seek gave.
    struct Seek {
        var target: Int64
        var milliseconds = 0.0
        /// Where the objects came back (nil: the song ended first), and a second of what played from the end of the fade on.
        var back: Int64?
        var heard: [Float] = []
        /// The channel mix's last tenth of a second before the objects, and the objects' first after the fade: their levels.
        var leadTail: [Float] = []
        var objectsHead: [Float] = []
        var frames = 0
    }

    /// Seeks to `target` and reads on at `speed` times real time (the output paces the engine at one) until the objects are
    /// back and a second more, or the song ends. At three times, a render from the start that runs at only seven times real
    /// time (a busy test machine; about 60 on an idle Mac) still catches up 100 s into a three-minute song before its end.
    static func seek(_ decoder: TrueHDObjectDecoder, to target: Int64, speed: Double = 3, limit: TimeInterval = 120) throws -> Seek {
        var result = Seek(target: target)
        let t0 = Date()
        try decoder.seek(to: target)
        result.milliseconds = Date().timeIntervalSince(t0) * 1000
        // Near where the render is, it decodes on to the frame: the objects play at once.
        if decoder.objectsHeard { result.back = target }
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 2400))
        let started = Date()
        while Date().timeIntervalSince(started) < limit {
            let first = decoder.position
            let leading = !decoder.objectsHeard
            try decoder.decode(into: pcm, length: 2400)
            let n = Int(pcm.frameLength)
            if n == 0 { break }
            result.frames += n
            func frame(_ i: Int) -> [Float] { (0..<channels).map { pcm.floatChannelData![$0][i] } }
            if leading {
                for i in 0..<n where decoder.handoffs.catchUpEnd.map({ first + Int64(i) < $0 }) ?? true {
                    result.leadTail += frame(i)
                }
                result.leadTail = Array(result.leadTail.suffix(4_800 * channels))
            }
            if result.back == nil, decoder.objectsHeard { result.back = decoder.handoffs.catchUpEnd }
            if let back = result.back {
                for i in 0..<n where first + Int64(i) >= back + 240 {
                    if result.heard.count < 48_000 * channels { result.heard += frame(i) }
                    if result.objectsHead.count < 4_800 * channels { result.objectsHead += frame(i) }
                }
                if result.heard.count >= 48_000 * channels { break }
            }
            let due = Double(decoder.position - target) / 48_000 / speed
            let elapsed = Date().timeIntervalSince(started)
            if due > elapsed { Thread.sleep(forTimeInterval: due - elapsed) }
        }
        return result
    }

    /// Plays `url` through with `mix` and checks each seek's second after the objects came back against it.
    static func compare(_ seeks: [Seek], url: URL, mix: SceneMix) throws -> [String] {
        let through = try open(url, mix: mix, quick: false)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: through.processingFormat, frameCapacity: 4096))
        var problems: [String] = []
        var worst = [Float](repeating: 0, count: seeks.count), differing = [Int](repeating: 0, count: seeks.count)
        let last = seeks.compactMap { $0.back.map { $0 + 240 + 48_000 } }.max() ?? 0
        while through.position < last {
            let first = through.position
            try through.decode(into: pcm, length: 4096)
            let n = Int(pcm.frameLength)
            if n == 0 { break }
            for (k, seek) in seeks.enumerated() {
                guard let back = seek.back else { continue }
                let from = back + 240
                for i in 0..<n {
                    let f = first + Int64(i)
                    guard f >= from, Int(f - from) * channels < seek.heard.count else { continue }
                    for c in 0..<channels {
                        let a = pcm.floatChannelData![c][i], b = seek.heard[Int(f - from) * channels + c]
                        if a != b { differing[k] += 1; worst[k] = max(worst[k], abs(a - b)) }
                    }
                }
            }
        }
        for (k, seek) in seeks.enumerated() where differing[k] > 0 {
            problems.append("after a seek to \(seek.target) (back at \(seek.back ?? -1)), \(differing[k]) samples differ from playing through, by up to \(worst[k])")
        }
        return problems
    }

    static func level(_ samples: [Float]) -> Double {
        var sum = 0.0
        for (i, x) in samples.enumerated() where i % channels != 3 { sum += Double(x) * Double(x) }
        return sum
    }

    @Test("A seek far into a three-minute song is heard at once; the objects come back with no level jump and give the samples of playing through",
          arguments: [SceneMix.off, SceneMix.objects, SceneMix.channels])
    func quickAndExact(_ mix: SceneMix) throws {
        let url = try Self.song(copies: 90)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = try Self.open(url, mix: mix, quick: true)
        // Played a while first: the level of the channel mix is then the one measured on this song.
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 4800))
        for _ in 0..<20 { try decoder.decode(into: pcm, length: 4800) }
        var seeks: [Seek] = []
        // Forwards far, backwards, forwards, near the start, in a row (the second and third while catching up).
        for target in [100 * 48_000 + 17, 20 * 48_000 + 401, 61 * 48_000, 90_000] as [Int64] {
            let seek = try Self.seek(decoder, to: target)
            seeks.append(seek)
            #expect(seek.milliseconds < 250, "a seek to \(target) took \(Int(seek.milliseconds)) ms")
            #expect(seek.back != nil, "the objects never came back after a seek to \(target)")
            if target <= TrueHDObjectDecoder.continueLimit {
                #expect(seek.back == nil || seek.back == target, "near the start the objects play at once")
            }
        }
        for target in [30 * 48_000, 70 * 48_000, 80 * 48_000 + 3] as [Int64] {
            try decoder.seek(to: target)
            #expect(!decoder.objectsHeard && decoder.canCompare, "the channel mix plays after a seek to \(target), and the mix control stays")
            try decoder.decode(into: pcm, length: 4800)
            #expect(pcm.frameLength == 4800)
        }
        let row = try Self.seek(decoder, to: 95 * 48_000)
        seeks.append(row)
        #expect(row.back != nil, "the objects never came back after seeks in a row")
        for seek in seeks where seek.back != nil && seek.back != seek.target {
            let ratio = 10 * log10(Self.level(seek.objectsHead) / max(1e-12, Self.level(seek.leadTail)))
            #expect(abs(ratio) <= 1.5, "after a seek to \(seek.target), the objects came back \(String(format: "%.2f", ratio)) dB from the channel mix")
        }
        for problem in try Self.compare(seeks, url: url, mix: mix) { Issue.record("\(mix): \(problem)") }
    }

    @Test("The channel mix after a seek is the stream's own bed from the very frame, at one level")
    func leadIsTheBed() throws {
        let url = try Self.song(copies: 60)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = try Self.open(url, mix: .off, quick: true)
        let target: Int64 = 77 * 48_000 + 1_234
        try decoder.seek(to: target)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 4800))
        try decoder.decode(into: pcm, length: 4800)
        try #require(pcm.frameLength == 4800 && !decoder.objectsHeard)
        let bed = try SourceOpener.pcmDecoder(for: url, renderDolbyObjects: false)
        try bed.seek(to: target)
        let reference = try #require(AVAudioPCMBuffer(pcmFormat: bed.processingFormat, frameCapacity: 4800))
        try bed.decode(into: reference, length: 4800)
        try #require(reference.frameLength == 4800 && reference.format.channelCount == 8)
        var xy = 0.0, xx = 0.0
        for c in 0..<8 {
            for i in 0..<4800 {
                xy += Double(reference.floatChannelData![c][i]) * Double(pcm.floatChannelData![c][i])
                xx += Double(reference.floatChannelData![c][i]) * Double(reference.floatChannelData![c][i])
            }
        }
        let gain = xy / xx
        var residual = 0.0
        for c in 0..<12 {
            for i in 0..<4800 {
                let expected = c < 8 ? gain * Double(reference.floatChannelData![c][i]) : 0
                residual = max(residual, abs(Double(pcm.floatChannelData![c][i]) - expected))
            }
        }
        #expect((0.5...2).contains(gain), "level \(gain)")
        #expect(residual < 1e-6, "the channel mix differs from the bed at \(target) by \(residual) (level \(gain))")
    }

    @Test("The render catching up holds while nothing is read, is replaced only by a seek behind it, and is gone at once with the song")
    func catchUpLifecycle() throws {
        let url = try Self.song(copies: 60)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = try Self.open(url, mix: .off, quick: true)
        try decoder.seek(to: 100 * 48_000)
        weak var first = decoder.catchUpForTesting
        try #require(first != nil)
        // Paused: it renders to a second past the place and holds there.
        Thread.sleep(forTimeInterval: 4)
        let held = first?.reached ?? -1
        Thread.sleep(forTimeInterval: 0.5)
        #expect(first?.reached == held, "it went on while nothing was read: \(held) → \(first?.reached ?? -1)")
        #expect(held >= 100 * 48_000 && held <= 100 * 48_000 + TrueHDCatchUp.headroom + 12_000, "it holds at \(held)")
        weak var firstRender = first?.renderForTesting
        #expect(firstRender != nil)
        // Behind it: a new one from the start; the old one and its render are gone within a step.
        try decoder.seek(to: 30 * 48_000)
        weak var second = decoder.catchUpForTesting
        #expect(second != nil && second !== first)
        Thread.sleep(forTimeInterval: 0.3)
        #expect(first == nil && firstRender == nil, "the replaced render was still alive")
        // Ahead of it, while it catches up: the same one carries on.
        try decoder.seek(to: 60 * 48_000)
        #expect(decoder.catchUpForTesting === second, "a seek ahead of the render catching up started another")
        weak var secondRender = second?.renderForTesting
        try decoder.close()
        Thread.sleep(forTimeInterval: 0.3)
        #expect(second == nil && secondRender == nil, "the render was still alive after the song closed")
    }

    @Test("A paused worker holds the last frame across a second seek and wakes on cancellation",
          arguments: [SceneMix.off, .channels, .objects])
    func heldAtEnd(_ mix: SceneMix) throws {
        let url = try Self.song(copies: 5)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = try Self.open(url, mix: mix, quick: true)
        let end = decoder.length
        for remaining: Int64 in [0, 12_345] {
            let worker = TrueHDCatchUp(url: url, stream: nil, sourceSamples: end, mix: mix, aim: end - 96_000)
            worker.start()
            defer { worker.cancel() }
            func wait(_ ready: () -> Bool) -> Bool {
                let until = Date().addingTimeInterval(5)
                while !ready(), Date() < until { Thread.sleep(forTimeInterval: 0.005) }
                return ready()
            }
            try #require(wait { worker.follow(end - 96_000, mix: mix) == end - 48_000 })
            worker.aim(at: end - remaining)
            try #require(wait { worker.reached == end })
            Thread.sleep(forTimeInterval: 0.02)
            #expect(worker.follow(end - remaining, mix: mix) == end)
            worker.cancel()
            #expect(wait { worker.renderForTesting == nil })
        }
    }

    @Test("A seek near the end plays out to the very sample the song ends on")
    func nearTheEnd() throws {
        let url = try Self.song(copies: 10)
        defer { try? FileManager.default.removeItem(at: url) }
        let through = try Self.open(url, mix: .off, quick: false)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: through.processingFormat, frameCapacity: 4096))
        var total: Int64 = 0
        while true {
            try through.decode(into: pcm, length: 4096)
            if pcm.frameLength == 0 { break }
            total += Int64(pcm.frameLength)
        }
        let decoder = try Self.open(url, mix: .off, quick: true)
        let seek = try Self.seek(decoder, to: total - 12_345, speed: 1_000)
        #expect(Int64(seek.frames) == 12_345, "\(seek.frames) frames after a seek 12,345 before the end of \(total)")
        try decoder.decode(into: pcm, length: 4096)
        #expect(pcm.frameLength == 0)
    }

    @Test("Damage before or inside the stretch the objects catch up over: from their return, the samples of playing through")
    func damage() throws {
        // A flipped check in an object update 14.4 s in.
        let url = try Self.song(copies: 30, damage: 7 * 2400 + 513)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = try Self.open(url, mix: .off, quick: true)
        var seeks: [Seek] = []
        for target in [20 * 48_000, 12 * 48_000, 40 * 48_000] as [Int64] {
            let seek = try Self.seek(decoder, to: target)
            #expect(seek.back != nil, "the objects never came back after a seek to \(target)")
            seeks.append(seek)
        }
        for problem in try Self.compare(seeks, url: url, mix: .off) { Issue.record(Comment(rawValue: problem)) }
    }
}

struct TrueHDGainTests {
    @Test func revision() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        typealias Revision = TrueHDObjectDecoder.Revision
        #expect(Revision(url, stream: nil) == nil)
        try Data([1]).write(to: url)
        let original = try #require(Revision(url, stream: 2))
        #expect(original == Revision(url, stream: 2))
        #expect(original != Revision(url, stream: 3))
        try FileManager.default.setAttributes([.modificationDate: original.modified.addingTimeInterval(10)], ofItemAtPath: url.path)
        #expect(original != Revision(url, stream: 2))
        try Data([1, 2]).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: original.modified], ofItemAtPath: url.path)
        #expect(original != Revision(url, stream: 2))
    }
}
