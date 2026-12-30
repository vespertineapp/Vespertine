// Vespertine: Dolby AC-4 channel PCM, including the compatible stereo mix in IMS files.
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFAudio
import Foundation
import SFBAudioEngine
import CVespertineDTS

final class AC4Decoder: NSObject, PCMDecoding {
    let url: URL
    private var file: PlaybackFile?
    private var handle: OpaquePointer?
    private var scratch: [Float] = []
    private(set) var processingFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    private(set) var length: AVAudioFramePosition = 0
    private(set) var position: AVAudioFramePosition = 0
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { (try? InputSource(for: url)) ?? InputSource(data: Data()) }
    var isOpen: Bool { handle != nil }
    var decodingIsLossless: Bool { false }
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }

    init(url: URL) { self.url = url }
    deinit { try? close() }

    func open() throws {
        guard !isOpen else { return }
        let reader = try PlaybackFile(forReadingFrom: url)
        let size = try reader.seekToEnd()
        var info = VAC4Format()
        let opened = vac4_open(Unmanaged.passUnretained(reader).toOpaque(), { opaque, offset, bytes, count in
            let file = Unmanaged<PlaybackFile>.fromOpaque(opaque).takeUnretainedValue()
            do {
                if file.currentOffset() != offset { try file.seek(toOffset: offset) }
                guard let data = try file.read(upToCount: Int(count)) else { return 0 }
                data.copyBytes(to: bytes, count: data.count)
                return Int32(data.count)
            } catch { return -1 }
        }, size, url.pathExtension.lowercased() == "ac4", &info)
        guard let opened else { throw SourceOpenerError.undecodable(.ac4, url) }
        file = reader
        handle = opened
        length = Int64(info.length)
        position = 0
        processingFormat = DTSDecoder.format(rate: Double(info.rate), channels: info.mask.nonzeroBitCount, mask: UInt64(info.mask))
    }

    func close() throws {
        if let handle { vac4_close(handle) }
        handle = nil
        try? file?.close()
        file = nil
    }

    func seek(to frame: AVAudioFramePosition) throws {
        guard let handle, frame >= 0, frame <= length, vac4_seek(handle, UInt64(frame)) else { throw DTSError.decoding }
        position = frame
    }

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DTSError.decoding }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        guard let handle, let planes = buffer.floatChannelData, !buffer.format.isInterleaved,
              buffer.format.channelCount == processingFormat.channelCount else { throw DTSError.decoding }
        let channels = Int(processingFormat.channelCount)
        let want = Int(min(length, buffer.frameCapacity, 32_768))
        guard want > 0 else { return }
        if scratch.count < want * channels { scratch = .init(repeating: 0, count: want * channels) }
        let count = Int(vac4_read(handle, &scratch, Int32(want)))
        guard count >= 0 else { throw SourceOpenerError.undecodable(.ac4, url) }
        // MacinDecode's IMS and native reference comparisons use 0.5 × Scene PCM.
        // Keep the full Float32 output, without limiting, integer conversion or DRC.
        for c in 0..<channels {
            let output = planes[c]
            for i in 0..<count { output[i] = scratch[i * channels + c] * 0.5 }
        }
        position += Int64(count)
        buffer.frameLength = AVAudioFrameCount(count)
    }
}
