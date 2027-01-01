// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import CVespertineDTS
import Foundation
import SFBAudioEngine

enum DolbyEError: LocalizedError {
    case damaged, clock, programme
    var errorDescription: String? {
        switch self {
        case .damaged: String(localized: "A Dolby E burst is damaged or incomplete. The carrier cannot play as PCM.")
        case .clock: String(localized: "Dolby E needs a 48 kHz carrier with 24 or 25 frames per second.")
        case .programme: String(localized: "This Dolby E programme layout or selection is unsupported.")
        }
    }
}

/// SMPTE 337M in a pair of PCM channels. Preserve the pair through all reads.
/// A lone preamble can be a truncated carrier and must also block PCM playback.
struct DolbyECarrier: Equatable {
    let pair: Int
    let offset: Int
    let bits: Int

    static func find(_ samples: [[Int32]], repeated: Bool = false) -> Self? {
        guard (2...32).contains(samples.count) else { return nil }
        for pair in 0..<(samples.count - 1) {
            let a = samples[pair], b = samples[pair + 1]
            var first: Self?
            for i in 0..<max(0, min(a.count, b.count) - 1) {
                let pa = a[i] & 0xff_ffff, pb = b[i] & 0xff_ffff
                let bits: Int
                if pa == 0xf87200, pb == 0x4e1f00 { bits = 16 }
                else if pa & 0xfffff0 == 0x6f8720, pb & 0xfffff0 == 0x54e1f0 { bits = 20 }
                else if pa == 0x96f872, pb == 0xa54e1f { bits = 24 }
                else { continue }
                guard a[i + 1] >> 8 & 31 == 28 else { continue }
                if let first { return first }
                first = Self(pair: pair, offset: i, bits: bits)
                if !repeated { return first }
            }
        }
        return nil
    }

    /// Left-justified 24-bit values, independent of sample packing.
    static func read(_ decoder: GuardedDecoder, frames: Int, pair: Int? = nil) throws -> [[Int32]] {
        let format = decoder.processingFormat
        let channels = Int(format.channelCount)
        let first = pair ?? 0, count = pair == nil ? channels : 2
        guard (2...32).contains(channels), first >= 0, first <= channels - count, (1...8192).contains(frames),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(frames)) else { throw DolbyEError.damaged }
        // Core Audio hands 24-bit RF64 and Wave64 over as interleaved three-byte integers, which AVAudioPCMBuffer has no typed view of.
        let sample = format.streamDescription.pointee
        let bigEndian = sample.mFormatFlags & kAudioFormatFlagIsBigEndian != 0
        let isPacked = sample.mFormatID == kAudioFormatLinearPCM && sample.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0
            && sample.mBitsPerChannel == 24 && Int(sample.mBytesPerFrame) == 3 * channels
        var result = [[Int32]](repeating: [], count: count)
        while result[0].count < frames {
            if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            try decoder.decode(into: buffer, length: UInt32(frames - result[0].count))
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard n <= frames - result[0].count else { throw DolbyEError.damaged }
            let raw = buffer.audioBufferList.pointee.mBuffers
            let packed = isPacked && Int(raw.mDataByteSize) >= n * 3 * channels ? raw.mData?.assumingMemoryBound(to: UInt8.self) : nil
            for c in 0..<count {
                let channel = c + first
                let plane = format.isInterleaved ? 0 : channel
                func at(_ i: Int) -> Int { format.isInterleaved ? i * buffer.stride + channel : i }
                if let ints = buffer.int32ChannelData {
                    let low16 = sample.mBitsPerChannel == 16 && sample.mFormatFlags & kAudioFormatFlagIsAlignedHigh == 0
                    result[c] += (0..<n).map {
                        let raw = ints[plane][at($0)]
                        let word = bigEndian ? raw.byteSwapped : raw
                        return low16 ? word << 8 : word >> 8
                    }
                } else if let shorts = buffer.int16ChannelData {
                    result[c] += (0..<n).map {
                        let word = shorts[plane][at($0)]
                        return Int32(bigEndian ? word.byteSwapped : word) << 8
                    }
                } else if let floats = buffer.floatChannelData {
                    for i in 0..<n {
                        let raw = floats[plane][at(i)]
                        let x = bigEndian ? Float(bitPattern: raw.bitPattern.byteSwapped) : raw
                        guard x.isFinite else { throw DolbyEError.damaged }
                        result[c].append(Int32(max(-8388608, min(8388607, (x * 8388608).rounded()))))
                    }
                } else if let bytes = packed {
                    result[c] += (0..<n).map { i in
                        let p = bytes + (i * channels + channel) * 3
                        let high = Int32(bigEndian ? p[0] : p[2]), low = Int32(bigEndian ? p[2] : p[0])
                        return Int32(Int8(truncatingIfNeeded: high)) << 16 | Int32(p[1]) << 8 | low
                    }
                } else { throw DolbyEError.damaged }
            }
        }
        return result
    }

    struct Burst {
        let payload: [UInt8]
        let configuration: Int
        let period: Int
        var rate: Int { period == 1920 ? 44_800 : 43_008 }
        var channels: Int { configuration == 0 ? 8 : 6 }
    }

    func burst(_ pair: [[Int32]]) throws -> Burst {
        guard pair.count == 2, let first = Self.find(pair), first.offset == 0, first.bits == bits,
              pair[0][1] & 0x8000 == 0 else { throw DolbyEError.damaged }
        let bitCount = (Int(pair[1][1]) & 0xffffff) >> (24 - bits)
        let words = bitCount / bits
        guard bitCount % bits == 0, words == 3648 || words == 3640,
              min(pair[0].count, pair[1].count) >= 2 + words / 2 else { throw DolbyEError.damaged }
        func word(_ i: Int) -> Int {
            (Int(pair[i % 2][2 + i / 2]) & 0xffffff) >> (24 - bits)
        }
        let sync = word(0)
        guard sync & ~1 == (bits == 16 ? 0x078e : bits == 20 ? 0x0788e : 0x07888e) else { throw DolbyEError.damaged }
        let encrypted = sync & 1 != 0
        let key = encrypted ? word(1) : 0
        let start = encrypted ? 2 : 1
        let header = ((word(start) ^ key) << (28 - bits)) | ((word(start + 1) ^ key) >> (2 * bits - 28))
        let size = (header >> 14) & 1023
        guard size * bits >= 116, start + size + 1 < words else { throw DolbyEError.damaged }
        let code = (header >> 4) & 15
        guard (code == 3 && words == 3648) || (code == 2 && words == 3640) else { throw DolbyEError.clock }
        let configuration = (header >> 8) & 63
        guard configuration == 11 || configuration == 0 else { throw DolbyEError.programme }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(words * 3)
        for i in 0..<words {
            let x = word(i) << (24 - bits)
            bytes.append(UInt8(x >> 16))
            bytes.append(UInt8(truncatingIfNeeded: x >> 8))
            if bits > 16 { bytes.append(UInt8(truncatingIfNeeded: x)) }
        }
        return Burst(payload: bytes, configuration: configuration, period: code == 3 ? 1920 : 2000)
    }
}

/// FFmpeg emits 1,792 samples per video frame. Keeping the native rate
/// preserves duration and leaves sample-rate conversion to the normal engine.
final class DolbyEDecoder: NSObject, PCMDecoding {
    private let reader: GuardedDecoder
    private let carrier: DolbyECarrier
    private let configuration: Int
    private let period: Int
    private var decoder: OpaquePointer?
    private var samples = [Float](repeating: 0, count: 8 * 1792)
    private var cursor = 1792
    private let channels: Int
    private let plane: Int
    let programme: Int
    let processingFormat: AVAudioFormat
    let length: Int64
    private(set) var position: Int64 = 0
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { reader.inputSource }
    var isOpen: Bool { decoder != nil }
    var decodingIsLossless: Bool { false }
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }

    init(reader: GuardedDecoder, carrier: DolbyECarrier, programme: Int) throws {
        guard reader.supportsSeeking, reader.processingFormat.sampleRate == 48_000 else { throw DolbyEError.clock }
        self.reader = reader
        self.carrier = carrier
        self.programme = programme
        try reader.seek(to: Int64(carrier.offset))
        let first = try carrier.burst(DolbyECarrier.read(reader, frames: 2000, pair: carrier.pair))
        // Allow a guard interval, never discard a complete video frame
        // to restart at a later preamble after damage at the beginning.
        guard carrier.offset < first.period else { throw DolbyEError.damaged }
        configuration = first.configuration
        period = first.period
        channels = first.channels
        // FFmpeg emits native pair order for 5.1 + 2 (configuration 0).
        // Never play its aggregate eight-channel mask as one surround mix.
        guard programme == 0 || (programme == 1 && configuration == 0) else { throw DolbyEError.programme }
        plane = programme == 0 ? 0 : 6
        processingFormat = DTSDecoder.format(rate: Double(first.rate), channels: programme == 0 ? 6 : 2,
                                             mask: programme == 0 ? 0x60f : 3)
        guard reader.length > Int64(carrier.offset), reader.length <= 48_000 * 60 * 60 * 12 else { throw DolbyEError.damaged }
        let count = (reader.length - Int64(carrier.offset) + Int64(period - 1)) / Int64(period)
        guard count >= 2 else { throw DolbyEError.damaged }
        length = count * 1792
        super.init()
        // Check every burst before selecting this decoder. Keep just one
        // packet and one PCM block, including for long recordings.
        try reset()
        for _ in 0..<count { try load() }
        try reset()
    }

    deinit { try? close() }

    private func reset() throws {
        try reader.seek(to: Int64(carrier.offset))
        nff_dolby_e_close(decoder)
        decoder = nff_dolby_e_open()
        guard isOpen else { throw DolbyEError.damaged }
        cursor = 1792
        position = 0
    }

    func open() throws {
        if !isOpen { try reader.open(); try reset() }
    }

    func close() throws {
        nff_dolby_e_close(decoder)
        decoder = nil
        try reader.close()
    }

    private func load() throws {
        guard let decoder else { throw DolbyEError.damaged }
        let burst = try carrier.burst(DolbyECarrier.read(reader, frames: period, pair: carrier.pair))
        guard burst.configuration == configuration else { throw DolbyEError.programme }
        guard burst.period == period else { throw DolbyEError.clock }
        guard nff_dolby_e_decode(decoder, burst.payload, Int32(burst.payload.count), Int32(channels),
                                  Int32(burst.rate), &samples, Int32(samples.count)) else { throw DolbyEError.damaged }
        cursor = 0
    }

    func seek(to frame: AVAudioFramePosition) throws {
        guard isOpen, frame >= 0, frame <= length else { throw DolbyEError.damaged }
        if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
        if frame == length { position = frame; return }
        if frame < position { try reset() }
        while position < frame {
            if cursor == 1792 { try load() }
            let skip = min(Int(frame - position), 1792 - cursor)
            cursor += skip
            position += Int64(skip)
        }
    }

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DolbyEError.damaged }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        guard isOpen, buffer.format == processingFormat, let planes = buffer.floatChannelData else { throw DolbyEError.damaged }
        let want = min(Int(length), Int(buffer.frameCapacity), Int(self.length - position))
        var done = 0
        while done < want {
            if cursor == 1792 { try load() }
            let n = min(want - done, 1792 - cursor)
            for c in 0..<Int(processingFormat.channelCount) {
                for i in 0..<n { planes[c][done + i] = samples[(cursor + i) * channels + plane + c] }
            }
            cursor += n
            position += Int64(n)
            done += n
        }
        buffer.frameLength = UInt32(done)
    }
}
