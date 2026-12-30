// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A decoder-thread object. Only completed PCM buffers reach the render ring.
final class IAMFRenderer {
    /// Parameter history that a seek restores without decoding audio.
    private struct State {
        var speakers = [Int: IAMFChannels]()
        var endpoints = [Int: [[Float]]]()
        var previous = [Int: [[Float]]]()
    }
    static let checkpointSpacing = 256
    let program: IAMFProgram
    let output: Int
    let mix: IAMFMix
    let channels: Int
    /// Frames decoded before a seek target, from the codecs' roll distances.
    let roll: Int
    /// Units decoded and discarded before a checkpoint seek target. At least `roll`.
    var preroll: Int
    /// Lossy streams replay up to this many units to keep a seek identical to
    /// playing through. Longer seeks decode `roll` units before the target.
    var replayLimit: Int
    private(set) var position = 0
    /// Units decoded since opening, including any seek preroll.
    private(set) var decodedUnits = 0
    private var next = 0
    private var pending = [[Float]]()
    private var offset = 0
    private var packets = [Int: IAMFPackets]()
    private var matrices = [Int: [[Float]]]()
    private var state = State()
    private var initial = State()
    private var checkpoints = [Int: State]()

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
        var roll = 0
        for track in chosen.submixes.flatMap(\.elements) {
            guard let element = program.elements[track.id], let codec = program.codecs[element.codec] else {
                throw IAMFError("Missing element or codec")
            }
            roll = max(roll, codec.preroll)
            if element.objects > 0 {
                guard let positions = chosen.positions[track.id], positions.count == element.objects else {
                    throw IAMFError("Missing object positions")
                }
                matrices[track.id] = try positions.map { try $0.gains(output) }
            } else if let count = element.scene.first?.count {
                guard let order = [1, 4, 9, 16, 25].firstIndex(of: count) else { throw IAMFError("Ambisonics order") }
                let matrix = try IAMFMatrices.matrix(from: 16 + order, to: output)
                matrices[track.id] = try element.scene.map { row in
                    try Self.transform(row.map { [$0] }, with: matrix, frames: 1).map { $0[0] }
                }
            } else {
                let bed = try IAMFChannels(element.layers, target: output)
                initial.speakers[track.id] = bed
                matrices[track.id] = try IAMFMatrices.matrix(from: bed.system, to: output)
            }
        }
        self.roll = roll
        // The roll distance is the minimum. Opus and AAC drift less after half a second
        // (measured on the conformance streams; see docs/IAMF.md).
        preroll = roll == 0 ? 0 : max(roll, (program.rate / 2 + program.samples - 1) / max(1, program.samples))
        replayLimit = max(1, program.rate * 30 / max(1, program.samples))
        try reset()
    }

    private func reset() throws {
        try makeDecoders()
        state = initial
        position = 0
        pending = []
        offset = 0
        next = 0
    }

    /// Fresh codec state. Nothing else is carried by the packet decoders.
    private func makeDecoders() throws {
        packets.removeAll()
        for track in mix.submixes.flatMap(\.elements) {
            guard let element = program.elements[track.id], let codec = program.codecs[element.codec] else {
                throw IAMFError("Missing element or codec")
            }
            for (i, id) in element.ids.enumerated() {
                packets[id] = try IAMFPackets(codec, channels: element.widths[i])
            }
        }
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
    private func objectGains(_ id: Int, parameter: Int, unit: IAMFUnit, defaults: [[Float]]) throws
        -> (begin: [[Float]], target: [[Float]], end: [[Float]]) {
        let segment = unit.params[parameter]?.first
        let end = try segment?.positions.map { try $0.gains(output) } ?? defaults
        let target = segment?.interpolate == true ? state.endpoints[id] ?? defaults : end
        let begin = state.previous[id] ?? target
        state.endpoints[id] = end
        state.previous[id] = target
        return (begin, target, end)
    }

    private func objects(_ id: Int, parameter: Int, unit: IAMFUnit, input: [[Float]],
                         defaults: [[Float]], frames: Int) throws -> [[Float]] {
        let (begin, target, end) = try objectGains(id, parameter: parameter, unit: unit, defaults: defaults)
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

    /// Advance the parameter history over one unit without decoding audio.
    private func advanceParameters(_ unit: IAMFUnit) throws {
        for track in mix.submixes.flatMap(\.elements) {
            guard let element = program.elements[track.id], let matrix = matrices[track.id] else { throw IAMFError("Missing element") }
            if state.speakers[track.id] != nil { _ = state.speakers[track.id]!.advance(element: element, unit: unit) }
            if let parameter = mix.positionIDs[track.id] {
                _ = try objectGains(track.id, parameter: parameter, unit: unit, defaults: matrix)
            }
        }
    }

    private func render(_ unit: IAMFUnit) throws -> [[Float]] {
        decodedUnits += 1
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
                if state.speakers[track.id] != nil {
                    let overlap = program.codecs[element.codec]?.name == "AAC" ? 64 : 60
                    decoded = try state.speakers[track.id]!.render(decoded, element: element, unit: unit, samples: n, overlap: overlap)
                }
                if element.demix != nil, let bed = state.speakers[track.id] {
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

    /// The last unit whose output starts at or before `frame`.
    private func unit(containing frame: Int) -> Int {
        var lo = 0, hi = program.units.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if program.units[mid].start <= frame { lo = mid + 1 } else { hi = mid }
        }
        return max(0, lo - 1)
    }

    private func checkpoint() {
        if next % Self.checkpointSpacing == 0 && checkpoints[next] == nil { checkpoints[next] = state }
    }

    /// Decode from `target - preroll` with fresh codecs and the parameter history
    /// restored from the nearest checkpoint. With no roll (LPCM, FLAC) this is
    /// the same output as playing through. Opus and AAC converge over the preroll.
    private func jump(to target: Int) throws {
        let first = max(0, target - max(roll, preroll))
        var base = first - first % Self.checkpointSpacing
        while base > 0 && checkpoints[base] == nil { base -= Self.checkpointSpacing }
        state = checkpoints[base] ?? initial
        next = base
        while next < first {
            checkpoint()
            try advanceParameters(program.units[next])
            next += 1
        }
        try makeDecoders()
        while next < target {
            checkpoint()
            _ = try render(program.units[next])
            next += 1
        }
        pending = []
        offset = 0
        position = program.units[target].start
    }

    func seek(_ frame: Int) throws {
        try requireIAMF((0...program.frames).contains(frame), "Seek outside track")
        if frame == position { return }
        do {
            let target = unit(containing: frame)
            let ahead = target - next
            if frame > position && ahead <= max(roll, preroll) {
                // Continuing is the cheapest exact path.
            } else if roll == 0 {
                try jump(to: target)
            } else if frame > position && ahead <= replayLimit {
                // Short forward seek in a lossy stream: keep it identical to playing through.
            } else if target <= replayLimit {
                try reset()
            } else {
                try jump(to: target)
            }
            while position < frame { _ = try read(min(8192, frame - position)) }
        } catch {
            // A cancelled or failed seek leaves a consistent decoder at the start.
            try? reset()
            throw error
        }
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
                checkpoint()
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
