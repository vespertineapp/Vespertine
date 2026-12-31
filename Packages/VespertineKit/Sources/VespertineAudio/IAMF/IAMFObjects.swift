// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// One fixed object, in the polar coordinates used for speaker panning.
/// Azimuth increases to the left. Distance is normalized to the room.
struct IAMFPosition {
    let azimuth, elevation, distance: Double
    private static let degree = Double.pi / 180

    init(_ reader: inout IAMFReader, type: Int) throws {
        if type == 3 || type == 6 {
            let word = try reader.uint(3)
            let az = word >> 15
            azimuth = Double(max(-180, min(180, az >= 256 ? az - 512 : az)))
            let el = Int8(truncatingIfNeeded: word >> 7)
            elevation = Double(max(-90, min(90, el)))
            distance = Double(word & 127) / 127
            return
        }
        let wide = type == 5 || type == 8
        func coordinate(_ r: inout IAMFReader) throws -> Double {
            let value = wide ? try r.signed() : Int(Int8(truncatingIfNeeded: try r.byte()))
            return max(-1, Double(value) / (wide ? 32767 : 127))
        }
        let x = try coordinate(&reader), y = try coordinate(&reader), z = try coordinate(&reader)
        // Cartesian room coordinates are on a cube. Map each edge sector
        // between the corresponding polar speakers with constant power.
        let radius = max(abs(x), abs(y))
        distance = max(radius, abs(z))
        if radius == 0 {
            azimuth = 0
            elevation = z == 0 ? 0 : (z > 0 ? 90 : -90)
            return
        }
        let a, b, fraction: Double
        if y >= abs(x) {
            a = 0
            b = 30
            fraction = abs(x) / radius
        } else if -y >= abs(x) {
            a = 110
            b = 250
            fraction = (1 - abs(x) / radius) / 2
        } else {
            a = 30
            b = 110
            fraction = (1 - y / radius) / 2
        }
        let half = (b - a) / 2
        let pan = tan((fraction - 0.5) * .pi / 2) * tan(half * Self.degree)
        azimuth = (x > 0 ? -1 : 1) * (a + half + atan(pan) / Self.degree)
        let angle = atan(abs(z) / radius) / Self.degree
        elevation = (z < 0 ? -1 : 1) * (angle <= 45 ? angle * 2 / 3 : 30 + (angle - 45) * 4 / 3)
    }

    private typealias Ring = (height: Double, speakers: [(index: Int, angle: Double)])

    /// Each ring lists output indices in IAMF speaker order, skipping LFE.
    private static func rings(_ output: Int) throws -> [Ring] {
        func ring(_ height: Double, _ az: [Double?], at start: Int = 0) -> Ring {
            (height, az.enumerated().compactMap { i, a in a.map { (i + start, $0) } })
        }
        let front = ring(0, [30, -30, 0])
        let five = ring(0, [30, -30, 0, nil, 110, -110])
        let seven = ring(0, [30, -30, 0, nil, 90, -90, 135, -135])
        switch output {
        case 0: return [ring(0, [30, -30])]
        case 1: return [five]
        case 2: return [five, ring(30, [30, -30], at: 6)]
        case 3: return [five, ring(30, [30, -30, 110, -110], at: 6)]
        case 7:
            return [ring(-30, [0, 45, -45], at: 21),
                    ring(0, [60, -60, 0, nil, 135, -135, 30, -30, 180, nil, 90, -90]),
                    ring(30, [45, -45, 0, nil, 135, -135, 90, -90, 180], at: 12),
                    ring(90, [0], at: 15)]
        case 8: return [seven]
        case 9: return [seven, ring(30, [45, -45, 135, -135], at: 8)]
        case 10: return [seven, ring(30, [45, -45], at: 8)]
        case 11: return [front, ring(30, [45, -45], at: 4)]
        case 12: return [ring(0, [0])]
        case 13:
            return [ring(0, [60, -60, 0, nil, 135, -135, 30, -30, 90, -90]),
                    ring(30, [45, -45, 135, -135, 90, -90], at: 10)]
        case 14:
            return [ring(-30, [45, -45, 135, -135], at: 13), seven,
                    ring(30, [45, -45, nil, 135, -135], at: 8), ring(90, [0], at: 10)]
        default: throw IAMFError("Unsupported object speaker layout")
        }
    }

    private func normalized(_ values: [Double]) -> [Double] {
        let length = sqrt(values.reduce(0) { $0 + $1 * $1 })
        return length > 0 ? values.map { $0 / length } : values
    }

    private func layers(_ angle: Double, in rings: [Ring]) -> [(Ring, Double)] {
        guard let upper = rings.firstIndex(where: { $0.height >= angle }) else { return [(rings[rings.count - 1], 1)] }
        let high = rings[upper]
        if upper == 0 || high.height == angle { return [(high, 1)] }
        let low = rings[upper - 1]
        let gains = normalized([sin((high.height - angle) * Self.degree), sin((angle - low.height) * Self.degree)])
        return [(low, gains[0]), (high, gains[1])]
    }

    /// Vector-base amplitude panning on the ring, with a nearest-speaker
    /// fallback beyond the angular span of a front-only pair.
    private func directional(_ speakers: [Double], wraps: Bool) -> [Double] {
        let target = !wraps && abs(azimuth) > 90 ? (azimuth < 0 ? -180.0 : 180.0) - azimuth : azimuth
        var gains = [Double](repeating: 0, count: speakers.count)
        let sorted = speakers.indices.sorted { speakers[$0] < speakers[$1] }
        for (k, i) in sorted.enumerated() {
            if k + 1 == sorted.count && !wraps { break }
            let j = sorted[(k + 1) % sorted.count]
            let a = speakers[i], b = speakers[j] + (j == sorted.first ? 360 : 0)
            let t = target < a ? target + 360 : target
            if t <= b {
                gains[i] = sin((b - t) * Self.degree)
                gains[j] = sin((t - a) * Self.degree)
                return normalized(gains)
            }
        }
        if let nearest = speakers.indices.min(by: { abs(speakers[$0] - target) < abs(speakers[$1] - target) }) {
            gains[nearest] = 1
        }
        return gains
    }

    func gains(_ output: Int) throws -> [Float] {
        let rings = try Self.rings(output)
        var result = [Double](repeating: 0, count: IAMFMatrices.channels[output])
        func add(_ ring: Ring, amount: Double, angle: Double) {
            let angles = ring.speakers.map(\.angle)
            let end = angles.max() ?? 0
            let directional = directional(angles, wraps: end > 90 && (angles.min() ?? 0) < -90)
            let outside = angle < rings[0].height || angle > rings[rings.count - 1].height
            let d = outside ? distance * cos(angle * Self.degree) : distance
            let radius = max(0, min(0.8, 2 * d - 1))
            let weight = d < 0.5 ? d : max(0.5, 5 * d - 4)
            let source = angle * Self.degree, height = ring.height * Self.degree
            // Inverse squared distance to the projected source. Both panners
            // are normalized separately before blending for near-field sound.
            let diffuse = normalized(angles.map { speaker in
                let dot = sin(source) * sin(height) + cos(source) * cos(height) * cos((azimuth - speaker) * Self.degree)
                return 1 / max(0.01, 1 + radius * radius - 2 * radius * dot)
            })
            let blended = normalized(zip(directional, diffuse).map { weight * $0 + (1 - weight) * $1 })
            for (i, speaker) in ring.speakers.enumerated() { result[speaker.index] += amount * blended[i] }
        }
        for (ring, amount) in layers(elevation, in: rings) {
            let end = ring.speakers.map(\.angle).max() ?? 0
            if ring.height != 0 && ring.speakers.count > 1 && end <= 90 && abs(azimuth) > end {
                let adjusted = ring.height * (180 - abs(azimuth)) / (180 - end)
                for (other, scale) in layers(adjusted, in: rings) {
                    add(other, amount: amount * scale, angle: adjusted)
                }
            } else { add(ring, amount: amount, angle: elevation) }
        }
        return normalized(result).map(Float.init)
    }
}
