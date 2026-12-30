// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

func boundedInput(_ url: URL, limit: Int) throws -> Data {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let length = try file.seekToEnd()
    try check(length > 0 && length <= limit, "Input size")
    try file.seek(toOffset: 0)
    let data = try file.read(upToCount: Int(length)) ?? Data()
    try check(data.count == length, "Incomplete read")
    return data
}

/// File bytes for the harness, read on demand like the player's.
final class IAMFHandleBytes: IAMFBytes {
    private let file: FileHandle
    let count: Int
    init(_ url: URL) throws {
        file = try FileHandle(forReadingFrom: url)
        count = Int(try file.seekToEnd())
    }
    deinit { try? file.close() }
    func read(_ range: Range<Int>) throws -> Data {
        try autoreleasepool {
            try file.seek(toOffset: UInt64(range.lowerBound))
            let data = Data(try file.read(upToCount: range.count) ?? Data())
            try check(data.count == range.count, "Short read")
            return data
        }
    }
}

/// The supplied references are canonical PCM WAV files. Match the suite's
/// per-channel peak, including the left-aligned 24-bit values read by scipy.
private func compare(_ player: IAMFRenderer, _ url: URL) throws -> (Double, Double, String) {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var header = try file.read(upToCount: 44) ?? Data()
    try check(header.count == 44, "WAV header")
    func little(_ i: Int, _ n: Int) -> Int { header[i..<(i+n)].reversed().reduce(0) { $0 << 8 | Int($1) } }
    if little(20, 2) == 65534 {
        header.append(try file.read(upToCount: 36) ?? Data())
        try check(header.count == 80 && little(44, 2) == 1, "WAV subtype")
    }
    try check(header.count >= 44 && String(decoding: header.suffix(8).prefix(4), as: UTF8.self) == "data", "WAV data")
    let width = little(34, 2) / 8, channels = little(22, 2)
    try check((2...4).contains(width) && [1, 65534].contains(little(20, 2)) && channels == player.channels, "PCM layout")
    let frames = player.program.frames
    try check(little(24, 4) == player.program.rate && little(header.count - 4, 4) == frames * channels * width, "Rate or frame count \(frames)")
    let scale = 1 << (width * 8 - 1)
    var errors = [Double](repeating: 0, count: channels)
    var probe = [[Float]]()
    let middle = frames / 2
    while player.position < frames {
        let start = player.position
        let output = try player.read(4096)
        let count = output[0].count
        if (start..<(start + count)).contains(middle) {
            probe = output.map { Array($0.dropFirst(middle - start).prefix(271)) }
        }
        let expected = count * width * channels
        let block = try file.read(upToCount: expected) ?? Data()
        try check(block.count == expected, "Short WAV")
        block.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for c in 0..<channels {
                for i in 0..<count {
                    let at = (i * channels + c) * width
                    var word: Int32 = 0
                    for k in 0..<width { word |= Int32(raw[at+k]) << (8 * k) }
                    let shift = 32 - 8 * width
                    let reference = Int((word << shift) >> shift)
                    let v = max(-scale, min(scale - 1, Int((Double(output[c][i]) * Double(scale)).rounded())))
                    let error = Double(v - reference) * (width == 3 ? 256 : 1)
                    errors[c] += error * error
                }
            }
        }
    }
    try check(try player.read(1)[0].isEmpty, "Trailing frame")
    try player.seek(middle)
    try check(try player.read(probe[0].count) == probe, "Seek sample mismatch")
    // The same seek through a checkpoint and the codecs' roll distance, as a
    // long file uses. Lossless coding must be identical. Report lossy drift.
    let limit = player.replayLimit
    player.replayLimit = 0
    if let scale = ProcessInfo.processInfo.environment["IAMF_PREROLL_UNITS"].flatMap(Int.init) { player.preroll = scale }
    try player.seek(frames)
    try player.seek(middle)
    let jumped = try player.read(probe[0].count)
    player.replayLimit = limit
    var drift: Float = 0
    for (a, b) in zip(jumped, probe) { for (x, y) in zip(a, b) { drift = max(drift, abs(x - y)) } }
    if player.roll == 0 { try check(jumped == probe, "Checkpoint seek differs from playing through") }
    let jump = drift == 0 ? "exact" : String(format: "%.1f dBFS", 20 * log10(Double(drift)))
    let peak = Double(2 * scale - 1)
    let scores = errors.map { $0 == 0 ? Double.infinity : 10 * log10(peak * peak * Double(frames) / $0) }
    return (scores.reduce(0, +) / Double(channels), scores.min() ?? 0, jump)
}

func references(_ directory: URL, filter: String) throws {
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    print("file\tmix\tsubmix\tlayout\tsystem\tcodec\tframes\tlimit\taverage\tworst\tstatus\treason\tcheckpoint seek")
    for name in names where name.hasSuffix(".iamf") && name.hasPrefix(filter) {
        let stem = String(name.dropLast(5))
        let waves = names.filter { $0.hasPrefix(stem + "_rendered_") && $0.hasSuffix(".wav") }
        try check(!waves.isEmpty, "Missing rendered reference for \(stem)")
        let metadata = String(decoding: try boundedInput(directory.appendingPathComponent(stem + ".textproto"), limit: 4 << 20), as: UTF8.self)
        let limit = metadata.contains("codec_id: CODEC_ID_OPUS") || metadata.contains("codec_id: CODEC_ID_AAC") ? 30 : 80
        for suffix in [".iamf", "_s.mp4", "_f.mp4"] {
            let source = stem + suffix
            let program = Result { try IAMFProgram(IAMFHandleBytes(directory.appendingPathComponent(source))) }
            for wave in waves {
                if wave.hasSuffix("_binaural.wav") {
                    let reason: String
                    switch program {
                    case .success: reason = "Binaural reference"
                    case let .failure(error): reason = String(describing: error)
                    }
                    print([source, "-", "-", "-", "-", "-", "-", "\(limit)", "-", "-", "unsupported", reason, "-"].joined(separator: "\t"))
                    continue
                }
                let parts = wave.dropLast(4).split(separator: "_").compactMap { Int($0) }
                guard parts.count >= 3 else { throw CheckFailure(reason: wave) }
                let id = parts[parts.count-3], sub = parts[parts.count-2], index = parts[parts.count-1]
                var system = "-", codec = "-", frames = "-", average = "-", worst = "-", jump = "-"
                var status = "unsupported", reason = ""
                do {
                    let p = try program.get()
                    frames = "\(p.frames)"
                    codec = p.codecs.values.map(\.name).sorted().joined(separator: "+")
                    guard let mix = p.mixes.first(where: { $0.id == id }), mix.submixes.indices.contains(sub),
                          mix.submixes[sub].layouts.indices.contains(index) else { throw IAMFError("Reference mix or layout absent") }
                    let output = mix.submixes[sub].layouts[index].system
                    system = "\(output)"
                    if output < 0 { throw IAMFError("Binaural or reserved layout") }
                    let player = try IAMFRenderer(p, output: output, mixID: id, submixIndex: sub)
                    status = "fail"
                    let score = try compare(player, directory.appendingPathComponent(wave))
                    average = String(format: "%.5f", score.0)
                    worst = String(format: "%.5f", score.1)
                    jump = score.2
                    if score.0 < Double(limit) { reason = "PSNR below limit" }
                    else if score.1 < Double(limit) { reason = "At least one channel below limit" }
                    else { status = "pass" }
                } catch { reason = String(describing: error) }
                print([source, "\(id)", "\(sub)", "\(index)", system, codec, frames, "\(limit)",
                       average, worst, status, reason, jump].joined(separator: "\t"))
            }
        }
    }
}
