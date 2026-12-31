// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import Testing
@testable import VespertineAudio

/// A seek in Dolby Digital Plus whose objects the player renders itself starts the renderer a short way before the frame,
/// as 1.4.8 did, not at the start of the song, and from the frame on gives the same samples as playing through to it.
@Suite("Seeking in rendered Dolby Digital Plus objects", .serialized)
struct SceneSeekTests {
    /// `frames` frames from where `decoder` is, interleaved.
    static func read(_ decoder: JOCDecoder, frames: Int) throws -> [Float] {
        let channels = Int(decoder.processingFormat.channelCount)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 4_096))
        var all: [Float] = []
        all.reserveCapacity(frames * channels)
        while all.count < frames * channels {
            let want = min(4_096, frames - all.count / channels)
            try decoder.decode(into: pcm, length: UInt32(want))
            let n = Int(pcm.frameLength)
            try #require(n == want)
            for i in 0..<n {
                for c in 0..<channels { all.append(pcm.floatChannelData![c][i]) }
            }
        }
        return all
    }

    @Test("A seek late in a song reads about as much of it as a seek near its start, and plays what playing through gives",
          arguments: [SceneMix.off, SceneMix.objects, SceneMix.channels])
    func seek(_ mix: SceneMix) throws {
        // 24 s: the test clip of 0.8 s, 30 times.
        let clips = 30
        let url = try SceneMixTests.repeatedJOC(clips)
        defer { try? FileManager.default.removeItem(at: url) }
        let total = clips * 38_400
        let straight = JOCDecoder(url: url, source: try ElementaryDolbySource(url: url), stream: nil)
        try straight.open()
        straight.comparison.mode = mix
        try #require(Int(straight.length) == total)
        let reference = try Self.read(straight, frames: total)
        let channels = Int(straight.processingFormat.channelCount)

        let reads = Locked(0)
        let counted = try ElementaryDolbySource(url: url, onRead: { () -> Void in reads.withLock { (n: inout Int) in n += 1 } })
        let decoder = JOCDecoder(url: url, source: counted, stream: nil)
        try decoder.open()
        decoder.comparison.mode = mix
        // Forwards, backwards, near the end, near the start, and in a row.
        let targets: [Int] = [20 * 48_000 + 311, 5 * 48_000 + 1_001, total - 4_000 - 17, 3 * 38_400 + 5, 61_000, 900, 12 * 48_000]
        for target in targets {
            reads.withLock { (n: inout Int) in n = 0 }
            try decoder.seek(to: AVAudioFramePosition(target))
            let pieces = reads.withLock { (n: inout Int) -> Int in n }
            // The stream is 128 kB a second, read in 64 kB pieces: what is read before about 1.6 s ahead of the frame
            // takes at most 6. Rendering from the start of the song read 40 for 20 s.
            #expect(pieces <= 6, "a seek to \(target) (\(mix)) read \(pieces) pieces of the stream")
            try #require(decoder.position == AVAudioFramePosition(target))
            let frames = min(4_096, total - target)
            let heard = try Self.read(decoder, frames: frames)
            var differing = 0
            var worst: Float = 0
            for i in 0..<(frames * channels) where heard[i] != reference[target * channels + i] {
                differing += 1
                worst = max(worst, abs(heard[i] - reference[target * channels + i]))
            }
            if mix == .channels {
                // The channel mix comes from a channel decoder started with the renderer. Its dither of the quietest
                // detail never matches one that ran from the start, by about 3e-6 (-110 dB), so the matched level moves as little.
                #expect(worst <= 1e-5, "after a seek to \(target), the channel mix differs from playing through by \(worst)")
            } else {
                #expect(differing == 0, "after a seek to \(target) (\(mix)), \(differing) of \(frames * channels) samples differ from playing through")
            }
        }
    }
}
