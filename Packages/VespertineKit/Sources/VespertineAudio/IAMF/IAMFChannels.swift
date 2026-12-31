// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Layer order is coupled pairs first, then centre, LFE and the residual L2.
/// Keep different reductions of a speaker distinct until reconstruction ends.
struct IAMFChannels {
    private enum Role: Hashable {
        case backC, sub2, topCenter, topFrontC, topRearC, bottomC, bottomL, bottomR, bottomBackL, bottomBackR
        case mono, l2, r2, l3, r3, l, r, center, sub, ls, rs, sideL, sideR, backL, backR
        case tf3L, tf3R, tf2L, tf2R, topL, topR, rearL, rearR, wideL, wideR, midL, midR
    }
    private struct Shape {
        let bed, top, system: Int
        init(_ bed: Int, _ top: Int, _ system: Int) { self.bed = bed; self.top = top; self.system = system }
        var result: [Role] {
            if bed == 1 { return [.mono] }
            if bed == 2 { return [.l2, .r2] }
            if bed == 3 { return [.l3, .r3, .center, .sub, .tf3L, .tf3R] }
            if system == 7 { return [.l, .r, .center, .sub, .backL, .backR, .wideL, .wideR, .backC, .sub2,
                                      .sideL, .sideR, .topL, .topR, .topFrontC, .topCenter, .rearL, .rearR,
                                      .midL, .midR, .topRearC, .bottomC, .bottomL, .bottomR] }
            if system == 14 { return [.l, .r, .center, .sub, .sideL, .sideR, .backL, .backR, .topL, .topR,
                                       .topCenter, .rearL, .rearR, .bottomL, .bottomR, .bottomBackL, .bottomBackR] }
            if bed == 9 { return [.l, .r, .center, .sub, .backL, .backR, .wideL, .wideR, .sideL, .sideR,
                                  .topL, .topR, .rearL, .rearR, .midL, .midR] }
            var order: [Role] = [.l, .r, .center, .sub]
            order += bed == 5 ? [.ls, .rs] : [.sideL, .sideR, .backL, .backR]
            if top == 2 { order += [.tf2L, .tf2R] }
            if top == 4 { order += [.topL, .topR, .rearL, .rearR] }
            return order
        }
    }
    private static let shapes = [Shape(1,0,12), Shape(2,0,0), Shape(5,0,1), Shape(5,2,2), Shape(5,4,3),
                                 Shape(7,0,8), Shape(7,2,10), Shape(7,4,9), Shape(3,2,11)]
    private static let expanded: [[Role]] = [
        [.sub], [.ls, .rs], [.sideL, .sideR], [.backL, .backR], [.topL, .topR], [.rearL, .rearR],
        [.topL, .topR, .rearL, .rearR], [.l, .r, .center],
        [.wideL, .wideR, .l, .r, .sideL, .sideR, .backL, .backR, .topL, .topR, .midL, .midR, .rearL, .rearR, .center, .sub],
        [.l, .r], [.sideL, .sideR], [.midL, .midR], [.topL, .topR, .midL, .midR, .rearL, .rearR],
        [.wideL, .wideR, .l, .r, .sideL, .sideR, .backL, .backR, .topL, .topR, .midL, .midR, .rearL, .rearR,
         .bottomL, .bottomR, .center, .backC, .topFrontC, .topCenter, .topRearC, .bottomC, .sub, .sub2],
        [.sub, .sub2], [.bottomL, .bottomR, .bottomC],
        [.l, .r, .sideL, .sideR, .backL, .backR, .topL, .topR, .rearL, .rearR, .bottomL, .bottomR, .bottomBackL,
         .bottomBackR, .center, .topCenter, .sub],
        [.bottomL, .bottomR, .bottomBackL, .bottomBackR], [.topCenter], [.topL, .topR, .rearL, .rearR, .topCenter]
    ]
    private static let masks: [Role: Int] = [.mono:32, .l2:32, .r2:16, .l3:32, .r3:16,
        .ls:8, .rs:4, .tf3L:2, .tf3R:1, .tf2L:2, .tf2R:1]
    private static let reconRoles: [Role] = [.l, .center, .r, .ls, .rs, .topL, .topR, .backL, .backR, .rearL, .rearR, .sub]
    private var history: [Int: Float] = [:]
    private var weightIndex = 0
    private var started = false
    private var mode = 0

    // Inverse of the scalable height path for the two reduced height layouts.
    func reduction(to target: Int, fallback: [[Float]]) -> [[Float]] {
        guard system == 9 && (target == 10 || target == 11) else { return fallback }
        let d: Float = mode & 3 == 2 ? 0.866 : 0.707
        let alpha: Float = mode & 3 == 1 ? 0.707 : 1
        let beta: Float = mode & 3 == 2 ? 0.866 : alpha
        let width = IAMFMatrices.channels[target]
        var matrix = Array(repeating: [Float](repeating: 0, count: width), count: 12)
        for c in 0..<(width - 2) { matrix[c][c] = 1 }
        for side in 0...1 {
            let top = width - 2 + side
            matrix[8 + side][top] = 1
            matrix[10 + side][top] = d
            if target == 11 {
                matrix[4 + side][side] = alpha * d
                matrix[6 + side][side] = beta * d
                matrix[4 + side][top] = alpha * d * Self.weights[weightIndex]
                matrix[6 + side][top] = beta * d * Self.weights[weightIndex]
            }
        }
        return matrix
    }
    private static let weights: [Float] = [0, 0.0179, 0.0391, 0.0658, 0.1038, 0.25, 0.3962, 0.4342, 0.4609, 0.4821, 0.5]
    private var groups: [(Shape, [Role], IAMFLayer)] = []
    private let expanded: Bool
    let system: Int

    init(_ layers: [IAMFLayer], target: Int) throws {
        expanded = layers.first.map { $0.layout >= 16 } ?? false
        var previous = Shape(0, 0, 0)
        var selected: Int?
        for layer in layers {
            var names = [Role]()
            let shape: Shape
            if expanded {
                let index = layer.layout - 16
                try requireIAMF(layers.count == 1 && Self.expanded.indices.contains(index), "Expanded channel group")
                names = Self.expanded[index]
                switch index {
                case 1: shape = Self.shapes[4]
                case 0...7: shape = Self.shapes[7]
                case 8...12: shape = Shape(9, 6, 13)
                case 13...15: shape = Shape(10, 9, 7)
                default: shape = Shape(7, 5, 14)
                }
            } else {
                try requireIAMF(Self.shapes.indices.contains(layer.layout), "Unknown channel group")
                shape = Self.shapes[layer.layout]
                let old = previous.bed, new = shape.bed
                try requireIAMF(new >= old && shape.top >= previous.top, "Decreasing scalable layout")
                if old == 0 {
                    if new == 1 { names = [.mono] }
                    if new == 2 { names = [.l2, .r2] }
                    if new == 3 { names = [.l3, .r3] }
                }
                if old < 5 && new >= 5 { names += [.l, .r] }
                if old < 7 && new == 7 { names += [.sideL, .sideR] }
                if old == 0 && new == 5 { names += [.ls, .rs] }
                if old == 0 && new == 7 { names += [.backL, .backR] }
                if shape.top > previous.top {
                    if shape.top == 2 { names += new == 3 ? [.tf3L, .tf3R] : [.tf2L, .tf2R] }
                    if shape.top == 4 {
                        names += [.topL, .topR]
                        if previous.top == 0 { names += [.rearL, .rearR] }
                    }
                }
                if old < 3 && new >= 3 { names += [.center, .sub] }
                if old == 1 && new >= 2 { names.append(.l2) }
            }
            let singles = names.filter { [.mono, .center, .sub, .sub2, .backC, .topFrontC, .topCenter, .topRearC, .bottomC].contains($0) }.count +
                (previous.bed == 1 && shape.bed >= 2 ? 1 : 0)
            try requireIAMF(names.count == layer.streams + layer.pairs && singles == layer.streams - layer.pairs,
                            "Inconsistent coupled channels")
            groups.append((shape, names, layer))
            previous = shape
            if shape.system == target { selected = groups.count }
        }
        if let selected { groups.removeLast(groups.count - selected) }
        guard let last = groups.last else { throw IAMFError("Empty channel layout") }
        system = last.0.system
    }

    /// The parameter state of one unit: demixing mode and weight, and smoothed
    /// reconstruction gains. Playback and seeking both advance it once per unit,
    /// so a seek can restore it without decoding audio.
    mutating func advance(element: IAMFElement, unit: IAMFUnit) -> (weight: Float, recon: [Int: (prior: Float, current: Float)]) {
        let demix = element.demix.flatMap { unit.params[$0]?.first }
        mode = demix?.mode ?? element.mode
        if demix == nil { weightIndex = element.weight }
        else if started { weightIndex = max(0, min(10, weightIndex + (mode < 4 ? -1 : 1))) }
        started = true
        let recon = element.recon.flatMap { unit.params[$0]?.first?.recon } ?? [:]
        var smoothed = [Int: (prior: Float, current: Float)]()
        for (index, group) in groups.enumerated() where index > 0 && group.2.recon {
            for bit in 0..<12 {
                let key = index * 12 + bit
                guard let gain = recon[key] else { continue }
                let prior = history[key] ?? 1
                let current = prior * 0.75 + gain * 0.25
                history[key] = current
                smoothed[key] = (prior, current)
            }
        }
        return (Self.weights[weightIndex], smoothed)
    }

    mutating func render(_ planes: [[Float]], element: IAMFElement, unit: IAMFUnit, samples: Int, overlap: Int) throws -> [[Float]] {
        let state = advance(element: element, unit: unit)
        let alpha: Float = mode & 3 == 1 ? 0.707 : 1
        let beta: Float = mode & 3 == 2 ? 0.866 : alpha
        let delta: Float = mode & 3 == 2 ? 0.866 : 0.707
        let w = state.weight
        var channels: [Role: [Float]] = [:]
        var next = 0
        var previous = Shape(0,0,0)
        for (index, group) in groups.enumerated() {
            let (shape, roles, layer) = group
            for role in roles {
                guard next < planes.count else { throw IAMFError("Short channel group") }
                let gain = layer.flags & (Self.masks[role] ?? 0) != 0 ? pow(10, Float(layer.gain) / 5120) : 1
                channels[role] = gain == 1 ? planes[next] : planes[next].map { $0 * gain }
                next += 1
            }
            if index > 0 {
                func combine(_ left: Role, _ right: Role, _ a: Float, _ b: Float) throws -> [Float] {
                    guard let l = channels[left], let r = channels[right] else { throw IAMFError("Missing demix channel") }
                    return zip(l, r).map { $0 * a + $1 * b }
                }
                let old = previous.bed, new = shape.bed
                if old == 1 && new >= 2 { channels[.r2] = try combine(.mono, .l2, 2, -1) }
                if old < 3 && new >= 3 {
                    channels[.l3] = try combine(.l2, .center, 1, -0.707)
                    channels[.r3] = try combine(.r2, .center, 1, -0.707)
                }
                if old < 5 && new >= 5 {
                    channels[.ls] = try combine(.l3, .l, 1 / delta, -1 / delta)
                    channels[.rs] = try combine(.r3, .r, 1 / delta, -1 / delta)
                    if old == 3 {
                        channels[.tf2L] = try combine(.tf3L, .ls, 1, -w * delta)
                        channels[.tf2R] = try combine(.tf3R, .rs, 1, -w * delta)
                    }
                }
                if old < 7 && new == 7 {
                    channels[.backL] = try combine(.ls, .sideL, 1 / beta, -alpha / beta)
                    channels[.backR] = try combine(.rs, .sideR, 1 / beta, -alpha / beta)
                }
                if previous.top == 2 && shape.top == 4 {
                    channels[.rearL] = try combine(.tf2L, .topL, 1 / delta, -1 / delta)
                    channels[.rearR] = try combine(.tf2R, .topR, 1 / delta, -1 / delta)
                }
                if layer.recon {
                    for bit in 0..<12 {
                        let key = index * 12 + bit
                        guard let (prior, current) = state.recon[key] else { continue }
                        var role = Self.reconRoles[bit]
                        if bit == 2 && new == 2 { role = .r2 }
                        if bit == 2 && new == 3 { role = .r3 }
                        if bit == 0 && new == 3 { role = .l3 }
                        if bit == 5 && shape.top == 2 { role = .tf2L }
                        if bit == 6 && shape.top == 2 { role = .tf2R }
                        guard var values = channels[role] else { throw IAMFError("Reconstruction gain channel") }
                        for i in values.indices {
                            let angle = Float.pi * 2 / Float(2 * overlap - 1)
                            let factor = i >= overlap ? current :
                                prior * (0.5 - 0.5 * cos(angle * Float(i + overlap))) +
                                current * (0.5 - 0.5 * cos(angle * Float(i)))
                            values[i] *= factor
                        }
                        channels[role] = values
                    }
                }
            }
            previous = shape
        }
        return try previous.result.map {
            if let plane = channels[$0] { return plane }
            guard expanded else { throw IAMFError("Incomplete speaker layout") }
            return [Float](repeating: 0, count: samples)
        }
    }
}
