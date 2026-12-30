// SPDX-License-Identifier: GPL-3.0-or-later
// TrueHD presentation 3. The local renderer and the receiver path use separate
// packet readers, so the latter still carries the original access units.
import AVFAudio
import CVespertineDTS
import Foundation
import SFBAudioEngine

final class TrueHDObjectDecoder: NSObject, PCMDecoding {
    let url: URL
    let stream: Int?
    private let source: FFmpegTrueHDSource
    private var handle: OpaquePointer?
    private static let layout = ImmersiveLayout.surround714
    private static let channels = layout.roles.count
    private var samples = [Float](repeating: 0, count: 40 * TrueHDObjectDecoder.channels)
    private var cursor = 40
    private var needsRestart = false
    private var atEnd = false
    let processingFormat = TrueHDObjectDecoder.layout.format
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { (try? InputSource(for: url)) ?? InputSource(data: Data()) }
    var isOpen: Bool { handle != nil }
    var decodingIsLossless: Bool { false }  // The speaker mix is processed.
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }
    var length: AVAudioFramePosition { source.totalSamples }
    private(set) var position: AVAudioFramePosition = 0

    init(url: URL, stream: Int?) throws {
        self.url = url
        self.stream = stream
        source = try FFmpegTrueHDSource(url: url, stream: stream)
    }

    deinit { try? close() }

    func open() throws {
        guard !isOpen else { return }
        guard source.sampleRate == 48_000, length > 0 else { throw DTSError.decoding }
        try restart()
    }

    func close() throws {
        if let handle { vthd_close(handle) }
        handle = nil
    }

    private func restart() throws {
        try close()
        atEnd = false
        let actual = try source.seek(toSample: 0)
        guard actual == 0, let session = vthd_open() else { throw DTSError.decoding }
        handle = session
        position = actual
        // A profile flag alone does not establish a playable presentation.
        // Require decoded objects with metadata at the first major sync.
        do {
            guard try refill() else { throw DTSError.decoding }
        } catch {
            try close()
            throw error
        }
    }

    private func refill() throws -> Bool {
        guard let handle else { throw DTSError.decoding }
        needsRestart = true
        let unit = try source.next()
        guard source.damagedPackets == 0 else { throw DTSError.decoding }
        guard let unit else { return false }
        guard !unit.isEmpty, unit.withUnsafeBufferPointer({
            vthd_push(handle, $0.baseAddress!, Int32($0.count), &samples, 40)
        }) == 40 else { throw DTSError.decoding }
        cursor = 0
        needsRestart = false
        return true
    }

    func seek(to frame: AVAudioFramePosition) throws {
        guard isOpen, frame >= 0, frame <= length else { throw DTSError.decoding }
        if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
        if frame == length { position = frame; cursor = 40; atEnd = true; return }
        // Trims persist across major syncs and can predate any fixed preroll.
        // A forward seek may continue the current verified timeline.
        if frame < position || needsRestart || atEnd { try restart() }
        while position < frame {
            if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            if cursor == 40, try !refill() { throw DTSError.decoding }
            let n = min(Int(frame - position), 40 - cursor)
            cursor += n
            position += Int64(n)
        }
    }

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DTSError.decoding }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        guard isOpen, buffer.format == processingFormat, let planes = buffer.floatChannelData else { throw DTSError.decoding }
        guard !atEnd else { return }
        // Continue through the final access unit even when a coarse container clock
        // rounds its end down. The demuxer records the actual duration at EOF.
        let want = min(Int(length), Int(buffer.frameCapacity))
        var done = 0
        while done < want {
            if cursor == 40, try !refill() { atEnd = true; break }
            let n = min(want - done, 40 - cursor)
            for c in 0..<Self.channels {
                for i in 0..<n { planes[c][done + i] = samples[Self.channels * (cursor + i) + c] }
            }
            done += n
            cursor += n
        }
        position += Int64(done)
        buffer.frameLength = AVAudioFrameCount(done)
    }
}
