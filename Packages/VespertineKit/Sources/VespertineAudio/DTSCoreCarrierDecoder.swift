// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import CVespertineDTS
import Foundation
import SFBAudioEngine

/// One complete 16-bit core per packet. Never strip an extension to make a burst fit.
/// Use a second demuxer so validation leaves the PCM fallback untouched.
final class DTSCoreCarrierDecoder: NSObject, PCMDecoding {
    static let extensions: Set<String> = ["dts", "mka", "mkv"]
    private let input: FFmpegDecoder
    private var packet = [UInt8](repeating: 0, count: 16_384)
    private var burst = [Int16]()
    private var offset = 0
    let processingFormat: AVAudioFormat
    private(set) var length: AVAudioFramePosition = 0
    private(set) var position: AVAudioFramePosition = 0
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { input.inputSource }
    var isOpen: Bool { input.isOpen }
    var decodingIsLossless: Bool { true }
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }

    init(url: URL, stream: Int?, rate: Double) throws {
        // Keep scans off partial downloads and unbounded movie files. Larger titles still decode locally.
        let ext = url.pathExtension.lowercased()
        guard Self.extensions.contains(ext), !NetworkPlaybackCache.readsCancelled,
              NetworkPlaybackCache.lookup(url)?.isComplete != false,
              let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= 128 << 20,
              [32_000, 44_100, 48_000].contains(rate),
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 2, interleaved: true)
        else { throw DTSError.decoding }
        processingFormat = format
        input = FFmpegDecoder(url: url, stream: stream)
        super.init()
        try open()
        var bytes = 0
        while let count = try nextBurst() {
            bytes += count
            guard bytes <= size else { throw DTSError.decoding }
            length += Int64(burst.count / 2)
        }
        guard length > 0, ext != "dts" || bytes == size else { throw DTSError.decoding }
        try rewind()
    }

    func open() throws {
        try input.open()
        guard let handle = input.rawHandle, ["dca", "dts"].contains(String(cString: nff_codec(handle))),
              input.describe.codec == "DTS", input.processingFormat.sampleRate == processingFormat.sampleRate
        else { throw DTSError.decoding }
    }

    func close() throws { try input.close() }

    private func rewind() throws {
        try close()
        try open()
        burst.removeAll()
        offset = 0
        position = 0
    }

    static func wrap(_ bytes: [UInt8], rate: Double) throws -> [Int16] {
        var frame = bytes
        guard frame.count >= 96 else { throw DTSError.decoding }
        if frame.starts(with: [0xfe, 0x7f, 0x01, 0x80]) {
            guard frame.count.isMultiple(of: 2) else { throw DTSError.decoding }
            for i in stride(from: 0, to: frame.count, by: 2) { frame.swapAt(i, i + 1) }
        }
        // ETSI TS 102 114, core header SFREQ. Reject other rates and 14-bit packing.
        let frequency = (frame[8] >> 2) & 15
        guard (frequency == 3 && rate == 32_000) || (frequency == 8 && rate == 44_100)
                || (frequency == 13 && rate == 48_000) else { throw DTSError.decoding }
        return try IEC61937.dtsBurst(frame)
    }

    private func nextBurst() throws -> Int? {
        if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
        guard let handle = input.rawHandle else { throw DTSError.decoding }
        var pts: Int64 = -1
        let count = Int(nff_read_packet(handle, &packet, Int32(packet.count), &pts))
        guard count >= 0 else { throw DTSError.decoding }
        if count == 0 { return nil }
        burst = try Self.wrap(Array(packet.prefix(count)), rate: processingFormat.sampleRate)
        offset = 0
        return count
    }

    func seek(to frame: AVAudioFramePosition) throws {
        guard isOpen, (0...length).contains(frame) else { throw DTSError.decoding }
        if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
        if position != 0 || !burst.isEmpty { try rewind() }
        while position < frame {
            guard try nextBurst() != nil else { throw DTSError.decoding }
            let end = position + Int64(burst.count / 2)
            if end > frame { break }
            position = end
            offset = burst.count
        }
    }

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DTSError.decoding }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        guard isOpen, buffer.format == processingFormat, let p = buffer.int16ChannelData?[0] else { throw DTSError.decoding }
        let frames = min(Int(min(length, buffer.frameCapacity)), Int(self.length - position))
        var copied = 0
        while copied < frames * 2 {
            if offset == burst.count, try nextBurst() == nil { throw DTSError.decoding }
            let count = min(frames * 2 - copied, burst.count - offset)
            burst.withUnsafeBufferPointer { (p + copied).update(from: $0.baseAddress! + offset, count: count) }
            copied += count
            offset += count
        }
        position += Int64(frames)
        buffer.frameLength = AVAudioFrameCount(frames)
    }
}
