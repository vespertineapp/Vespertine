// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import SFBAudioEngine

/// Ambisonics in ACN channel order, only where a CAF says so: the `chan` chunk's layout tag is
/// kAudioChannelLayoutTag_HOA_ACN_SN3D or _N3D, or every channel description is a numbered HOA ACN label of one
/// normalisation (Core Audio Format Specification, CoreAudioBaseTypes.h). A channel count alone never selects this.
enum AmbisonicCAF {
    struct Declared: Equatable {
        let order: Int
        let n3d: Bool
        var channels: Int { (order + 1) * (order + 1) }
    }

    /// The declared order and normalisation, or nil for any other file. An order is returned even when it is outside
    /// what the decoder supports, so the caller can refuse the file instead of routing its channels to speakers.
    static func declared(_ url: URL) -> Declared? {
        guard url.pathExtension.lowercased() == "caf", let file = try? PlaybackFile(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 8), head.count == 8, head.prefix(4).elementsEqual("caff".utf8),
              let size = try? file.seekToEnd() else { return nil }
        func be(_ data: Data, _ offset: Int, _ width: Int) -> UInt64 {
            data[data.startIndex + offset ..< data.startIndex + offset + width].reduce(0) { $0 << 8 | UInt64($1) }
        }
        var offset: UInt64 = 8, channels: Int?
        for _ in 0..<64 {
            guard offset + 12 <= size, (try? file.seek(toOffset: offset)) != nil,
                  let header = try? file.read(upToCount: 12), header.count == 12 else { return nil }
            let type = String(decoding: header.prefix(4), as: UTF8.self)
            let length = Int64(bitPattern: be(header, 4, 8))
            // The audio data chunk may run to the end of the file (size -1). Nothing after it is read.
            if type == "data" { return nil }
            guard length >= 0, UInt64(length) <= size - offset - 12 else { return nil }
            if type == "desc" {
                guard length >= 32, let desc = try? file.read(upToCount: 32), desc.count == 32 else { return nil }
                channels = Int(be(desc, 24, 4))
            } else if type == "chan" {
                guard (12...12 + 20 * 64).contains(length), let chan = try? file.read(upToCount: Int(length)),
                      chan.count == Int(length) else { return nil }
                let tag = UInt32(be(chan, 0, 4)), count = Int(be(chan, 8, 4))
                var n3d: Bool, total: Int
                switch tag >> 16 {
                case 190, 191:
                    n3d = tag >> 16 == 191
                    total = Int(tag & 0xFFFF)
                    if total == 0 { total = channels ?? 0 }
                case 0 where count > 0 && 12 + 20 * count == chan.count:
                    // kAudioChannelLayoutTag_UseChannelDescriptions: labels (2 << 16) | ACN (SN3D) or (3 << 16) | ACN (N3D).
                    let labels = (0..<count).map { UInt32(be(chan, 12 + 20 * $0, 4)) }
                    guard labels.first.map({ $0 >> 16 == 2 || $0 >> 16 == 3 }) == true,
                          labels.enumerated().allSatisfy({ $0.element == (labels[0] & 0xFFFF_0000) | UInt32($0.offset) }) else { return nil }
                    n3d = labels[0] >> 16 == 3
                    total = count
                default:
                    return nil
                }
                let order = Int(Double(total).squareRoot().rounded()) - 1
                guard order >= 1, (order + 1) * (order + 1) == total, channels == nil || channels == total else { return nil }
                return Declared(order: order, n3d: n3d)
            }
            offset += 12 + UInt64(length)
        }
        return nil
    }
}

/// Orders one to three rendered to 7.1.4 with a basic projection decoder and max-rE weights. The speaker directions are
/// ITU-R BS.2051-3 System J (4+7+0). This is not AllRAD or a measured decoder: the floor has no speakers below the
/// listener and sources from below fold upwards. The LFE stays silent.
final class AmbisonicDecoder: NSObject, PCMDecoding {
    static let maxOrder = 3
    let declared: AmbisonicCAF.Declared
    private let inner: PCMDecoding
    private let scratch: AVAudioPCMBuffer
    /// Gains per speaker (12, in ImmersiveLayout order) and ACN channel.
    let matrix: [[Float]]
    let processingFormat: AVAudioFormat
    var sourceFormat: AVAudioFormat { inner.sourceFormat }
    var inputSource: InputSource { inner.inputSource }
    var isOpen: Bool { inner.isOpen }
    var decodingIsLossless: Bool { false }  // A speaker mix of the sound field.
    var supportsSeeking: Bool { inner.supportsSeeking }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }
    var length: AVAudioFramePosition { inner.length }
    var position: AVAudioFramePosition { inner.position }

    init(_ inner: PCMDecoding, declared: AmbisonicCAF.Declared) throws {
        let input = inner.processingFormat
        guard (1...Self.maxOrder).contains(declared.order), Int(input.channelCount) == declared.channels,
              let scratch = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 4_096),
              let layout = ChannelLayouts.layout(labels: ImmersiveLayout.surround714.roles.map(\.channelLabel)) else {
            throw DTSError.decoding
        }
        self.inner = inner
        self.declared = declared
        self.scratch = scratch
        matrix = Self.decodingMatrix(order: declared.order, n3d: declared.n3d)
        processingFormat = AVAudioFormat(standardFormatWithSampleRate: input.sampleRate, channelLayout: layout)
    }

    /// Azimuth anticlockwise from the front, elevation upwards, in degrees, in ImmersiveLayout.surround714 order.
    static let speakers: [(azimuth: Double, elevation: Double)?] = [
        (30, 0), (-30, 0), (0, 0), nil, (135, 0), (-135, 0), (90, 0), (-90, 0),
        (45, 45), (-45, 45), (135, 45), (-135, 45),
    ]

    /// Real spherical harmonics in ACN order with SN3D normalisation (AmbiX), orders 0 to 3.
    static func harmonics(azimuth: Double, elevation: Double, order: Int) -> [Double] {
        let a = azimuth * .pi / 180, e = elevation * .pi / 180
        let c = cos(e), s = sin(e)
        var y: [Double] = [1]
        if order >= 1 { y += [sin(a) * c, s, cos(a) * c] }
        if order >= 2 {
            let k = 3.0.squareRoot() / 2
            y += [k * sin(2 * a) * c * c, k * sin(a) * sin(2 * e), (3 * s * s - 1) / 2, k * cos(a) * sin(2 * e), k * cos(2 * a) * c * c]
        }
        if order >= 3 {
            let k3 = (5.0 / 8).squareRoot(), k2 = 15.0.squareRoot() / 2, k1 = (3.0 / 8).squareRoot()
            y += [k3 * sin(3 * a) * c * c * c, k2 * sin(2 * a) * s * c * c, k1 * sin(a) * c * (5 * s * s - 1),
                  s * (5 * s * s - 3) / 2,
                  k1 * cos(a) * c * (5 * s * s - 1), k2 * cos(2 * a) * s * c * c, k3 * cos(3 * a) * c * c * c]
        }
        return y
    }

    /// max-rE weight of degree n for order N: P_n(cos(137.9° / (N + 1.51))).
    static func maxRE(_ n: Int, order: Int) -> Double {
        let x = cos(137.9 / (Double(order) + 1.51) * .pi / 180)
        var p0 = 1.0, p1 = x
        if n == 0 { return 1 }
        for k in 1..<n { (p0, p1) = (p1, (Double(2 * k + 1) * x * p1 - Double(k) * p0) / Double(k + 1)) }
        return p1
    }

    /// Projection: each speaker samples the field in its direction with max-rE weights. The whole matrix is scaled so a
    /// plane wave from the front keeps its energy across the speakers. N3D input is first brought to SN3D.
    static func decodingMatrix(order: Int, n3d: Bool) -> [[Float]] {
        let count = (order + 1) * (order + 1)
        let degree = (0..<count).map { Int(Double($0).squareRoot()) }
        let rows: [[Double]] = speakers.map { direction in
            guard let direction else { return [Double](repeating: 0, count: count) }
            let y = harmonics(azimuth: direction.azimuth, elevation: direction.elevation, order: order)
            return (0..<count).map { maxRE(degree[$0], order: order) * Double(2 * degree[$0] + 1) * y[$0] }
        }
        let front = harmonics(azimuth: 0, elevation: 0, order: order)
        let energy = rows.reduce(0) { sum, row in
            let g = zip(row, front).reduce(0) { $0 + $1.0 * $1.1 }
            return sum + g * g
        }
        let scale = 1 / energy.squareRoot()
        return rows.map { row in
            (0..<count).map { Float(row[$0] * scale / (n3d ? Double(2 * degree[$0] + 1).squareRoot() : 1)) }
        }
    }

    func open() throws { if !inner.isOpen { try inner.open() } }
    func close() throws { try inner.close() }
    func seek(to frame: AVAudioFramePosition) throws { try inner.seek(to: frame) }

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DTSError.decoding }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        guard buffer.format == processingFormat, let out = buffer.floatChannelData else { throw DTSError.decoding }
        let want = min(length, buffer.frameCapacity, scratch.frameCapacity)
        try inner.decode(into: scratch, length: want)
        let frames = Int(scratch.frameLength)
        guard frames > 0 else { return }
        let channels = declared.channels, interleaved = scratch.format.isInterleaved, stride = scratch.stride
        func sample(_ c: Int, _ i: Int) -> Float {
            let plane = interleaved ? 0 : c, index = interleaved ? i * stride + c : i
            if let f = scratch.floatChannelData { return f[plane][index] }
            if let x = scratch.int32ChannelData { return Float(x[plane][index]) / 2_147_483_648 }
            if let x = scratch.int16ChannelData { return Float(x[plane][index]) / 32_768 }
            return .nan
        }
        for s in 0..<matrix.count { out[s].update(repeating: 0, count: frames) }
        for c in 0..<channels {
            for i in 0..<frames {
                let x = sample(c, i)
                guard x.isFinite else { throw DTSError.decoding }
                for s in 0..<matrix.count where matrix[s][c] != 0 { out[s][i] += matrix[s][c] * x }
            }
        }
        buffer.frameLength = AVAudioFrameCount(frames)
    }
}
