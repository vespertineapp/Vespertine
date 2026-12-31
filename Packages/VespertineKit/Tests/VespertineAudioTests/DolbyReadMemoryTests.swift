// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Darwin
import Foundation
import Testing
@testable import VespertineAudio

/// A raw Dolby stream is read from the file in 64 KB pieces. A thread that never drains an autorelease pool (the
/// read-ahead thread of a song on a share) must not keep every piece read so far: that held the whole file.
@Suite("Memory while reading long Dolby streams", .serialized)
struct DolbyReadMemoryTests {
    static func allocated() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    /// `name` repeated to about `seconds` of audio, in a temporary file.
    static func longFile(_ name: String, seconds: Int) throws -> URL {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/Formats"))
        let one = try Data(contentsOf: url)
        var data = Data()
        // Each fixture unit is 1,536 samples of 4,096 bytes.
        for _ in 0..<(seconds * 48_000 / 1536 * 4096 / one.count) { data.append(one) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ec3")
        try data.write(to: file)
        return file
    }

    /// Runs `body` on a thread of its own with no autorelease pool around it, like the read-ahead thread.
    static func onPlainThread(_ body: @escaping @Sendable () throws -> [Int]) throws -> [Int] {
        let result = Locked<Result<[Int], Error>?>(nil)
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result.withLock { $0 = Result { try body() } }
            done.signal()
        }
        thread.start()
        done.wait()
        return try #require(result.withLock { $0 }).get()
    }

    @Test("Reading three minutes of a raw stream holds no more than a few pieces of it")
    func rawSource() throws {
        let file = try Self.longFile("joc-714.ec3", seconds: 180)
        defer { try? FileManager.default.removeItem(at: file) }
        let total = try ElementaryDolbySource(url: file).totalSamples
        let marks = try Self.onPlainThread {
            let source = try ElementaryDolbySource(url: file)
            var marks: [Int] = []
            var samples = 0
            while let frame = try source.next() {
                if frame.startsAudio { samples += frame.blocks * 256 }
                if samples % 480_000 < 1536, frame.startsAudio { marks.append(Self.allocated()) }
            }
            return marks + [samples]
        }
        #expect(Int64(try #require(marks.last)) == total)
        // From 20 s to 180 s: 160 s of a 1 Mbit/s stream is 20 MB read.
        let growth = marks[marks.count - 2] - marks[1]
        print("raw source: change from 20 s to the end \(growth / 1024) KiB")
        #expect(growth < 1 << 20)
    }

    @Test("Decoding a long JOC file ahead of the engine keeps memory flat")
    func readAheadJOC() throws {
        let file = try Self.longFile("joc-714.ec3", seconds: 60)
        defer { try? FileManager.default.removeItem(at: file) }
        let joc = JOCDecoder(url: file, source: try ElementaryDolbySource(url: file), stream: nil, sceneLayout: .surround714)
        try joc.open()
        let decoder = ReadAheadDecoder(joc, seconds: 1)
        defer { try? decoder.close() }
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 4096))
        var marks: [Int] = []
        var offset = 0
        while offset < Int(decoder.length) {
            do { try decoder.decode(into: pcm, length: 4096) } catch is ReadAheadDecoder.Starved {
                Thread.sleep(forTimeInterval: 0.002)
                continue
            }
            let n = Int(pcm.frameLength)
            try #require(n > 0)
            offset += n
            if offset % 480_000 < n { marks.append(Self.allocated()) }
        }
        // From 20 s to 60 s: 5 MB of the file read on the read-ahead thread.
        let growth = try #require(marks.last) - marks[1]
        print("read-ahead JOC: change from 20 s to the end \(growth / 1024) KiB")
        #expect(growth < 1 << 20)
    }
}
