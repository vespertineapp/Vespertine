// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import SFBAudioEngine
import Testing
@testable import VespertineAudio

/// Silence in chunks of 4,096 frames, two channels.
private final class Silence: NSObject, PCMDecoding, @unchecked Sendable {
    let length: AVAudioFramePosition
    let processingFormat: AVAudioFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    private(set) var position: AVAudioFramePosition = 0
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { InputSource(data: Data()) }
    var isOpen: Bool { true }
    var decodingIsLossless: Bool { false }
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }

    init(frames: Int) { length = AVAudioFramePosition(frames) }
    func open() throws {}
    func close() throws {}
    func seek(to frame: AVAudioFramePosition) throws { position = min(max(frame, 0), length) }
    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        try decode(into: pcm, length: pcm.frameCapacity)
    }
    func decode(into buffer: AVAudioPCMBuffer, length want: AVAudioFrameCount) throws {
        let left: AVAudioFramePosition = length - position
        let n = Int(min(AVAudioFramePosition(min(want, buffer.frameCapacity)), left))
        for c in 0..<2 { for i in 0..<n { buffer.floatChannelData![c][i] = 0 } }
        buffer.frameLength = AVAudioFrameCount(n)
        position += AVAudioFramePosition(n)
    }
}

/// Passes every call on to `inner`, and leaves a marker in the current autorelease pool at every decode, as a decoder whose
/// reads hand back autoreleased buffers does.
private final class MarkingDecoder: NSObject, PCMDecoding, @unchecked Sendable {
    let inner: PCMDecoding
    let held: HeldReads
    init(_ inner: PCMDecoding, _ held: HeldReads) { self.inner = inner; self.held = held }
    var processingFormat: AVAudioFormat { inner.processingFormat }
    var position: AVAudioFramePosition { inner.position }
    var length: AVAudioFramePosition { inner.length }
    var sourceFormat: AVAudioFormat { inner.sourceFormat }
    var inputSource: InputSource { inner.inputSource }
    var isOpen: Bool { inner.isOpen }
    var decodingIsLossless: Bool { inner.decodingIsLossless }
    var supportsSeeking: Bool { inner.supportsSeeking }
    var properties: [AudioDecodingPropertiesKey: Any] { inner.properties }
    func open() throws { try inner.open() }
    func close() throws { try inner.close() }
    func seek(to frame: AVAudioFramePosition) throws { try inner.seek(to: frame) }
    func decode(into buffer: AVAudioBuffer) throws {
        held.mark()
        try inner.decode(into: buffer)
    }
    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        held.mark()
        try inner.decode(into: buffer, length: length)
    }
}

/// A raw Dolby stream is read from the file in 64 KB pieces, and `FileHandle` hands each one back autoreleased. A thread that
/// never drains an autorelease pool (the read-ahead thread of a song on a share) must not keep every piece read so far: that
/// held the whole file. These count what is still held, so other tests running at the same time can't change the answer.
@Suite("Memory while reading long Dolby streams")
struct DolbyReadMemoryTests {
    /// `name` repeated to about `seconds` of audio, in a temporary file.
    static func longFile(_ name: String, seconds: Int) throws -> URL {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/Formats"))
        let one = try Data(contentsOf: url)
        var data = Data()
        // Each fixture unit is 1,536 samples of 4,096 bytes.
        let copies: Int = seconds * 48_000 / 1536 * 4096 / one.count
        for _ in 0..<copies { data.append(one) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ec3")
        try data.write(to: file)
        return file
    }

    /// Runs `body` on a thread of its own with no autorelease pool around it, like the read-ahead thread.
    static func onPlainThread(_ body: @escaping @Sendable () throws -> Int64) throws -> Int64 {
        let result = Locked<Result<Int64, Error>?>(nil)
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result.withLock { $0 = Result { try body() } }
            done.signal()
        }
        thread.start()
        done.wait()
        return try #require(result.withLock { $0 }).get()
    }

    @Test("Reading a long raw stream on a thread with no pool lets go of each piece before the next")
    func rawSource() throws {
        // 160 s of a 1 Mbit/s stream: 20 MB, about 300 pieces of 64 KB.
        let file = try Self.longFile("joc-714.ec3", seconds: 160)
        defer { try? FileManager.default.removeItem(at: file) }
        let total: Int64 = try ElementaryDolbySource(url: file).totalSamples
        let held = HeldReads()
        let samples: Int64 = try Self.onPlainThread {
            let source = try ElementaryDolbySource(url: file, onRead: { held.mark() })
            var samples: Int64 = 0
            while let frame = try source.next() {
                if frame.startsAudio { samples += Int64(frame.blocks * 256) }
            }
            return samples
        }
        #expect(samples == total)
        #expect(held.reads > 250, "\(held.reads) reads")
        #expect(held.most == 1, "\(held.most) of \(held.reads) reads held")
    }

    @Test("The read-ahead thread lets go of what each decode autoreleased before the next")
    func readAhead() throws {
        let held = HeldReads()
        let frames: Int = 300 * 4096
        let decoder = ReadAheadDecoder(MarkingDecoder(Silence(frames: frames), held), seconds: 1)
        defer { try? decoder.close() }
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 4096))
        var offset = 0
        while offset < frames {
            do { try decoder.decode(into: pcm, length: 4096) } catch is ReadAheadDecoder.Starved {
                Thread.sleep(forTimeInterval: 0.002)
                continue
            }
            let n = Int(pcm.frameLength)
            try #require(n > 0)
            offset += n
        }
        #expect(offset == frames)
        #expect(held.reads >= 300, "\(held.reads) decodes")
        #expect(held.most == 1, "\(held.most) of \(held.reads) decodes held")
    }
}
