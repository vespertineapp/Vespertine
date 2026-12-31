// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

struct IAMFDefinition: Equatable {
    let type, rate, duration, step: Int
    let lengths: [Int]
    var layers: [Int]

    init(_ r: inout IAMFReader, type: Int, layers: [Int]) throws {
        self.type = type
        self.layers = layers
        rate = try r.leb(192000)
        try requireIAMF(rate > 0, "Zero parameter rate")
        if try r.byte() & 128 == 0 {
            duration = try r.leb()
            step = try r.leb()
            try requireIAMF(duration > 0, "Empty parameter definition")
            lengths = step == 0 ? try (0..<r.leb(8192)).map { _ in try r.leb() } : []
        } else {
            duration = 0
            step = 0
            lengths = []
        }
    }

    func block(_ r: inout IAMFReader, samples: Int, rate audioRate: Int) throws -> [IAMFSegment] {
        try requireIAMF(samples > 0 && audioRate > 0, "Missing parameter clock")
        let ticks = duration == 0 ? try r.leb() : duration
        let stride = duration == 0 ? try r.leb() : step
        let count = stride > 0 ? (ticks + stride - 1) / stride : duration == 0 ? try r.leb(8192) : lengths.count
        try requireIAMF((1...8192).contains(count) && ticks > 0, "Invalid parameter duration")
        var result = [IAMFSegment]()
        var time = 0
        for i in 0..<count {
            let size = stride > 0 ? min(stride, ticks - time) : duration == 0 ? try r.leb() : lengths[i]
            try requireIAMF(size > 0 && size <= ticks - time, "Invalid subblock")
            let start = time * audioRate / rate
            time += size
            let end = time * audioRate / rate
            try requireIAMF(end > start && end <= audioRate, "Parameter longer than one second")
            var segment = IAMFSegment(range: start..<end)
            switch type {
            case 0:
                let curve = try r.leb(2)
                segment.a = try r.signed()
                segment.b = curve == 0 ? segment.a : try r.signed()
                if curve == 2 {
                    segment.c = try r.signed()
                    let fraction = try r.byte()
                    if fraction > 0 {
                        let ctrl = (size * fraction + 128) / 256
                        segment.control = Double(ctrl) / Double(size)
                    }
                }
            case 1:
                segment.mode = try r.byte() >> 5
                try requireIAMF(segment.mode & 3 != 3 && count == 1, "Unsupported demix mode")
            case 3...8:
                try requireIAMF(count == 1 && time * audioRate == samples * rate, "Object motion must span one frame")
                let curve = try r.leb()
                try requireIAMF(curve == 0 || curve == 3, "Unsupported object animation")
                segment.interpolate = curve == 3
                for _ in 0..<(type >= 6 ? 2 : 1) { segment.positions.append(try IAMFPosition(&r, type: type)) }
            default:
                try requireIAMF(count == 1 && !layers.isEmpty, "Invalid reconstruction block")
                for layer in layers {
                    let bits = try r.leb(4095)
                    for bit in 0..<12 where bits & (1 << bit) != 0 {
                        segment.recon[layer * 12 + bit] = Float(try r.byte()) / 255
                    }
                }
            }
            result.append(segment)
        }
        try requireIAMF(time == ticks && time * audioRate % (rate * samples) == 0 && r.remaining == 0, "Parameter block length")
        return result
    }
}

struct IAMFSegment {
    let range: Range<Int>
    var a = 0, b = 0, c = 0
    var control: Double?
    var mode = 0
    var positions = [IAMFPosition]()
    var interpolate = false
    var recon: [Int: Float] = [:]

    func amplitude(at sample: Int) -> Float {
        let x = Double(sample - range.lowerBound) / Double(range.count)
        guard let control else {
            return Float(pow(10, (Double(a) + x * Double(b - a)) / 5120))
        }
        // Invert the quadratic time coordinate with the stable root.
        let t = x == 0 ? 0 : x / (control + sqrt(max(0, control * control + (1 - 2 * control) * x)))
        let s = 1 - t
        return Float(pow(10, (s * s * Double(a) + 2 * s * t * Double(c) + t * t * Double(b)) / 5120))
    }
}

struct IAMFGain {
    let id, level: Int
    var offset = 0

    func values(_ unit: IAMFUnit, count: Int) -> [Float] {
        var gains = [Float](repeating: pow(10, Float(level) / 5120), count: count)
        let elapsed = unit.elapsed[id] ?? 0
        for segment in unit.params[id] ?? [] {
            let active = segment.range.clamped(to: elapsed..<(elapsed + count))
            if segment.a == segment.b && segment.control == nil {
                let gain = segment.amplitude(at: segment.range.lowerBound)
                for i in active { gains[i - elapsed] = gain }
            } else {
                for i in active { gains[i - elapsed] = segment.amplitude(at: i) }
            }
        }
        if offset != 0 {
            let factor = pow(10, Float(offset) / 5120)
            for i in gains.indices { gains[i] *= factor }
        }
        return gains
    }
}
