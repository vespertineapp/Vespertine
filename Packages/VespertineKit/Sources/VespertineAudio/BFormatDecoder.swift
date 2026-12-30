// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import SFBAudioEngine

/// First-order FuMa in an explicitly identified WAVE_FORMAT_EXTENSIBLE stream.
/// ambisonic.net/fileformats.html defines the order, mask and B-format subtypes.
final class BFormatDecoder: NSObject, PCMDecoding {
    private struct Header {
        var axes: Int
        var rate: Int
        var bytes: Int
        var floating: Bool
        var stride: Int { axes * bytes }
    }

    private let url: URL
    private let file: PlaybackFile
    private let header: Header
    private let start: UInt64
    let processingFormat: AVAudioFormat
    let length: AVAudioFramePosition
    private(set) var position: AVAudioFramePosition = 0
    private(set) var isOpen = true
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { (try? InputSource(for: url)) ?? InputSource(data: Data()) }
    var decodingIsLossless: Bool { false }
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }

    static func probe(_ url: URL) throws -> BFormatDecoder? {
        let file = try PlaybackFile(forReadingFrom: url)
        let invalid = SourceOpenerError.unsupported(url)
        guard let head = try file.read(upToCount: 12), head.count == 12,
              head.prefix(4).elementsEqual("RIFF".utf8), head.suffix(4).elementsEqual("WAVE".utf8) else { return nil }
        func word(_ data: Data, _ offset: Int, _ width: Int = 4) -> Int {
            data[offset..<(offset + width)].reversed().reduce(0) { $0 << 8 | Int($1) }
        }
        let end = UInt64(word(head, 4)) + 8
        var header: Header?
        var offset: UInt64 = 12
        // Skip unknown chunks by declared, word-aligned size. Never allocate a file-sized chunk.
        for _ in 0..<1024 {
            if offset + 8 > end { break }
            try file.seek(toOffset: offset)
            guard let chunk = try file.read(upToCount: 8), chunk.count == 8 else { break }
            let bytes = word(chunk, 4)
            offset += 8
            if chunk.prefix(4).elementsEqual("fmt ".utf8) {
                guard header == nil else { throw invalid }
                guard bytes >= 40, let fmt = try file.read(upToCount: 40), fmt.count == 40,
                      word(fmt, 0, 2) == 0xfffe,
                      fmt.suffix(12).elementsEqual([0x21, 0x07, 0xd3, 0x11, 0x86, 0x44, 0xc8, 0xc1, 0xca, 0, 0, 0])
                else { return nil }
                let subtype = word(fmt, 24), bits = word(fmt, 14, 2)
                let h = Header(axes: word(fmt, 2, 2), rate: word(fmt, 4), bytes: bits / 8, floating: subtype == 3)
                guard [3, 4].contains(h.axes), (8_000...384_000).contains(h.rate),
                      (subtype == 1 && [16, 24, 32].contains(bits)) || (h.floating && bits == 32),
                      word(fmt, 8) == h.rate * h.stride, word(fmt, 12, 2) == h.stride,
                      (22...bytes - 18).contains(word(fmt, 16, 2)), word(fmt, 18, 2) == bits,
                      word(fmt, 20) == 0, try file.seekToEnd() >= end else { throw invalid }
                header = h
            } else if chunk.prefix(4).elementsEqual("data".utf8) {
                guard let header else { return nil }
                guard bytes > 0, bytes.isMultiple(of: header.stride), offset + UInt64(bytes + (bytes & 1)) <= end
                else { throw invalid }
                return try BFormatDecoder(url, file: file, header: header, start: offset, bytes: bytes)
            }
            offset += UInt64(bytes + (bytes & 1))
        }
        if header != nil { throw invalid }
        return nil
    }

    private init(_ url: URL, file: PlaybackFile, header: Header, start: UInt64, bytes: Int) throws {
        self.url = url
        self.file = file
        self.header = header
        self.start = start
        length = Int64(bytes / header.stride)
        let roles: [SpeakerRole] = header.axes == 3 ? [.frontLeft, .frontRight, .backLeft, .backRight]
                                                    : ImmersiveLayout.surround714.roles
        guard let layout = ChannelLayouts.layout(labels: roles.map(\.channelLabel)) else { throw DTSError.decoding }
        processingFormat = AVAudioFormat(standardFormatWithSampleRate: Double(header.rate), channelLayout: layout)
    }

    deinit { try? close() }
    func open() throws { guard isOpen else { throw DTSError.decoding } }
    func close() throws {
        if isOpen { isOpen = false; try file.close() }
    }

    func seek(to frame: AVAudioFramePosition) throws {
        guard isOpen, (0...length).contains(frame) else { throw DTSError.decoding }
        try file.seek(toOffset: start + UInt64(frame) * UInt64(header.stride))
        position = frame
    }

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DTSError.decoding }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        guard isOpen, buffer.format == processingFormat, let p = buffer.floatChannelData else { throw DTSError.decoding }
        let frames = min(4096, Int(min(length, buffer.frameCapacity)), Int(self.length - position))
        if frames == 0 { return }
        let size = frames * header.stride
        guard let data = try file.read(upToCount: size), data.count == size else { throw DTSError.decoding }
        let horizontal = header.axes == 3
        let width = header.bytes, floating = header.floating
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            func axis(_ offset: Int) -> Float {
                if width == 2 { return Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: Int16.self))) / 32_768 }
                if width == 3 {
                    let v = Int32(raw[offset]) << 8 | Int32(raw[offset + 1]) << 16 | Int32(raw[offset + 2]) << 24
                    return Float(v) / 2_147_483_648
                }
                let v = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                return floating ? Float(bitPattern: v) : Float(Int32(bitPattern: v)) / 2_147_483_648
            }
            // Sample the first-order field at square or cube corners. W is already FuMa weighted.
            // Scale by 1/sqrt(number of corners) and use a unit direction vector with 3 dB attenuation.
            for i in 0..<frames {
                let base = i * header.stride
                let w = axis(base) * (horizontal ? 0.5 : 0.35355339)
                let scale: Float = horizontal ? 0.25 : 0.14433757
                let x = axis(base + width) * scale, y = axis(base + 2 * width) * scale
                let z = horizontal ? 0 : axis(base + 3 * width) * scale
                guard w.isFinite, x.isFinite, y.isFinite, z.isFinite else { throw DTSError.decoding }
                let floor = w - z
                p[0][i] = floor + x + y
                p[1][i] = floor + x - y
                if horizontal {
                    p[2][i] = w - x + y
                    p[3][i] = w - x - y
                } else {
                    p[2][i] = 0
                    p[3][i] = 0
                    p[4][i] = floor - x + y
                    p[5][i] = floor - x - y
                    p[6][i] = 0
                    p[7][i] = 0
                    p[8][i] = w + z + x + y
                    p[9][i] = w + z + x - y
                    p[10][i] = w + z - x + y
                    p[11][i] = w + z - x - y
                }
            }
        }
        position += Int64(frames)
        buffer.frameLength = AVAudioFrameCount(frames)
    }
}
