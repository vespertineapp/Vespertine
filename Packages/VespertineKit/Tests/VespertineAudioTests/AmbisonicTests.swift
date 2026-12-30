// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Ambisonics in ACN order")
struct AmbisonicTests {
    /// A Float32 CAF with a `chan` chunk. `tag` nil writes no layout; `labels` writes channel descriptions instead.
    static func caf(_ planes: [[Float]], tag: UInt32?, labels: [UInt32]? = nil, chanSize: Int64? = nil) throws -> URL {
        var out = Data("caff".utf8) + [0, 1, 0, 0]
        func u32(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.bigEndian, Array.init) }
        func i64(_ v: Int64) -> [UInt8] { withUnsafeBytes(of: v.bigEndian, Array.init) }
        let channels = planes.count, frames = planes[0].count
        out += Data("desc".utf8) + i64(32)
        out += withUnsafeBytes(of: Double(48_000).bitPattern.bigEndian, Array.init)
        out += Data("lpcm".utf8) + u32(1 | 2 | 8)  // float, little-endian, packed
        out += u32(UInt32(4 * channels)) + u32(1) + u32(UInt32(channels)) + u32(32)
        if let tag {
            var body = u32(tag) + u32(0) + u32(UInt32(labels?.count ?? 0))
            for label in labels ?? [] { body += u32(label) + u32(0) + [UInt8](repeating: 0, count: 12) }
            out += Data("chan".utf8) + i64(chanSize ?? Int64(body.count)) + body
        }
        var data = [UInt8](u32(0))
        for i in 0..<frames {
            for c in 0..<channels { data += withUnsafeBytes(of: planes[c][i].bitPattern.littleEndian, Array.init) }
        }
        out += Data("data".utf8) + i64(Int64(data.count)) + data
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hoa-\(UUID().uuidString).caf")
        try out.write(to: url)
        return url
    }

    /// A 1 kHz plane wave from one direction, SN3D or N3D.
    static func planeWave(order: Int, azimuth: Double, elevation: Double, n3d: Bool = false, frames: Int = 4_800) -> [[Float]] {
        let y = AmbisonicDecoder.harmonics(azimuth: azimuth, elevation: elevation, order: order)
        return y.enumerated().map { k, gain in
            let n = Int(Double(k).squareRoot())
            let g = gain * (n3d ? Double(2 * n + 1).squareRoot() : 1)
            return (0..<frames).map { Float(0.25 * g * sin(2 * .pi * 1_000 * Double($0) / 48_000)) }
        }
    }

    static func levels(_ url: URL) throws -> [Double] {
        let decoder = try SourceOpener.pcmDecoder(for: url)
        let b = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 4_800))
        try decoder.decode(into: b)
        try #require(b.frameLength > 1_000)
        return (0..<Int(b.format.channelCount)).map { c in
            let x = UnsafeBufferPointer(start: b.floatChannelData![c], count: Int(b.frameLength))
            return (x.reduce(0) { $0 + Double($1) * Double($1) } / Double(x.count)).squareRoot()
        }
    }

    @Test("SN3D harmonics are orthogonal with norm 4π/(2n+1) up to third order")
    func orthogonality() {
        // Gauss–Legendre would be exact; a fine grid is close enough to catch a wrong coefficient or sign.
        var gram = [[Double]](repeating: [Double](repeating: 0, count: 16), count: 16)
        let steps = 180
        for i in 0..<steps {
            let e = -90 + (Double(i) + 0.5) * 180 / Double(steps)
            for j in 0..<(2 * steps) {
                let a = (Double(j) + 0.5) * 360 / Double(2 * steps)
                let y = AmbisonicDecoder.harmonics(azimuth: a, elevation: e, order: 3)
                let w = cos(e * .pi / 180) * (.pi / Double(steps)) * (.pi / Double(steps))
                for p in 0..<16 { for q in 0..<16 { gram[p][q] += y[p] * y[q] * w } }
            }
        }
        for p in 0..<16 {
            for q in 0..<16 {
                let n = Int(Double(p).squareRoot())
                let expected = p == q ? 4 * Double.pi / Double(2 * n + 1) : 0
                #expect(abs(gram[p][q] - expected) < 2e-3, "ACN \(p), \(q)")
            }
        }
    }

    @Test("A plane wave arrives at the nearest speaker at each order", arguments: [1, 2, 3])
    func directions(order: Int) throws {
        // ImmersiveLayout order: FL FR C LFE BL BR SL SR TFL TFR TBL TBR.
        let cases: [(Double, Double, Int)] = [(0, 0, 2), (90, 0, 6), (-90, 0, 7), (45, 45, 8), (-135, 45, 11), (-135, 0, 5), (30, 0, 0)]
        for (azimuth, elevation, speaker) in cases {
            let url = try Self.caf(Self.planeWave(order: order, azimuth: azimuth, elevation: elevation), tag: (190 << 16) | UInt32((order + 1) * (order + 1)))
            defer { try? FileManager.default.removeItem(at: url) }
            let level = try Self.levels(url)
            #expect(level.count == 12)
            #expect(level.indices.max(by: { level[$0] < level[$1] }) == speaker, "order \(order) from \(azimuth)°, \(elevation)°: \(level)")
            #expect(level[3] == 0)
        }
    }

    @Test("N3D and channel descriptions give the same speakers as SN3D", arguments: [1, 3])
    func normalisations(order: Int) throws {
        let count = UInt32((order + 1) * (order + 1))
        let sn3d = try Self.caf(Self.planeWave(order: order, azimuth: 60, elevation: 20), tag: (190 << 16) | count)
        let n3d = try Self.caf(Self.planeWave(order: order, azimuth: 60, elevation: 20, n3d: true), tag: (191 << 16) | count)
        let described = try Self.caf(Self.planeWave(order: order, azimuth: 60, elevation: 20), tag: 0,
                                     labels: (0..<count).map { (2 << 16) | $0 })
        defer { [sn3d, n3d, described].forEach { try? FileManager.default.removeItem(at: $0) } }
        let a = try Self.levels(sn3d), b = try Self.levels(n3d), c = try Self.levels(described)
        for s in 0..<12 {
            #expect(abs(a[s] - b[s]) < 1e-5 && abs(a[s] - c[s]) < 1e-6, "speaker \(s)")
        }
        let probed = try SourceOpener.probe(n3d)
        #expect(probed.format.codec == "Ambisonics (ACN/N3D)")
        #expect(probed.decoderName.contains("order \(order)"))
        #expect(try SourceOpener.pcmDecoder(for: n3d).decodingIsLossless == false)
    }

    @Test("Untagged, fourth-order and damaged files are never decoded as a sound field")
    func refusals() throws {
        let untagged = try Self.caf(Self.planeWave(order: 1, azimuth: 0, elevation: 0), tag: nil)
        let fourth = try Self.caf([[Float]](repeating: [Float](repeating: 0, count: 480), count: 25), tag: (190 << 16) | 25)
        let mixed = try Self.caf(Self.planeWave(order: 1, azimuth: 0, elevation: 0), tag: 0, labels: [(2 << 16), (3 << 16) | 1, (2 << 16) | 2, (2 << 16) | 3])
        let damaged = try Self.caf(Self.planeWave(order: 1, azimuth: 0, elevation: 0), tag: (190 << 16) | 4, chanSize: 1 << 40)
        defer { [untagged, fourth, mixed, damaged].forEach { try? FileManager.default.removeItem(at: $0) } }
        #expect(AmbisonicCAF.declared(untagged) == nil)
        #expect(try SourceOpener.probe(untagged).format.codec != "Ambisonics (ACN/SN3D)")
        #expect(AmbisonicCAF.declared(fourth) == .init(order: 4, n3d: false))
        #expect(throws: (any Error).self) { _ = try SourceOpener.probe(fourth) }
        #expect(AmbisonicCAF.declared(mixed) == nil)
        #expect(AmbisonicCAF.declared(damaged) == nil)
    }

    @Test("A seek continues the same speaker feed")
    func seek() throws {
        let url = try Self.caf(Self.planeWave(order: 2, azimuth: 120, elevation: 10, frames: 9_600), tag: (190 << 16) | 9)
        defer { try? FileManager.default.removeItem(at: url) }
        let whole = try SourceOpener.pcmDecoder(for: url)
        let all = try #require(AVAudioPCMBuffer(pcmFormat: whole.processingFormat, frameCapacity: 9_600))
        var filled = 0
        let part = try #require(AVAudioPCMBuffer(pcmFormat: whole.processingFormat, frameCapacity: 4_096))
        while filled < 9_600 {
            try whole.decode(into: part)
            if part.frameLength == 0 { break }
            for c in 0..<12 { (all.floatChannelData![c] + filled).update(from: part.floatChannelData![c], count: Int(part.frameLength)) }
            filled += Int(part.frameLength)
        }
        try #require(filled == 9_600)
        let seeking = try SourceOpener.pcmDecoder(for: url)
        try seeking.seek(to: 5_001)
        try seeking.decode(into: part)
        for c in 0..<12 {
            #expect(UnsafeBufferPointer(start: part.floatChannelData![c], count: 1_000)
                .elementsEqual(UnsafeBufferPointer(start: all.floatChannelData![c] + 5_001, count: 1_000)))
        }
    }
}
