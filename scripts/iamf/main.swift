// SPDX-License-Identifier: GPL-3.0-or-later
// Offline checks compiled with the IAMF sources. No player or audio device is opened.
import Foundation

struct CheckFailure: Error { let reason: String }
func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw CheckFailure(reason: message) }
}

func smoke(_ root: URL) throws {
    func input(_ name: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(name))
    }
    let raw = try input("test_000002.iamf")
    let program = try IAMFProgram(raw)
    try check(program.rate == 16000 && program.frames == 8000, "duration")
    try check(program.mixes.first?.id == 42 && program.mixes.first?.submixes.first?.layouts.first?.integrated == -13733, "loudness")
    for ext in ["_f.mp4", "_s.mp4"] {
        let wrapped = try IAMFProgram(input("test_000002" + ext))
        try check(wrapped.data == raw && wrapped.frames == program.frames, ext)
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
        _ = try? IAMFProgram(mutation)
    }
    print("PASS raw, flat and fragmented MP4, duration, loudness, truncation, overflow, random and mutated inputs")
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
do { try smoke(directory) }
catch { print("FAIL", error); exit(1) }
