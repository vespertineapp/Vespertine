// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VespertineAudio

/// Dolby E travels as SMPTE 337M data in a pair of PCM channels. Played as PCM it is loud noise. These files carry only
/// the burst preambles and pseudo-random payload: detection goes by the preamble, not by decoding a programme.
@Suite("Dolby E in PCM")
struct DolbyETests {
    /// Pa, Pb and the data type word as 24-bit values (16-bit words shifted up, 20-bit words left-justified).
    static func preamble(bits: Int, dataType: Int32) -> (Int32, Int32, Int32) {
        switch bits {
        case 16: (0xF872 << 8, 0x4E1F << 8, dataType << 8)
        case 20: (0x6F872 << 4, 0x54E1F << 4, dataType << 8)
        default: (0x96F872, 0xA54E1F, dataType << 8)
        }
    }

    /// `pair` is the first channel of the pair carrying the bursts (one every 1920 frames, as at 25 frames per second).
    static func wave(bits: Int, channels: Int = 2, pair: Int = 0, dataType: Int32 = 0x1C, bursts: Bool = true) throws -> URL {
        let frames = 9_600, container = bits == 16 ? 2 : 3
        var samples = [[Int32]](repeating: [Int32](repeating: 0, count: frames), count: channels)
        var seed: UInt32 = 0x2545_F491
        func random() -> Int32 {
            seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
            return Int32(bitPattern: seed << 8) >> 8 & (bits == 16 ? ~0xFF : bits == 20 ? ~0xF : ~0)
        }
        for f in 0..<frames {
            for c in 0..<channels where c != pair && c != pair + 1 {
                samples[c][f] = Int32((sin(Double(f) * 0.05) * 1_000_000).rounded()) & (bits == 16 ? ~0xFF : ~0)
            }
        }
        if bursts {
            let (pa, pb, pc) = preamble(bits: bits, dataType: dataType)
            for start in stride(from: 0, to: frames - 1_900, by: 1_920) {
                samples[pair][start] = pa
                samples[pair + 1][start] = pb
                samples[pair][start + 1] = pc
                samples[pair + 1][start + 1] = Int32(3_648 * bits) << (24 - min(bits, 24)) & 0xFF_FFFF
                for f in (start + 2)..<(start + 1_826) {
                    samples[pair][f] = random()
                    samples[pair + 1][f] = random()
                }
            }
        }
        var data = Data()
        for f in 0..<frames {
            for c in 0..<channels {
                let value = UInt32(bitPattern: samples[c][f])
                if container == 2 { data += [UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF)] }
                else { data += [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF)] }
            }
        }
        func le(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(v >> (8 * $0) & 0xFF) } }
        let align = channels * container
        var file = Data("RIFF".utf8) + le(36 + data.count, 4) + Data("WAVEfmt ".utf8) + le(16, 4)
        file += le(1, 2) + le(channels, 2) + le(48_000, 4) + le(48_000 * align, 4) + le(align, 2) + le(container * 8, 2)
        file += Data("data".utf8) + le(data.count, 4) + data
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dolby-e-\(UUID().uuidString).wav")
        try Data(file).write(to: url)
        return url
    }

    @Test("Dolby E bursts are refused at 16, 20 and 24 bits", arguments: [16, 20, 24])
    func refused(bits: Int) throws {
        let url = try Self.wave(bits: bits)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(!SourceInspector.allowsOriginal(url))
        let error = #expect(throws: SourceOpenerError.self) { _ = try SourceOpener.probe(url) }
        guard case .undecodable(.dolbyE, _)? = error else { Issue.record("\(String(describing: error))"); return }
        #expect(error?.localizedDescription.contains("Dolby E") == true)
    }

    @Test("A Dolby E pair among other channels is found")
    func otherPair() throws {
        let url = try Self.wave(bits: 24, channels: 8, pair: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let error = #expect(throws: SourceOpenerError.self) { _ = try SourceOpener.probe(url) }
        guard case .undecodable(.dolbyE, _)? = error else { Issue.record("\(String(describing: error))"); return }
    }

    @Test("Ordinary PCM still opens", arguments: [16, 24])
    func ordinary(bits: Int) throws {
        let url = try Self.wave(bits: bits, bursts: false)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(SourceInspector.allowsOriginal(url))
        #expect(try SourceOpener.probe(url).format.channels == 2)
    }

    @Test("Other SMPTE 337M data types are not called Dolby E")
    func otherType() throws {
        let url = try Self.wave(bits: 24, dataType: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try SourceOpener.probe(url).format.channels == 2)
    }

    @Test("The preamble must sit in one frame of a channel pair")
    func pairing() {
        let (pa, pb, pc) = Self.preamble(bits: 24, dataType: 0x1C)
        var left = [Int32](repeating: 0, count: 8_192), right = left
        for start in stride(from: 0, to: 6_000, by: 1_920) { left[start] = pa; left[start + 1] = pb; left[start + 2] = pc }
        #expect(!UndecodedFormat.hasDolbyE([left, right]))
        for start in stride(from: 0, to: 6_000, by: 1_920) { right[start] = pb; left[start + 1] = pc }
        #expect(UndecodedFormat.hasDolbyE([left, right]))
        // One burst alone is not enough.
        #expect(!UndecodedFormat.hasDolbyE([Array(left.prefix(1_000)), Array(right.prefix(1_000))]))
    }
}
