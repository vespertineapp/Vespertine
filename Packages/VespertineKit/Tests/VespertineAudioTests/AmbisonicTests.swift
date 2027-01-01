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

extension AmbisonicTests {
    // A unit plane wave at every degree, scaled down for PCM. Compute ACN independently of the decoder.
    static func circle(order: Int, n3d: Bool) -> [[Float]] {
        var planes = [[Float]](repeating: [], count: (order + 1) * (order + 1))
        for degree in 0..<360 {
            let a = Double(degree) * .pi / 180
            let k = sqrt(3.0) / 2, h = sqrt(5.0 / 8), b = sqrt(3.0 / 8)
            let y: [Double] = [1, sin(a), 0, cos(a), k * sin(2*a), 0, -0.5, 0, k * cos(2*a),
                               h * sin(3*a), 0, -b * sin(a), 0, -b * cos(a), 0, h * cos(3*a)]
            for i in planes.indices {
                let n = Int(sqrt(Double(i)))
                planes[i].append(Float(y[i] * (n3d ? sqrt(Double(2*n + 1)) : 1) / 4))
            }
        }
        return planes
    }

    // Signed gains from scripts/ambisonic-directions.py. FL FR C SL SR [BL BR], front/left/back.
    static let reference: [[[Double]]] = [
        [[0.543052, 0.543052, 0.602101, 0.153478, 0.153478],
         [0.450877, 0.014944, 0.272511, 0.845543, 0.010862],
         [-0.077231, -0.077231, -0.057078, 0.702927, 0.702927]],
        [[0.553884, 0.553884, 0.61987, 0.013715, 0.013715],
         [0.502021, -0.072497, -0.130706, 0.825872, 0.209676],
         [-0.002677, -0.002677, 0.062018, 0.706557, 0.706557]],
        [[0.554307, 0.554307, 0.622587, 0.016731, 0.016731],
         [0.502418, 0.01297, -0.129991, 0.843017, 0.138443],
         [-0.036845, -0.036845, 0.007973, 0.705774, 0.705774]],
        [[0.543113, 0.543113, 0.599284, 0.144389, 0.144389, 0.036561, 0.036561],
         [0.42981, 0.031273, 0.242629, 0.630067, -0.217752, 0.540596, 0.139961],
         [-0.08203, -0.08203, -0.114026, 0.267926, 0.267926, 0.643996, 0.643996]],
        [[0.554792, 0.554792, 0.619111, 0.02677, 0.02677, -0.012131, -0.012131],
         [0.394132, -0.071485, -0.086057, 0.782954, 0.014034, 0.465632, 0.07506],
         [0.005336, 0.005336, 0.036487, -0.030854, -0.030854, 0.708141, 0.708141]],
        [[0.553324, 0.553324, 0.622732, 0.004269, 0.004269, 0.001432, 0.001432],
         [0.309576, 0.000834, -0.077409, 0.875716, 0.010895, 0.362312, 0.000532],
         [-0.000663, -0.000663, -0.016153, -0.027005, -0.027005, 0.706568, 0.706568]],
    ]

    static func checkCircle(_ url: URL, order: Int, seven: Bool, folded: Bool = false, fumaAxes: Int? = nil) throws {
        let labels = seven ? SpeakerSetupDeviceTests.hdmi71 : SpeakerSetupDeviceTests.mpeg51
        var caps = TrueHDPackingTests.receiver()
        caps.speakerLabels = labels
        caps.speakerLayoutChannels = labels.count
        let item = PlayableItem(url: url)
        let device = GoldenRender.Device(name: "Speakers", capabilities: caps, streamChannels: labels.count)
        let output: IAMFOutput = seven ? .surround71 : .surround51
        let probe = try SourceOpener.probe(url, iamfOutput: folded ? nil : output)
        if !folded {
            #expect(probe.format.channels == labels.count)
            #expect(!probe.matchesScene(.surround714, estimateIMS: false, iamfOutput: seven ? .surround51 : .surround71))
        }
        let plan = GoldenRender.plan(probe, item: item, device: device, settings: .init())
        let decoder = try SourceOpener.decoder(for: probe, plan: plan, item: item)
        if !folded {
            let reopened = try PlaybackEngine.reopen(probe, decoder: decoder, at: url, plan: plan, item: item)
            #expect(reopened?.0.format == probe.format)
        }
        let session = try GoldenRender.Session(plan: plan, device: device, settings: .init())
        let decoding = try GoldenRender.decoding(item, probed: probe, decoder: decoder, session: session, settings: .init())
        let chunk = decoding.convertChunk()
        try #require(chunk.frames == 360)
        let samples = try #require(chunk.data)
        let angles = seven ? [30, -30, 0, 90, -90, 135, -135] : [30, -30, 0, 110, -110]
        let slots = seven ? [0, 1, 3, 4, 5, 6, 7] : [0, 1, 2, 4, 5]
        let index = (seven ? 3 : 0) + order - 1
        var squaredError = 0.0
        for degree in 0..<360 {
            let start = degree * labels.count
            #expect(samples[start + (seven ? 2 : 3)] == 0)
            let gains = slots.map { Double(samples[start + $0]) * 4 }
            var energy = 0.0, x = 0.0, y = 0.0
            for (angle, gain) in zip(angles, gains) {
                let relative = Double(angle - degree) * .pi / 180
                energy += gain * gain
                x += gain * gain * cos(relative)
                y += gain * gain * sin(relative)
            }
            let error = abs(atan2(y, x)) * 180 / .pi
            squaredError += error * error
            if folded { continue }
            #expect(abs(10 * log10(energy)) < 0.04 && gains.allSatisfy { abs($0) < 0.94 })
            if degree % 90 == 0 {
                let expected = reference[index][degree == 270 ? 1 : degree / 90]
                let mirror = [1, 0, 2, 4, 3, 6, 5]
                for i in gains.indices {
                    #expect(abs(gains[i] - expected[degree == 270 ? mirror[i] : i]) < 0.00001)
                }
                let dominant = [2, 3, seven ? 5 : 3, 4][degree / 90]
                #expect(abs(gains[dominant]) == gains.map(abs).max())
                #expect(error < 1.1)
            }
        }
        let rms = sqrt(squaredError / 360)
        let expected = folded ? [17.537, 22.504, 25.151, 7.844, 10.433, 11.647] : [14.420, 3.465, 2.870, 6.681, 2.797, 0.943]
        if let fumaAxes {
            let original = seven ? [7.938, 8.054] : [20.515, 28.799]
            #expect(abs(rms - original[fumaAxes - 3]) < 0.01)
        } else {
            #expect(abs(rms - expected[index]) < 0.01)
        }
    }

    @Test("ACN floor decode and the original height fold agree with independent energy vectors", arguments: [1, 2, 3], [false, true])
    func horizontal(order: Int, seven: Bool) throws {
        for n3d in [false, true] {
            let planes = Self.circle(order: order, n3d: n3d)
            let url = try Self.caf(planes, tag: (UInt32(n3d ? 191 : 190) << 16) | UInt32(planes.count))
            defer { try? FileManager.default.removeItem(at: url) }
            try Self.checkCircle(url, order: order, seven: seven)
            if !n3d { try Self.checkCircle(url, order: order, seven: seven, folded: true) }
        }
    }
}
