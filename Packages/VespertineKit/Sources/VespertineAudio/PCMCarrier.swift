// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Inspect the beginning of lossless audio before a PCM decoder can reach the output.
enum PCMCarrier {
    static func start(_ decoder: GuardedDecoder) throws -> (dts: Int64?, dolbyE: DolbyECarrier?) {
        // Eight consecutive nonzero frames distinguish an onset from a click. Keep earlier
        // sparse preambles too: the payload between two valid headers can be all zeros.
        let window = 16_384 + 2
        let sustained = 8
        let lead = Int(min(30 * decoder.processingFormat.sampleRate, 3_000_000))
        var end: Int?
        var position = 0, run = 0
        var samples = [[Int32]]()
        while position < (end ?? lead) {
            let chunk = try DolbyECarrier.read(decoder, frames: min(8192, (end ?? lead) - position))
            let count = chunk[0].count
            guard count > 0 else { break }
            if end == nil {
                let first = chunk.compactMap { $0.firstIndex(where: { $0 != 0 }) }.min() ?? count
                if first > 0 { run = 0 }
                for i in first..<count {
                    run = chunk.contains { $0[i] != 0 } ? run + 1 : 0
                    if run == sustained {
                        end = position + i + 1 - sustained + window
                        break
                    }
                }
                if samples.isEmpty, first == count {
                    position += count
                    continue
                }
            }
            position += count
            if samples.isEmpty { samples = chunk }
            else { for c in chunk.indices { samples[c] += chunk[c] } }

            if end == nil, samples[0].count >= window {
                let found = try identify(samples, skipped: position - samples[0].count)
                if found.dts != nil || found.dolbyE != nil { return found }
                // Leave enough overlap for even the longest DTS-HD repeat across reads.
                let drop = samples[0].count - window + 1
                let first = samples.compactMap { $0[drop...].firstIndex(where: { $0 != 0 }) }.min()
                if let first { samples = samples.map { Array($0.dropFirst(first)) } }
                else { samples.removeAll() }
            }
        }
        return try identify(samples, skipped: position - (samples.first?.count ?? 0))
    }

    private static func identify(_ samples: [[Int32]], skipped: Int) throws -> (dts: Int64?, dolbyE: DolbyECarrier?) {
        if let type = burst(samples) { throw DTSError.unsupported("IEC 61937 · \(type)") }
        if let e = DolbyECarrier.find(samples) {
            return (nil, DolbyECarrier(pair: e.pair, offset: skipped + e.offset, bits: e.bits))
        }
        if samples.count > 2 {
            for c in 1..<samples.count where DTSDecoder.streamStart([samples[c - 1], samples[c]]) != nil {
                throw DTSError.unsupported("DTS")
            }
            return (nil, nil)
        }
        return (DTSDecoder.streamStart(samples).map { Int64(skipped) + $0 }, nil)
    }

    /// Pa and Pb alone are ordinary sample values. Require the same type at the next burst.
    static func burst(_ samples: [[Int32]]) -> String? {
        guard samples.count >= 2 else { return nil }
        for c in 1..<samples.count {
            let left = samples[c - 1], right = samples[c]
            let end = min(left.count, right.count) - 1
            func preamble(at i: Int) -> Bool {
                i < end && left[i] >> 8 & 0xffff == Int32(IEC61937.pa) && right[i] >> 8 & 0xffff == Int32(IEC61937.pb)
            }
            func type(at i: Int) -> Int? {
                preamble(at: i) ? Int(left[i + 1] >> 8 & 31) : nil
            }
            for i in 0..<max(0, end) {
                guard let code = type(at: i) else { continue }
                // An eight-channel HDMI capture puts Pc in the third word of the same frame.
                if c == 1, samples.count == 8 {
                    let pc = samples[2][i] >> 8 & 31
                    let next = i + MATFramer.burstBytes / 16
                    if pc == MATFramer.dataType, preamble(at: next), samples[2][next] >> 8 & 31 == pc {
                        return "Dolby TrueHD"
                    }
                }
                let name: String, periods: [Int]
                switch code {
                case 1: (name, periods) = ("Dolby Digital", [1536])
                case 4: (name, periods) = ("MPEG Audio", [384])
                case 5, 6: (name, periods) = ("MPEG Audio", [1152])
                case 7: (name, periods) = ("AAC", [1024])
                case 8: (name, periods) = ("MPEG Audio", [768])
                case 9, 10: (name, periods) = ("MPEG Audio", [2304])
                case 11...13: (name, periods) = ("DTS", [512 << (code - 11)])
                case 17: (name, periods) = ("DTS-HD", [512, 1024, 2048, 4096, 8192, 16_384])
                case 19: (name, periods) = ("AAC", [2048])
                case 20: (name, periods) = ("AAC", [4096])
                case 21: (name, periods) = ("Dolby Digital Plus", [6144])
                case 22: (name, periods) = ("Dolby TrueHD", [MATFramer.burstBytes / 4])
                case 24:
                    let frames = [400, 401, 480, 512, 800, 801, 960, 1000, 1001, 1024, 1536, 1601, 1602, 1920, 2000, 2002, 2048]
                    (name, periods) = ("Dolby AC-4", frames + frames.map { 4 * $0 })
                default: continue
                }
                if periods.contains(where: { type(at: i + $0) == code }) { return name }
            }
        }
        return nil
    }
}
