// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Darwin
import Foundation
import Testing
@testable import VespertineAudio

/// A measurement, not part of the regular run: set VESPERTINE_IAMF_LONG_DIR to a
/// scratch folder with about 1.1 GB free. The generated file is deleted afterwards.
struct IAMFLongFileTests {
    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : -1
    }

    private static func leb(_ value: Int) -> [UInt8] {
        var v = value, out = [UInt8]()
        repeat { out.append(UInt8(v & 127) | (v >= 128 ? 128 : 0)); v >>= 7 } while v > 0
        return out
    }

    private static func obu(_ header: UInt8, _ payload: [UInt8]) -> [UInt8] { [header] + leb(payload.count) + payload }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VESPERTINE_IAMF_LONG_DIR"] != nil))
    func iamfGigabyteAmbisonicsMemoryAndSeeks() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VESPERTINE_IAMF_LONG_DIR"]))
        let url = directory.appendingPathComponent("generated-third-order.iamf")
        defer { try? FileManager.default.removeItem(at: url) }
        // Third-order ambisonics, 16 mono LPCM substreams, 24-bit, 48 kHz, 960-sample frames.
        let units = 23_500, samples = 960, channels = 16
        var head = Self.obu(248, Array("iamf".utf8) + [0, 0])
        head += Self.obu(0, [1] + Array("ipcm".utf8) + Self.leb(samples) + [0, 0, 1, 24, 0, 0, 187, 128])
        head += Self.obu(8, [2, 1 << 5, 1, UInt8(channels)] + (0..<channels).map(UInt8.init) + [0, 0, UInt8(channels), UInt8(channels)] + (0..<channels).map(UInt8.init))
        let gain: [UInt8] = [5, 128, 247, 2, 128, 0, 0]
        head += Self.obu(16, [3, 0, 1, 1, 2, 0, 0] + gain + gain + [1, 164, 0, 0, 0, 0, 0])
        FileManager.default.createFile(atPath: url.path, contents: Data(head))
        let writer = try FileHandle(forWritingTo: url)
        try writer.seekToEnd()
        var chunk = [UInt8]()
        var payload = [UInt8](repeating: 0, count: samples * 3)
        for unit in 0..<units {
            for c in 0..<channels {
                for i in 0..<samples {
                    // A slow ramp per channel, different in every unit, inside ±2^22.
                    let v = ((unit * 7 + c * 131 + i) % 8192 - 4096) * (c + 1) * 64
                    payload[3 * i] = UInt8(truncatingIfNeeded: v)
                    payload[3 * i + 1] = UInt8(truncatingIfNeeded: v >> 8)
                    payload[3 * i + 2] = UInt8(truncatingIfNeeded: v >> 16)
                }
                chunk += Self.obu(UInt8((6 + c) << 3), payload)
            }
            if chunk.count > 4 << 20 || unit == units - 1 { try writer.write(contentsOf: chunk); chunk.removeAll(keepingCapacity: true) }
        }
        try writer.close()
        let size = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        #expect(size >= 1_000_000_000)

        let before = Self.footprint()
        var clock = Date()
        let decoder = try IAMFDecoder(url, output: .surround714, mixID: nil)
        let opening = Date().timeIntervalSince(clock)
        let opened = Self.footprint()
        #expect(decoder.length == Int64(units * samples))
        let format = decoder.processingFormat
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
        func window() throws -> [[Float]] {
            try decoder.decode(into: buffer, length: 4096)
            return (0..<Int(format.channelCount)).map { c in Array(UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength))) }
        }
        let targets = [Int(decoder.length) * 9 / 10, Int(decoder.length) / 10, Int(decoder.length) / 2 + 333]
        var seeks = [Double](), jumped = [[[Float]]]()
        for target in targets {
            clock = Date()
            try decoder.seek(to: AVAudioFramePosition(target))
            seeks.append(Date().timeIntervalSince(clock))
            jumped.append(try window())
        }
        // The same windows reached by reading on from a few units earlier. (The full
        // play-through speed is measured by the optimised standalone harness.)
        var peak = Self.footprint()
        for (k, target) in targets.enumerated() {
            try decoder.seek(to: AVAudioFramePosition(target - 5_000))
            var skipped = 0
            while skipped < 5_000 {
                try decoder.decode(into: buffer, length: AVAudioFrameCount(min(4096, 5_000 - skipped)))
                skipped += Int(buffer.frameLength)
            }
            #expect(try window() == jumped[k])
            peak = max(peak, Self.footprint())
        }
        let mib = { (bytes: Int) in String(format: "%.1f MiB", Double(bytes) / 1_048_576) }
        print("IAMF long file: \(size) bytes, \(units) units, \(Double(decoder.length) / 48000) s")
        print("IAMF long file: open and index \(String(format: "%.3f", opening)) s, footprint before \(mib(before)), after open \(mib(opened)), peak while seeking \(mib(peak))")
        print("IAMF long file: seeks to 90%, 10%, 50% took \(seeks.map { String(format: "%.4f s", $0) }.joined(separator: ", "))")
    }
}
