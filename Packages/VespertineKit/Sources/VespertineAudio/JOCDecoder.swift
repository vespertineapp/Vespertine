// SPDX-License-Identifier: GPL-3.0-or-later
// Local 7.1.4 or 9.1.6 render of E-AC-3 with Joint Object Coding. The bitstream path
// opens its own packet reader. No object work runs in the output callback.
import AVFAudio
import CVespertineDTS
import Foundation
import SFBAudioEngine

final class JOCDecoder: NSObject, PCMDecoding {
    let url: URL
    let stream: Int?
    private let source: DolbyFrameSource
    private var handle: OpaquePointer?
    private var pending: DolbyFrames.Frame?
    private var drained = false
    private var output: [Float]
    let sceneLayout: ImmersiveLayout
    private let channels: Int
    private var cursor = 0
    private var count = 0
    let processingFormat: AVAudioFormat
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { (try? InputSource(for: url)) ?? InputSource(data: Data()) }
    var isOpen: Bool { handle != nil }
    var decodingIsLossless: Bool { false }
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }
    var length: AVAudioFramePosition { source.totalSamples }
    private(set) var position: AVAudioFramePosition = 0

    init(url: URL, source: DolbyFrameSource, stream: Int?, sceneLayout: ImmersiveLayout = .surround714) {
        self.sceneLayout = sceneLayout
        processingFormat = sceneLayout.format
        channels = sceneLayout.roles.count
        output = [Float](repeating: 0, count: 4096 * channels)
        self.url = url
        self.source = source
        self.stream = stream
    }

    deinit { try? close() }

    func open() throws {
        guard !isOpen else { return }
        guard source.isEnhanced, source.sampleRate == 48_000, length > 0 else { throw DTSError.decoding }
        try reset()
        // Only select this path after the renderer has consumed OAMD and
        // produced an actual object block. Ordinary E-AC-3 keeps its decoder.
        try prime()
    }

    private func prime() throws {
        guard try refill() else { throw DTSError.decoding }
        var trim = (source as? MP4DolbySource)?.leadingTrim ?? 0
        guard (0...48_000).contains(trim) else { throw DTSError.decoding }
        while trim >= count {
            trim -= Int64(count)
            guard try refill() else { throw DTSError.decoding }
        }
        cursor = Int(trim)
    }

    private func reset() throws {
        try close()
        guard let session = vjoc_open_scene(sceneLayout.wide) else { throw DTSError.decoding }
        handle = session
        pending = nil
        drained = false
        cursor = 0
        count = 0
    }

    func close() throws {
        if let handle { vjoc_close(handle) }
        handle = nil
    }

    private func packet() throws -> [UInt8]? {
        guard let first = try pending ?? source.next() else { return nil }
        guard first.startsAudio else { throw DTSError.decoding }
        var data = first.bytes
        pending = nil
        // MP4 samples already contain dependent frames. The raw and
        // demuxed readers return one syncframe at a time.
        while let frame = try source.next() {
            if frame.startsAudio { pending = frame; break }
            guard data.count + frame.bytes.count <= 65_536 else { throw DTSError.decoding }
            data += frame.bytes
        }
        return data
    }

    private func refill() throws -> Bool {
        guard let handle else { throw DTSError.decoding }
        // Bound probe work even for streams with no object output.
        for _ in 0..<12 {
            if drained { return false }
            let data = try packet()
            drained = data == nil
            count = (data ?? []).withUnsafeBufferPointer {
                Int(vjoc_push(handle, $0.baseAddress, Int32($0.count), &output, 4096))
            }
            cursor = 0
            guard count >= 0 else { throw DTSError.decoding }
            if count > 0 { return true }
        }
        throw DTSError.decoding
    }

    func seek(to frame: AVAudioFramePosition) throws {
        guard isOpen, frame >= 0, frame <= length else { throw DTSError.decoding }
        if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
        if frame == length { position = frame; return }
        // Reconstruct filter and spatial history before handing samples out.
        // A random access packet can lack metadata. Retry from the beginning.
        let start = max(0, frame - 64 * 1536)
        do { try preroll(from: start, to: frame) }
        catch {
            if error is CancellationError || NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            guard start > 0 else { throw error }
            try preroll(from: 0, to: frame)
        }
    }

    private func preroll(from start: Int64, to frame: Int64) throws {
        let actual = try source.seek(toSample: start)
        guard actual >= 0, actual <= frame else { throw DTSError.decoding }
        try reset()
        try prime()
        position = actual
        while position < frame {
            if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            if cursor == count, try !refill() { throw DTSError.decoding }
            let step = min(frame - position, Int64(count - cursor))
            cursor += Int(step)
            position += step
        }
    }

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DTSError.decoding }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        guard isOpen, buffer.format == processingFormat, let planes = buffer.floatChannelData else { throw DTSError.decoding }
        let want = min(Int(length), Int(buffer.frameCapacity), Int(self.length - position))
        var done = 0
        while done < want {
            if cursor == count, try !refill() { break }
            let n = min(want - done, count - cursor)
            for c in 0..<channels {
                for i in 0..<n { planes[c][done + i] = output[channels * (cursor + i) + c] }
            }
            done += n
            cursor += n
        }
        position += Int64(done)
        buffer.frameLength = AVAudioFrameCount(done)
    }
}
