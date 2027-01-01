// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import SFBAudioEngine

/// Explicit first-order FuMa or CHNA-only DirectSpeakers in RIFF, RF64 and BW64.
/// ambisonic.net/fileformats.html defines the order, mask and B-format subtypes.
final class SpatialWaveDecoder: NSObject, PCMDecoding {
    private struct Header {
        var axes: Int
        var rate: Int
        var bytes: Int
        var floating: Bool
        var stride: Int { axes * bytes }
    }

    private let horizontalMatrix: [[Float]]?
    private(set) var directSpeakers: Bool
    var defaultChannels: Int { header.axes == 3 ? 4 : 12 }
    var bitDepth: Int? { directSpeakers && !header.floating ? header.bytes * 8 : nil }
    private let url: URL
    private let file: PlaybackFile
    private let header: Header
    private let start: UInt64
    private(set) var processingFormat: AVAudioFormat
    let length: AVAudioFramePosition
    private(set) var position: AVAudioFramePosition = 0
    private(set) var isOpen = true
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { (try? InputSource(for: url)) ?? InputSource(data: Data()) }
    var decodingIsLossless: Bool { false }
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }

    static func probe(_ url: URL, ring: HorizontalAmbisonics? = nil) throws -> SpatialWaveDecoder? {
        let file = try PlaybackFile(forReadingFrom: url)
        let invalid = SourceOpenerError.unsupported(url)
        guard let head = try file.read(upToCount: 12), head.count == 12,
              head.suffix(4).elementsEqual("WAVE".utf8) else { return nil }
        let type = String(decoding: head.prefix(4), as: UTF8.self)
        guard ["RIFF", "RF64", "BW64"].contains(type) else { return nil }
        func word(_ data: Data, _ offset: Int, _ width: Int = 4) -> Int {
            data[offset..<(offset + width)].reversed().reduce(0) { $0 << 8 | Int($1) }
        }
        let size = try file.seekToEnd()
        guard size >= 12, size <= UInt64(Int64.max) else { throw invalid }
        var end = UInt64(word(head, 4)) + 8
        var audioSize: UInt64?
        var offset: UInt64 = 12
        if type != "RIFF" {
            try file.seek(toOffset: offset)
            guard let ds = try file.read(upToCount: 36), ds.count == 36, ds.prefix(4).elementsEqual("ds64".utf8),
                  word(ds, 4) >= 28 else { return nil }
            let riff = ds.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self)) }
            guard riff <= size - 8 else { throw invalid }
            end = riff + 8
            audioSize = ds.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 16, as: UInt64.self)) }
            offset += UInt64(8 + word(ds, 4) + (word(ds, 4) & 1))
        }
        var fmt: Data?, map: Data?
        var data: (start: UInt64, bytes: UInt64)?
        var xml = false, adm = false, ambiguous = false
        // A CHNA chunk can follow the audio. Read headers by offset and never load the data chunk here.
        for _ in 0..<1024 {
            if offset + 8 > min(size, end) { break }
            try file.seek(toOffset: offset)
            guard let chunk = try file.read(upToCount: 8), chunk.count == 8 else { throw invalid }
            let tag = String(decoding: chunk.prefix(4), as: UTF8.self)
            let n = word(chunk, 4)
            var bytes = UInt64(n)
            if tag == "data", n == 0xffff_ffff, let audioSize { bytes = audioSize }
            offset += 8
            if tag == "chna" || tag == "sxml" { adm = true }
            guard bytes <= min(size, end) - offset else {
                if adm { throw invalid }
                ambiguous = true
                break
            }
            switch tag {
            case "fmt ":
                if fmt != nil { ambiguous = true }
                fmt = try file.read(upToCount: min(n, 40))
            case "data":
                if data != nil { ambiguous = true }
                data = (offset, bytes)
            case "chna":
                guard map == nil, n >= 4, n <= 4 + 40 * 1024,
                      let records = try file.read(upToCount: n), records.count == n else { throw invalid }
                map = records
            case "axml", "bxml", "sxml":
                xml = true
                if tag == "axml", let prefix = try file.read(upToCount: min(n, 65536)),
                   prefix.range(of: Data("audioFormatExtended".utf8)) != nil { adm = true }
            default: break
            }
            offset += bytes + (bytes & 1)
        }
        let bFormatTail: [UInt8] = [0x21, 0x07, 0xd3, 0x11, 0x86, 0x44, 0xc8, 0xc1, 0xca, 0, 0, 0]
        let bFormat = fmt.map { $0.count == 40 && word($0, 0, 2) == 0xfffe && $0.suffix(12).elementsEqual(bFormatTail) } ?? false
        guard bFormat || adm else { return nil }
        if adm && (xml || map == nil || bFormat) { throw SourceOpenerError.undecodable(.adm, url) }
        guard !ambiguous, end <= size, offset == end, let fmt, fmt.count >= 16, let data, data.bytes > 0 else { throw invalid }
        var subtype = word(fmt, 0, 2)
        let bits = word(fmt, 14, 2)
        if subtype == 0xfffe {
            let pcmTail: [UInt8] = [0, 0, 0x10, 0, 0x80, 0, 0, 0xaa, 0, 0x38, 0x9b, 0x71]
            guard fmt.count == 40, word(fmt, 16, 2) == 22, word(fmt, 18, 2) == bits, word(fmt, 20) == 0,
                  bFormat || fmt.suffix(12).elementsEqual(pcmTail) else { throw invalid }
            subtype = word(fmt, 24)
        }
        let h = Header(axes: word(fmt, 2, 2), rate: word(fmt, 4), bytes: bits / 8, floating: subtype == 3)
        guard (8_000...384_000).contains(h.rate), h.axes > 0,
              (subtype == 1 && [16, 24, 32].contains(bits)) || (h.floating && bits == 32),
              word(fmt, 8) == h.rate * h.stride, word(fmt, 12, 2) == h.stride,
              Int(data.bytes).isMultiple(of: h.stride) else { throw invalid }
        var direct: [SpeakerRole]?
        if let map {
            guard let roles = CHNASpeakerMap.roles(map, channels: h.axes),
                  h.axes > 2 || roles == [.frontLeft, .frontRight] else { throw SourceOpenerError.undecodable(.adm, url) }
            direct = roles
        } else if ![3, 4].contains(h.axes) { throw invalid }
        try file.seek(toOffset: data.start)
        return try SpatialWaveDecoder(url, file: file, header: h, start: data.start, bytes: Int(data.bytes), direct: direct, ring: direct == nil ? ring : nil)
    }

    private init(_ url: URL, file: PlaybackFile, header: Header, start: UInt64, bytes: Int, direct: [SpeakerRole]?, ring: HorizontalAmbisonics?) throws {
        directSpeakers = true
        self.url = url
        self.file = file
        self.header = header
        self.start = start
        length = Int64(bytes / header.stride)
        let corners: [SpeakerRole] = [.frontLeft, .frontRight, .backLeft, .backRight]
        horizontalMatrix = ring?.matrix(order: 1, n3d: false)
        let roles = direct ?? ring?.roles ?? (header.axes == 3 ? corners : ImmersiveLayout.surround714.roles)
        guard let layout = ChannelLayouts.layout(labels: roles.map(\.channelLabel)) else { throw DTSError.decoding }
        // Check the original tracks before the B-format matrix mixes the axes.
        let tracks = direct ?? Array(corners.prefix(header.axes))
        guard let raw = ChannelLayouts.layout(labels: tracks.map(\.channelLabel)) else { throw DTSError.decoding }
        processingFormat = AVAudioFormat(standardFormatWithSampleRate: Double(header.rate), channelLayout: raw)
        super.init()
        if (2...32).contains(header.axes) {
            try PCMCarrier.requirePCM(url, stream: nil, decoder: GuardedDecoder(self))
            if position != 0 { try seek(to: 0) }
        }
        directSpeakers = direct != nil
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
            if directSpeakers {
                for i in 0..<frames {
                    for c in 0..<header.axes {
                        let sample = axis(i * header.stride + c * width)
                        guard sample.isFinite else { throw DTSError.decoding }
                        p[c][i] = sample
                    }
                }
                return
            }
            if let horizontalMatrix {
                // FuMa WXY[Z] to ACN/SN3D. Validate Z even though the floor has no vertical axis.
                for i in 0..<frames {
                    let base = i * header.stride
                    let w = axis(base) * Float(2).squareRoot(), x = axis(base + width), y = axis(base + 2 * width)
                    guard w.isFinite, x.isFinite, y.isFinite, horizontal || axis(base + 3 * width).isFinite else { throw DTSError.decoding }
                    for (s, row) in horizontalMatrix.enumerated() {
                        p[s][i] = row[0] * w + row[1] * y + row[3] * x
                    }
                }
                return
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
