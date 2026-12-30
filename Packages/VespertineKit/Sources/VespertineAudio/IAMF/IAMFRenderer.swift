// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A decoder-thread object. Only completed PCM buffers reach the render ring.
final class IAMFRenderer {
    let program: IAMFProgram
    let output: Int
    let mix: IAMFMix
    let channels: Int
    private(set) var position = 0
    private var next = 0
    private var pending = [[Float]]()
    private var offset = 0
    private var packets = [Int: IAMFPackets]()
    private var speakers = [Int: IAMFChannels]()
    private var matrices = [Int: [[Float]]]()
    private var stateful = false
    private var endpoints = [Int: [[Float]]]()
    private var previous = [Int: [[Float]]]()

    /// Prefer a declared layout match, breaking ties in author order. Explicit
    /// selections are strict, so a missing mix never silently changes language.
    init(_ program: IAMFProgram, output: Int, mixID: Int? = nil, submixIndex: Int? = nil) throws {
        self.program = program
        self.output = output
        try requireIAMF(IAMFMatrices.channels.indices.contains(output) && IAMFMatrices.channels[output] > 0, "Unsupported output layout")
        channels = IAMFMatrices.channels[output]
        let possible = program.mixes.filter { mixID == nil || $0.id == mixID }
        guard let chosen = possible.first(where: { $0.submixes.contains { $0.layouts.contains { $0.system == output } } }) ?? possible.first else {
            throw IAMFError("No matching presentation")
        }
        mix = chosen
        let index = submixIndex ?? chosen.submixes.firstIndex(where: { $0.layouts.contains { $0.system == output } }) ?? 0
        try requireIAMF(chosen.submixes.indices.contains(index), "Unknown submix")
        try reset()
    }

    private func reset() throws {
        packets.removeAll()
        speakers.removeAll()
        endpoints.removeAll()
        previous.removeAll()
        for track in mix.submixes.flatMap(\.elements) {
            guard let element = program.elements[track.id], let codec = program.codecs[element.codec] else {
                throw IAMFError("Missing element or codec")
            }
            stateful = stateful || codec.name != "LPCM" || element.layers.count > 1 || element.demix != nil
            for (i, id) in element.ids.enumerated() {
                packets[id] = try IAMFPackets(codec, channels: element.widths[i])
            }
            if element.objects > 0 {
                guard let positions = mix.positions[track.id], positions.count == element.objects else {
                    throw IAMFError("Missing object positions")
                }
                stateful = true
                matrices[track.id] = try positions.map { try $0.gains(output) }
            } else if let count = element.scene.first?.count {
                guard let order = [1, 4, 9, 16, 25].firstIndex(of: count) else { throw IAMFError("Ambisonics order") }
                let matrix = try IAMFMatrices.matrix(from: 16 + order, to: output)
                matrices[track.id] = try element.scene.map { row in
                    try Self.transform(row.map { [$0] }, with: matrix, frames: 1).map { $0[0] }
                }
            } else {
                let bed = try IAMFChannels(element.layers, target: output)
                speakers[track.id] = bed
                matrices[track.id] = try IAMFMatrices.matrix(from: bed.system, to: output)
            }
        }
        position = 0
        pending = []
        offset = 0
        next = 0
    }

    /// Multiply planar samples (or the rows of a projection) by a gain matrix.
    private static func transform(_ planes: [[Float]], with matrix: [[Float]], frames: Int) throws -> [[Float]] {
        guard planes.count == matrix.count, let width = matrix.first?.count else { throw IAMFError("Matrix dimensions") }
        var result = Array(repeating: [Float](repeating: 0, count: frames), count: width)
        for (i, row) in matrix.enumerated() {
            try requireIAMF(row.count == width && planes[i].count == frames, "Matrix row length")
            for (j, gain) in row.enumerated() where gain != 0 {
                let source = planes[i]
                for k in 0..<frames { result[j][k] += source[k] * gain }
            }
        }
        return result
    }

    /// The speaker renderer samples the position at the start of each frame.
    /// For inter-linear motion that point is the previous endpoint. Interpolate
    /// the speaker gains over the frame, including a return to defaults in gaps.
    private func objects(_ id: Int, parameter: Int, unit: IAMFUnit, input: [[Float]],
                         defaults: [[Float]], frames: Int) throws -> [[Float]] {
        let segment = unit.params[parameter]?.first
        let end = try segment?.positions.map { try $0.gains(output) } ?? defaults
        let target = segment?.interpolate == true ? endpoints[id] ?? defaults : end
        let begin = previous[id] ?? target
        endpoints[id] = end
        previous[id] = target
        try requireIAMF(begin.count == input.count && target.count == input.count && end.count == input.count,
                        "Object channels differ from positions")
        if begin == target { return try Self.transform(input, with: target, frames: frames) }
        var result = Array(repeating: [Float](repeating: 0, count: frames), count: channels)
        for i in input.indices {
            for j in 0..<channels {
                let first = begin[i][j], last = target[i][j]
                for k in 0..<frames {
                    let t = Float(k) / Float(frames)
                    result[j][k] += input[i][k] * (first * (1 - t) + last * t)
                }
            }
        }
        return result
    }

    private func render(_ unit: IAMFUnit) throws -> [[Float]] {
        let n = program.samples
        let coded = try program.packets(unit)
        var result = Array(repeating: [Float](repeating: 0, count: n), count: channels)
        for submix in mix.submixes {
            var part = Array(repeating: [Float](repeating: 0, count: n), count: channels)
            for track in submix.elements {
                guard let element = program.elements[track.id], var matrix = matrices[track.id] else { throw IAMFError("Missing element") }
                var decoded = [[Float]]()
                for id in element.ids {
                    guard let bytes = coded[id], let decoder = packets[id] else { throw IAMFError("Missing audio packet") }
                    decoded += try decoder.decode(bytes)
                }
                if speakers[track.id] != nil {
                    let overlap = program.codecs[element.codec]?.name == "AAC" ? 64 : 60
                    decoded = try speakers[track.id]!.render(decoded, element: element, unit: unit, samples: n, overlap: overlap)
                }
                if element.demix != nil, let bed = speakers[track.id] {
                    matrix = bed.reduction(to: output, fallback: matrix)
                }
                let spatial: [[Float]]
                if let parameter = mix.positionIDs[track.id] {
                    spatial = try objects(track.id, parameter: parameter, unit: unit, input: decoded, defaults: matrix, frames: n)
                } else {
                    spatial = try Self.transform(decoded, with: matrix, frames: n)
                }
                let gain = track.gain.values(unit, count: n)
                for c in part.indices {
                    for i in 0..<n { part[c][i] += spatial[c][i] * gain[i] }
                }
            }
            let gain = submix.output.values(unit, count: n)
            for c in part.indices {
                for i in 0..<n {
                    let value = part[c][i] * gain[i]
                    guard value.isFinite else { throw IAMFError("Non-finite output") }
                    result[c][i] += value
                }
            }
        }
        for c in result.indices {
            for i in 0..<n { result[c][i] = max(-1, min(1, result[c][i])) }
        }
        return result
    }

    func seek(_ frame: Int) throws {
        try requireIAMF((0...program.frames).contains(frame), "Seek outside track")
        if frame == position { return }
        if stateful {
            // Preserve codec overlap, prediction and reconstruction history exactly.
            // Short preroll is not sample-equivalent to continuous decoding.
            if frame < position { try reset() }
        } else {
            var lo = 0, hi = program.units.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if program.units[mid].start <= frame { lo = mid + 1 } else { hi = mid }
            }
            next = max(0, lo - 1)
            pending = []
            position = program.units[next].start
        }
        while position < frame { _ = try read(min(8192, frame - position)) }
    }

    func read(_ requested: Int) throws -> [[Float]] {
        try requireIAMF((0...65536).contains(requested), "PCM read size")
        var count = min(requested, program.frames - position)
        var output = Array(repeating: [Float](), count: channels)
        for c in output.indices { output[c].reserveCapacity(count) }
        while count > 0 {
            if pending.isEmpty {
                guard next < program.units.count else { throw IAMFError("Unexpected end of audio") }
                let unit = program.units[next]
                pending = try render(unit)
                offset = unit.trim
                next += 1
            }
            let remaining = program.samples - program.units[next - 1].tail - offset
            let take = min(remaining, count)
            for c in output.indices { output[c] += pending[c][offset..<(offset + take)] }
            offset += take
            count -= take
            position += take
            if take == remaining { pending = [] }
        }
        return output
    }
}
