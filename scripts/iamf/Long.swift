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

private func footprint() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Int(info.phys_footprint) : -1
}

/// Over 1 GB of 24-bit third-order ambisonics (16 LPCM substreams, 48 kHz) written
/// to `directory`, indexed, seeked and played through to 7.1.4, then deleted.
func gigabyte(_ directory: URL) throws {
    let url = directory.appendingPathComponent("generated-third-order.iamf")
    defer { try? FileManager.default.removeItem(at: url) }
    let units = 23_500, samples = 960, channels = 16
    var head = obu(248, Array("iamf".utf8) + [0, 0])
    head += obu(0, [1] + Array("ipcm".utf8) + leb(samples) + [0, 0, 1, 24, 0, 0, 187, 128])
    head += obu(8, [2, 1 << 5, 1, UInt8(channels)] + (0..<channels).map(UInt8.init) + [0, 0, UInt8(channels), UInt8(channels)] + (0..<channels).map(UInt8.init))
    let gain: [UInt8] = [5, 128, 247, 2, 128, 0, 0]
    head += obu(16, [3, 0, 1, 1, 2, 0, 0] + gain + gain + [1, 164, 0, 0, 0, 0, 0])
    FileManager.default.createFile(atPath: url.path, contents: Data(head))
    let writer = try FileHandle(forWritingTo: url)
    try writer.seekToEnd()
    var chunk = [UInt8](), payload = [UInt8](repeating: 0, count: samples * 3)
    for unit in 0..<units {
        for c in 0..<channels {
            for i in 0..<samples {
                let v = ((unit * 7 + c * 131 + i) % 8192 - 4096) * (c + 1) * 64
                payload[3 * i] = UInt8(truncatingIfNeeded: v)
                payload[3 * i + 1] = UInt8(truncatingIfNeeded: v >> 8)
                payload[3 * i + 2] = UInt8(truncatingIfNeeded: v >> 16)
            }
            chunk += obu(UInt8((6 + c) << 3), payload)
        }
        if chunk.count > 4 << 20 || unit == units - 1 { try writer.write(contentsOf: chunk); chunk.removeAll(keepingCapacity: true) }
    }
    try writer.close()
    let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
    try check(size >= 1_000_000_000, "Generated size")
    let before = footprint()
    var clock = Date()
    let program = try IAMFProgram(IAMFHandleBytes(url))
    let player = try IAMFRenderer(program, output: 9)
    let opening = Date().timeIntervalSince(clock)
    let opened = footprint()
    try check(program.frames == units * samples, "Length")
    let targets = [program.frames * 9 / 10, program.frames / 10, program.frames / 2 + 333]
    var seeks = [Double](), jumped = [[[Float]]]()
    for target in targets {
        clock = Date()
        try player.seek(target)
        seeks.append(Date().timeIntervalSince(clock))
        jumped.append(try player.read(4096))
    }
    try player.seek(0)
    clock = Date()
    var peak = footprint()
    var continuous = [Int: [[Float]]]()
    while player.position < program.frames {
        let start = player.position
        let block = try player.read(4096)
        for (k, target) in targets.enumerated() where target >= start && target < start + block[0].count {
            continuous[k] = block.map { Array($0[(target - start)...]) }
        }
        if start % (4096 * 256) == 0 { peak = max(peak, footprint()) }
    }
    let playing = Date().timeIntervalSince(clock)
    for (k, window) in jumped.enumerated() {
        guard let reference = continuous[k] else { throw CheckFailure(reason: "window") }
        let n = min(reference[0].count, window[0].count)
        try check(window.map { Array($0.prefix(n)) } == reference.map { Array($0.prefix(n)) }, "Seek \(k) differs from playing through")
    }
    let mib = { (bytes: Int) in String(format: "%.1f MiB", Double(bytes) / 1_048_576) }
    let seconds = Double(program.frames) / 48000
    print("Generated \(size) bytes, \(units) units, \(String(format: "%.1f", seconds)) s of 24-bit third-order ambisonics")
    print("Open and index \(String(format: "%.3f", opening)) s. Footprint before \(mib(before)), after open \(mib(opened)), peak while playing \(mib(peak))")
    print("Seeks to 90%, 10%, 50%: \(seeks.map { String(format: "%.4f s", $0) }.joined(separator: ", ")), each identical to playing through")
    print("Play-through to 7.1.4 \(String(format: "%.2f", playing)) s, \(String(format: "%.1f", seconds / playing))x real time")
    try check(opened - before < 64 << 20 && peak - before < 128 << 20, "Memory grows with the file")
    print("PASS gigabyte")
}
