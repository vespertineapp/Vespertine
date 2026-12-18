//
// Vespertine: Dolby TrueHD goes to a receiver in MAT frames (IEC 61937-9), byte for byte what FFmpeg's S/PDIF muxer writes.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import CryptoKit
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Dolby TrueHD bitstream (MAT, IEC 61937-9)")
struct TrueHDBitstreamTests {
    static func url(_ name: String) -> URL { Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")! }

    /// The carrier as the bytes that go down the wire (16-bit little-endian words), which is how `ffmpeg -f spdif` writes them.
    static func bytes(_ words: [Int16]) -> [UInt8] { words.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] } }

    /// Everything a decoder puts out, read in pieces of `step` frames.
    static func carrier(_ decoder: TrueHDBitstreamDecoder, step: AVAudioFrameCount = 4096) throws -> [Int16] {
        let channels = Int(decoder.processingFormat.channelCount)
        let buffer = AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: step)!
        var out: [Int16] = []
        while true {
            try decoder.decode(into: buffer, length: step)
            if buffer.frameLength == 0 { break }
            out += UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength) * channels)
        }
        return out
    }

    static func digests(_ bytes: [UInt8]) -> [String] {
        stride(from: 0, to: bytes.count, by: MATFramer.burstBytes).map { start in
            SHA256.hash(data: bytes[start..<min(start + MATFramer.burstBytes, bytes.count)]).map { String(format: "%02x", $0) }.joined()
        }
    }

    /// The access units of a fixture, in order.
    static func units(_ name: String) throws -> [[UInt8]] {
        let source = try FFmpegTrueHDSource(url: url(name))
        var out: [[UInt8]] = []
        while let unit = try source.next() { out.append(unit) }
        #expect(source.damagedPackets == 0)
        return out
    }

    @Test("The carrier matches FFmpeg's spdif muxer burst for burst (SHA-256 of each 61,440-byte burst)",
          arguments: [("truehd-tones.mka", "truehd-tones.spdif.sha256"), ("truehd-tones.thd", "truehd-tones.spdif.sha256"),
                      ("truehd-noise-96k.mka", "truehd-noise-96k.spdif.sha256")])
    func matchesFFmpeg(file: String, reference: String) throws {
        let expected = try String(contentsOf: Self.url(reference), encoding: .utf8).split(separator: "\n").map(String.init)
        let ours = Self.digests(Self.bytes(try Self.carrier(try .open(url: Self.url(file)))))
        #expect(expected.count > 10)
        // FFmpeg drops the units left in a MAT frame it hasn't filled when the stream ends; here they are sent, in one
        // more burst. Every burst FFmpeg writes must be identical.
        #expect(ours.count == expected.count || ours.count == expected.count + 1)
        #expect(Array(ours.prefix(expected.count)) == expected)
    }

    /// The files to hold against the FFmpeg on this Mac: the fixtures, and the one `VESPERTINE_TRUEHD_SAMPLE` names (a
    /// real disc's track, Dolby Atmos included; none is in the repository).
    static var liveFiles: [URL] {
        var files = ["truehd-tones.mka", "truehd-tones.thd", "truehd-noise-96k.mka"].map(url)
        if let sample = ProcessInfo.processInfo.environment["VESPERTINE_TRUEHD_SAMPLE"], !sample.isEmpty { files.append(URL(fileURLWithPath: sample)) }
        return files
    }

    @Test("Against the FFmpeg installed here, when there is one: every byte `ffmpeg -f spdif` writes", .enabled(if: FFmpegTool.path != nil),
          arguments: liveFiles)
    func matchesInstalledFFmpeg(file: URL) throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("truehd-\(UUID().uuidString).spdif")
        defer { try? FileManager.default.removeItem(at: out) }
        let made = FFmpegTool.run(FFmpegTool.path!, ["-v", "error", "-y", "-i", file.path, "-map", "0:a:0", "-c", "copy", "-f", "spdif", out.path])
        #expect(made.status == 0)
        let expected = [UInt8](try Data(contentsOf: out))
        let ours = Self.bytes(try Self.carrier(try .open(url: file), step: 15_360))
        #expect(expected.count >= MATFramer.burstBytes && expected.count % MATFramer.burstBytes == 0)
        #expect(ours.count == expected.count || ours.count == expected.count + MATFramer.burstBytes)
        // Compared burst by burst, so a difference names the burst instead of printing megabytes.
        for start in stride(from: 0, to: expected.count, by: MATFramer.burstBytes) where start + MATFramer.burstBytes <= ours.count {
            if ours[start..<(start + MATFramer.burstBytes)] != expected[start..<(start + MATFramer.burstBytes)] {
                Issue.record("burst \(start / MATFramer.burstBytes) of \(file.lastPathComponent) differs from FFmpeg's")
                return
            }
        }
    }

    @Test("The first burst is FFmpeg's, byte for byte: preamble, MAT start, middle and end codes in place")
    func firstBurst() throws {
        let expected = [UInt8](try Data(contentsOf: Self.url("truehd-tones.first-burst.spdif")))
        let ours = Self.bytes(try Self.carrier(try .open(url: Self.url("truehd-tones.mka"))))
        #expect(expected.count == MATFramer.burstBytes)
        #expect(Array(ours.prefix(MATFramer.burstBytes)) == expected)
        // Pa, Pb, Pc (MAT, data type 0x16), Pd (61,424 bytes), as little-endian words.
        #expect(Array(ours[0..<8]) == [0x72, 0xF8, 0x1F, 0x4E, 0x16, 0x00, 0xF0, 0xEF])
        // The codes, as the big-endian byte pairs of the MAT frame (the words are swapped on the wire).
        func frameBytes(_ range: Range<Int>) -> [UInt8] { range.map { ours[8 + ($0 ^ 1)] } }
        #expect(frameBytes(0..<20) == MATFramer.startCode)
        #expect(frameBytes(30_708..<30_720) == MATFramer.middleCode)
        #expect(frameBytes(61_408..<61_424) == MATFramer.endCode)
        #expect(ours[61_432..<61_440].allSatisfy { $0 == 0 })
    }

    @Test("Each access unit starts 2,560 bytes after the last (1/1200 s on the carrier), zeros between")
    func timing() throws {
        let units = try Self.units("truehd-tones.mka")
        #expect(units.count > 100)
        #expect(units.allSatisfy { TrueHDUnits.length($0, at: 0) == $0.count })
        #expect(TrueHDUnits.hasMajorSync(units[0]))
        var framer = MATFramer(), frames: [[UInt8]] = []
        for unit in units { frames += try framer.add(unit) }
        // 24 units' worth of time to a frame.
        #expect(frames.count == (units.count - 1) / MATFramer.unitsPerFrame || frames.count == units.count / MATFramer.unitsPerFrame)
        // The first frame: the first unit follows the start code, and unit n starts at byte 2560 n (the start code's
        // 20 bytes count towards the first unit's space); unit 12 starts right after the middle code.
        let first = frames[0]
        #expect(MATFramer.middlePosition + MATFramer.middleCode.count == 12 * MATFramer.bytesPerUnit)
        for n in 0..<MATFramer.unitsPerFrame {
            var at = n == 0 ? MATFramer.startCode.count : MATFramer.bytesPerUnit * n
            var unit = units[n]
            #expect(unit.count < MATFramer.bytesPerUnit - MATFramer.startCode.count - MATFramer.middleCode.count)
            // Up to the next unit's start: the unit, then zeros (the codes aren't the unit's bytes).
            let end = min(MATFramer.bytesPerUnit * (n + 1), MATFramer.frameBytes - MATFramer.endCode.count)
            while at < end {
                if at == MATFramer.middlePosition { at += MATFramer.middleCode.count; continue }
                let expected: UInt8 = unit.isEmpty ? 0 : unit.removeFirst()
                if first[at] != expected { Issue.record("unit \(n): byte \(at) is \(first[at]), expected \(expected)"); return }
                at += 1
            }
        }
    }

    @Test("The stream's end: the units left over go out in one last whole burst, the rest of it zeros")
    func ending() throws {
        let units = try Self.units("truehd-tones.mka")
        let words = try Self.carrier(try .open(url: Self.url("truehd-tones.mka")))
        let burst = MATFramer.burstBytes / 2
        #expect(words.count % burst == 0)
        #expect(words.count / burst == (units.count + MATFramer.unitsPerFrame - 1) / MATFramer.unitsPerFrame)
        // Every burst starts with a preamble, the last one too.
        for start in stride(from: 0, to: words.count, by: burst) {
            #expect(UInt16(bitPattern: words[start]) == 0xF872 && UInt16(bitPattern: words[start + 1]) == 0x4E1F)
            #expect(UInt16(bitPattern: words[start + 2]) == 0x16 && UInt16(bitPattern: words[start + 3]) == 61_424)
        }
        let decoder = try TrueHDBitstreamDecoder.open(url: Self.url("truehd-tones.mka"))
        #expect(Int(decoder.length) == words.count / 2)
        #expect(decoder.processingFormat.sampleRate == 768_000 && decoder.processingFormat.channelCount == 2)
        // A framer with nothing in it has nothing to finish.
        var framer = MATFramer()
        #expect(framer.finish() == nil)
    }

    @Test("Read in pieces of any size, the carrier is the same", arguments: [1, 333, 15_360, 100_000] as [AVAudioFrameCount])
    func pieces(step: AVAudioFrameCount) throws {
        let whole = try Self.carrier(try .open(url: Self.url("truehd-tones.mka")))
        #expect(try Self.carrier(try .open(url: Self.url("truehd-tones.mka")), step: step) == whole)
    }

    @Test("A seek lands on the start of a burst whose first unit is a major sync, and plays on as a fresh stream",
          arguments: ["truehd-tones.mka", "truehd-tones.thd", "truehd-noise-96k.mka"])
    func seek(file: String) throws {
        let decoder = try TrueHDBitstreamDecoder.open(url: Self.url(file))
        let target = decoder.length / 2
        try decoder.seek(to: target)
        #expect(decoder.position <= target)
        #expect(decoder.position % 640 == 0)          // a whole access unit's time
        let start = decoder.position
        let words = try Self.carrier(decoder)
        #expect(words.count >= MATFramer.burstBytes / 2 && words.count % (MATFramer.burstBytes / 2) == 0)
        #expect(UInt16(bitPattern: words[0]) == 0xF872 && UInt16(bitPattern: words[1]) == 0x4E1F)
        // Right after the preamble and the MAT start code: an access unit with a major sync (0xF8726FBA at its fifth byte).
        let unit = 4 + MATFramer.startCode.count / 2
        #expect(UInt16(bitPattern: words[unit + 2]) == 0xF872 && UInt16(bitPattern: words[unit + 3]) == 0x6FBA)
        // What follows is what a framer started at that unit makes: the units from there to the end.
        let all = try Self.units(file)
        // Matroska times packets in milliseconds, more than one access unit: the position is right to within a unit.
        let near = Int(start) / 640
        let index = try #require((max(1, near - 1)...min(all.count - 1, near + 1)).first { TrueHDUnits.hasMajorSync(all[$0]) })
        var framer = MATFramer(), expected: [Int16] = []
        for u in all[index...] { for f in try framer.add(u) { expected += try MATFramer.burst(f) } }
        if let last = framer.finish() { expected += try MATFramer.burst(last) }
        #expect(words == expected)
        // And back to the start: the whole carrier again.
        try decoder.seek(to: 0)
        #expect(decoder.position == 0)
        #expect(try Self.carrier(decoder) == Self.carrier(try .open(url: Self.url(file))))
    }

    @Test("One track after another (gapless): each ends on a whole burst and the next starts with a preamble and a major sync")
    func trackChange() throws {
        let first = try Self.carrier(try .open(url: Self.url("truehd-tones.mka")))
        let second = try Self.carrier(try .open(url: Self.url("truehd-noise-96k.mka")))
        let joined = first + second, burst = MATFramer.burstBytes / 2
        #expect(joined.count % burst == 0)
        var majorSyncAtJoin = false
        for start in stride(from: 0, to: joined.count, by: burst) {
            #expect(UInt16(bitPattern: joined[start]) == 0xF872 && UInt16(bitPattern: joined[start + 1]) == 0x4E1F)
            if start == first.count {
                majorSyncAtJoin = UInt16(bitPattern: joined[start + 16]) == 0xF872 && UInt16(bitPattern: joined[start + 17]) == 0x6FBA
            }
        }
        #expect(majorSyncAtJoin)
    }

    @Test("On an eight-channel carrier at 192 kHz the words are the same, eight to a frame")
    func eightChannels() throws {
        let two = try TrueHDBitstreamDecoder.open(url: Self.url("truehd-tones.mka"))
        let eight = try TrueHDBitstreamDecoder.open(url: Self.url("truehd-tones.mka"), channels: 8)
        #expect(eight.processingFormat.sampleRate == 192_000 && eight.processingFormat.channelCount == 8)
        #expect(eight.length * 4 == two.length)
        #expect(try Self.carrier(eight) == Self.carrier(two))
    }

    @Test("Units that can't be sent are refused, not sent wrong")
    func refusals() throws {
        let units = try Self.units("truehd-tones.mka")
        var framer = MATFramer()
        #expect(throws: BurstError.noSync) { _ = try framer.add(units[1]) }                     // nothing before a major sync
        #expect(throws: BurstError.notAFrame) { _ = try framer.add(Array(units[0].dropLast(2))) } // cut short
        var mlp = units[0]; mlp[7] = 0xBB
        #expect(throws: BurstError.wrongCodec) { _ = try framer.add(mlp) }
        // A unit lost in the middle: the next one still starts at its own time, zeros where the lost one was.
        var whole = MATFramer(), holed = MATFramer()
        var a: [[UInt8]] = [], b: [[UInt8]] = []
        for (i, unit) in units.prefix(30).enumerated() {
            a += try whole.add(unit)
            if i != 5 { b += try holed.add(unit) }
        }
        #expect(a[0][0..<(5 * 2560)] == b[0][0..<(5 * 2560)])
        #expect(b[0][(5 * 2560)..<(6 * 2560)].allSatisfy { $0 == 0 })
        #expect(a[0][(6 * 2560)...] == b[0][(6 * 2560)...])
        // A decoder counts what it left out.
        #expect(try TrueHDBitstreamDecoder.open(url: Self.url("truehd-tones.mka")).concealedFrames == 0)
    }

    @Test("Packets holding several access units are split; a cut tail is reported")
    func split() throws {
        let units = try Self.units("truehd-tones.mka")
        let packed = TrueHDUnits.split(units[0] + units[1] + units[2])
        #expect(packed.units == Array(units[0..<3]) && !packed.damaged)
        let cut = TrueHDUnits.split(units[0] + units[1].dropLast(3))
        #expect(cut.units == [units[0]] && cut.damaged)
        #expect(TrueHDUnits.samplesPerUnit(rate: 48_000) == 40 && TrueHDUnits.samplesPerUnit(rate: 44_100) == 40)
        #expect(TrueHDUnits.samplesPerUnit(rate: 96_000) == 80 && TrueHDUnits.samplesPerUnit(rate: 192_000) == 160)
        #expect(TrueHDBitstreamDecoder.carrierRate(for: 96_000) == 768_000 && TrueHDBitstreamDecoder.carrierRate(for: 88_200) == 705_600)
    }
}
