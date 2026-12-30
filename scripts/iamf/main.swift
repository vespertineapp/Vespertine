// SPDX-License-Identifier: GPL-3.0-or-later
// Offline checks compiled with the IAMF sources. No player or audio device is opened.
import Foundation

struct CheckFailure: Error { let reason: String }
func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw CheckFailure(reason: message) }
}

func smoke(_ root: URL) throws {
    func input(_ name: String) throws -> Data {
        try boundedInput(root.appendingPathComponent(name), limit: 64 << 20)
    }
    var accepted: [String] = []
    for id in ["000000_3", "000007", "000014", "000016", "000022", "000025", "000027", "000028", "000040",
               "000063", "000084", "000085", "000091", "000124", "000125", "000127", "000128", "000709"] {
        let data = try input("test_\(id).iamf")
        if (try? IAMFProgram(data)) != nil { accepted.append(id) }
    }
    try check(accepted.isEmpty, "Invalid streams accepted: \(accepted)")
    for id in ["000800", "000801", "000810", "000900", "000915", "000922"] {
        let objects = try IAMFProgram(input("test_\(id).iamf"))
        for system in [0, 1, 3, 8, 9, 13] {
            let player = try IAMFRenderer(objects, output: system)
            let group = try player.read(4096)
            try check(group.count == IAMFMatrices.channels[system] && group.allSatisfy { $0.allSatisfy(\.isFinite) },
                      "Object rendering \(id)")
            try player.seek(138)
            try check(try player.read(129) == group.map { Array($0[138..<267]) }, "Object seek \(id)")
        }
    }
    let movie = try input("test_000002_s.mp4")
    let fragmented = try input("test_000002_f.mp4")
    for file in [movie, fragmented] {
        for missing in [1, 9, 257, file.count / 2] {
            try check((try? IAMFProgram(file.dropLast(missing))) == nil, "Truncated movie")
        }
        var bad = file
        bad.replaceSubrange(0..<16, with: [0,0,0,1,109,111,111,118] + Array(repeating: UInt8.max, count: 8))
        try check((try? IAMFProgram(bad)) == nil, "Overflowing MP4 box")
    }
    // A damaged track or disc number item loses that tag, never the file.
    for (suffix, original) in [("_s.mp4", movie), ("_f.mp4", fragmented)] {
        func word(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) } }
        func box(_ name: String, _ payload: [UInt8]) -> [UInt8] { word(payload.count + 8) + Array(name.utf8) + payload }
        let items = box("trkn", box("data", word(0) + word(0) + [0, 0])) + box("disk", box("data", word(0) + word(0) + [0]))
        let user = box("udta", box("meta", word(0) + box("ilst", items)))
        var data = original
        guard let header = data.range(of: Data("moov".utf8))?.lowerBound else { throw CheckFailure(reason: "moov") }
        let start = header - 4
        let length = data[start..<header].reduce(0) { $0 << 8 | Int($1) }
        data.replaceSubrange(start..<header, with: word(length + user.count))
        data.insert(contentsOf: user, at: start + length)
        let tagged = try IAMFProgram(data)
        try check(tagged.frames == 8000 && tagged.tags["track"] == nil, "Short track number tag refused the file \(suffix)")
    }
    for id in ["000026", "000119", "000120", "000122", "000129", "000130"] {
        let valid = try IAMFProgram(input("test_\(id).iamf"))
        try check(try IAMFRenderer(valid, output: 0).mix.id == 42, "Presentation fallback \(id)")
        try check((try? IAMFRenderer(valid, output: 0, mixID: 68)) == nil, "Excluded presentation \(id)")
    }
    var invalidTiming = [String]()
    for (file, atom, offset) in [(movie, "stts", 16), (fragmented, "trun", 16), (fragmented, "tfdt", 8)] {
        guard let box = file.range(of: Data(atom.utf8)) else { throw CheckFailure(reason: atom) }
        var bad = file
        bad[box.lowerBound + offset + 3] ^= 1
        if (try? IAMFProgram(bad)) != nil { invalidTiming.append(atom) }
    }
    try check(invalidTiming.isEmpty, "Mismatched sample durations accepted: \(invalidTiming)")
    // Random damage anywhere in a movie: refused or played, never a crash.
    for original in [movie, fragmented] {
        var state: UInt64 = 7
        for _ in 0..<1024 {
            var bad = original
            for _ in 0...(Int(state >> 60) & 3) {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                bad[Int((state >> 33) % UInt64(bad.count))] = UInt8(truncatingIfNeeded: state >> 17)
            }
            if let parsed = try? IAMFProgram(bad), let player = try? IAMFRenderer(parsed, output: 0) {
                _ = try? player.read(513)
                _ = try? player.seek(parsed.frames / 2)
            }
        }
    }
    for id in ["000013", "000017", "000023"] {
        let source = try IAMFProgram(input("test_\(id).iamf"))
        for suffix in ["_s.mp4", "_f.mp4"] {
            let wrapped = try IAMFProgram(input("test_\(id)" + suffix))
            try check(source.frames == wrapped.frames, "Initial timestamp or fully trimmed frame \(id)")
        }
    }
    let raw = try input("test_000002.iamf")
    let program = try IAMFProgram(raw)
    try check(program.rate == 16000 && program.frames == 8000, "duration")
    try check(program.mixes.first?.id == 42 && program.mixes.first?.submixes.first?.layouts.first?.integrated == -13733, "loudness")
    for ext in ["_f.mp4", "_s.mp4"] {
        let wrapped = try IAMFProgram(input("test_000002" + ext))
        try check(try wrapped.stream.read(0..<wrapped.stream.count) == raw && wrapped.frames == program.frames, ext)
    }
    let player = try IAMFRenderer(program, output: 0)
    let samples = try player.read(9000)
    try check(samples.count == 2 && samples[0].count == 8000 && samples[0][0] == -100.0/32768, "samples")
    for offset in [7631, 0, 8000, 257, 7999] {
        try player.seek(offset)
        try check(try player.read(413) == samples.map { Array($0.dropFirst(offset).prefix(413)) }, "seek \(offset)")
    }
    for ext in ["_f.mp4", "_s.mp4"] {
        let wrapped = try IAMFProgram(input("test_000002" + ext))
        try check(try IAMFRenderer(wrapped, output: 0).read(9000) == samples, ext)
    }
    for length in Array(0...139) + [raw.count - 1] {
        try check((try? IAMFProgram(raw.prefix(length))) == nil, "truncation \(length)")
    }
    var corrupt = raw
    corrupt.replaceSubrange(1...8, with: repeatElement(UInt8.max, count: 8))
    try check((try? IAMFProgram(corrupt)) == nil, "overflow")
    var seed: UInt64 = 302
    for count in 1...512 {
        let data = Data((0..<count).map { _ in
            seed = seed &* 6364136223846793005 &+ 1
            return UInt8(truncatingIfNeeded: seed >> 32)
        })
        try check((try? IAMFProgram(data)) == nil, "random \(count)")
        var mutation = raw
        mutation[count % 140] ^= data[0]
        if let parsed = try? IAMFProgram(mutation) {
            _ = try? IAMFRenderer(parsed, output: 0).read(513)
        }
    }
    print("PASS raw, flat and fragmented MP4, samples, duration, loudness, seeks, truncation, overflow, random and mutated inputs")
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
do {
    if CommandLine.arguments.count > 3 && CommandLine.arguments[2] == "gigabyte" { try gigabyte(URL(fileURLWithPath: CommandLine.arguments[3])) }
    else if CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "long" { try long(directory) }
    else if CommandLine.arguments.count > 2 { try references(directory, filter: CommandLine.arguments[2]) }
    else { try smoke(directory) }
}
catch { print("FAIL", error); exit(1) }
