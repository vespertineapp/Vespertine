// SPDX-License-Identifier: GPL-3.0-or-later
// Long-stream checks built from small inputs in memory: size limits and seek cost.
import Foundation

private func leb(_ value: Int) -> [UInt8] {
    var v = value, out = [UInt8]()
    repeat {
        out.append(UInt8(v & 127) | (v >= 128 ? 128 : 0))
        v >>= 7
    } while v > 0
    return out
}

private func obu(_ header: UInt8, _ payload: [UInt8]) -> [UInt8] { [header] + leb(payload.count) + payload }

/// Whole temporal units of a raw stream without delimiters: a unit ends before a
/// parameter block that follows audio, or before a repeated substream.
private func units(_ data: [UInt8]) throws -> (prefix: [UInt8], units: [[UInt8]]) {
    var i = 0, prefixEnd = -1
    var result = [[UInt8]](), current = [UInt8](), seen = Set<Int>(), audio = false
    func read(_ at: inout Int) throws -> Int {
        var value = 0
        for k in 0..<8 {
            let b = Int(data[at]); at += 1
            value |= (b & 127) << (7 * k)
            if b < 128 { return value }
        }
        throw CheckFailure(reason: "leb")
    }
    while i < data.count {
        let start = i, header = Int(data[i]), kind = header >> 3
        i += 1
        let size = try read(&i)
        let payload = i
        i += size
        if prefixEnd < 0 && [31, 0, 1, 2].contains(kind) { continue }
        if prefixEnd < 0 { prefixEnd = start }
        var id = -1
        if (5...23).contains(kind) {
            var p = payload
            if header & 2 != 0 { _ = try read(&p); _ = try read(&p) }
            if header & 1 != 0 { p += try read(&p) }
            id = kind == 5 ? try read(&p) : kind - 6
        }
        if (id < 0 && audio) || (id >= 0 && seen.contains(id)) {
            result.append(current)
            current = []; seen = []; audio = false
        }
        if id >= 0 { seen.insert(id); audio = true }
        current += data[start..<i]
    }
    result.append(current)
    return (Array(data[0..<prefixEnd]), result)
}

func long(_ root: URL) throws {
    // 1. More than 256 MiB of 16-bit stereo LPCM, 8,192-sample frames. Each
    //    frame carries its own index so a seek proves which frame it read.
    var big = obu(248, Array("iamf".utf8) + [0, 0])
    big += obu(0, [1] + Array("ipcm".utf8) + leb(8192) + [0, 0, 1, 16, 0, 0, 187, 128])
    big += obu(8, [2, 0, 1, 1, 0, 0, 32, 16, 1, 1])
    let gain: [UInt8] = [5, 128, 247, 2, 128, 0, 0]
    big += obu(16, [3, 0, 1, 1, 2, 0, 0] + gain + gain + [1, 128, 0, 0, 0, 0, 0])
    let count = 9_600
    var data = Data(big)
    data.reserveCapacity(big.count + count * 32_780)
    var frame = [UInt8](repeating: 0, count: 8192 * 4)
    for unit in 0..<count {
        for i in 0..<8192 { frame[4 * i] = UInt8(unit & 255); frame[4 * i + 1] = UInt8(unit >> 8) }
        data.append(contentsOf: obu(48, frame))
    }
    try check(data.count > 256 << 20, "Generated size")
    let started = Date()
    let program = try IAMFProgram(data)
    let indexed = Date().timeIntervalSince(started)
    try check(program.frames == count * 8192, "Large stream length")
    let player = try IAMFRenderer(program, output: 0)
    for target in [9_000, 77, 9_599, 4_000] {
        try player.seek(target * 8192 + 100)
        let samples = try player.read(16)
        try check(samples[0] == Array(repeating: Float(target) / 32768, count: 16), "Large stream seek \(target)")
    }
    print("PASS \(data.count) bytes LPCM indexed in \(String(format: "%.3f", indexed)) s, four exact seeks")

    // 2. A stateful stream (LPCM with demixing and reconstruction gain) made four
    //    minutes long. A seek near the end must not replay everything before it.
    let source = try boundedInput(root.appendingPathComponent("test_000036.iamf"), limit: 64 << 20)
    let split = try units(Array(source))
    var repeated = split.prefix
    for _ in 0..<48 { for unit in split.units.dropFirst().dropLast() { repeated += unit } }
    let stateful = try IAMFProgram(Data(repeated))
    let rate = stateful.rate
    let near = stateful.frames - rate
    let continuous = try IAMFRenderer(stateful, output: 9)
    var reference = [[Float]]()
    while continuous.position < stateful.frames {
        let start = continuous.position
        let block = try continuous.read(8192)
        if (start..<(start + block[0].count)).contains(near) {
            reference = block.map { Array($0.dropFirst(near - start).prefix(512)) }
        }
    }
    let seeker = try IAMFRenderer(stateful, output: 9)
    var clock = Date()
    try seeker.seek(near)
    let forward = Date().timeIntervalSince(clock)
    let first = try seeker.read(reference[0].count)
    try check(first.map { Array($0.prefix(reference[0].count)) } == reference, "Long forward seek output")
    clock = Date()
    try seeker.seek(near - 30 * rate)
    try seeker.seek(near)
    let back = Date().timeIntervalSince(clock)
    try check(try seeker.read(reference[0].count) == reference, "Long backward seek output")
    let minutes = Double(stateful.frames) / Double(rate) / 60
    print(String(format: "Stateful %.1f min: forward seek %.3f s, back and forth %.3f s", minutes, forward, back))
    try check(forward < 0.25 && back < 0.25, "Seek in a long stateful stream replays from the start")
    print("PASS long stateful seek")
}
