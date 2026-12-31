//
// Vespertine: AC-4 in MPEG transport streams. The synthetic A-JOC fixture is put into generated transport streams (DVB's AC-4
// descriptor or a registration descriptor, 188- or 192-byte packets, one or two programmes) and must decode to exactly the
// samples of the raw stream; recordings that are cut, lose packets or number them wrongly must play the whole frames that are
// left; a stream the decoder can't take must say AC-4 and why; and no damage to any length or index may crash the reader.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import Darwin
import Foundation
import Testing
@testable import VespertineAudio

/// Writes transport streams for tests (ISO/IEC 13818-1).
enum TSMux {
    enum Marking { case dvb, registration, none, ac3 }
    struct Stream { var pid: Int; var marking: Marking; var language: String?; var frames: [[UInt8]] }

    static func crc32(_ b: [UInt8]) -> [UInt8] {
        let c = AC4TransportStream.crc32(b)
        return [UInt8(c >> 24), UInt8(c >> 16 & 0xFF), UInt8(c >> 8 & 0xFF), UInt8(c & 0xFF)]
    }

    static func section(_ table: UInt8, id: Int, _ body: [UInt8]) -> [UInt8] {
        let length = 5 + body.count + 4
        var s: [UInt8] = [table, 0xB0 | UInt8(length >> 8), UInt8(length & 0xFF), UInt8(id >> 8), UInt8(id & 0xFF), 0xC1, 0, 0] + body
        s += crc32(s)
        return s
    }

    static func pat(_ programs: [(number: Int, pid: Int)]) -> [UInt8] {
        section(0, id: 1, programs.flatMap { [UInt8($0.number >> 8), UInt8($0.number & 0xFF), 0xE0 | UInt8($0.pid >> 8), UInt8($0.pid & 0xFF)] })
    }

    static func pmt(number: Int, _ streams: [Stream]) -> [UInt8] {
        var body: [UInt8] = [0xE1, 0x00, 0xF0, 0x00]   // PCR PID 0x100, no programme descriptors
        for s in streams {
            var d: [UInt8] = []
            switch s.marking {
            case .dvb: d += [0x7F, 0x01, 0x15]
            case .registration: d += [0x05, 0x04] + Array("AC-4".utf8)
            case .none, .ac3: break
            }
            if let language = s.language { d += [0x0A, 0x04] + Array(language.utf8) + [0] }
            // stream_type 0x81: ATSC's AC-3.
            body += [s.marking == .ac3 ? 0x81 : 0x06, 0xE0 | UInt8(s.pid >> 8), UInt8(s.pid & 0xFF), 0xF0 | UInt8(d.count >> 8), UInt8(d.count & 0xFF)] + d
        }
        return section(2, id: number, body)
    }

    /// Packets of `pid` carrying `payload`, the first marked as a start; the last one filled up with an adaptation field.
    static func packets(pid: Int, _ payload: [UInt8], counter: inout Int) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var at = 0
        while at < payload.count {
            let left = payload.count - at
            var p: [UInt8] = [0x47, (at == 0 ? 0x40 : 0) | UInt8(pid >> 8), UInt8(pid & 0xFF), 0]
            if left >= 184 {
                p[3] = 0x10 | UInt8(counter)
                p += payload[at..<(at + 184)]
                at += 184
            } else {
                p[3] = 0x30 | UInt8(counter)
                let stuffing = 183 - left
                p.append(UInt8(stuffing))
                if stuffing > 0 { p.append(0); p += [UInt8](repeating: 0xFF, count: stuffing - 1) }
                p += payload[at...]
                at = payload.count
            }
            counter = (counter + 1) & 15
            out.append(p)
        }
        return out
    }

    static func pes(_ frames: ArraySlice<[UInt8]>) -> [UInt8] {
        let data = frames.flatMap { $0 }
        let length = 3 + 5 + data.count
        return [0, 0, 1, 0xBD, UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF), 0x84, 0x80, 5, 0x21, 0, 1, 0, 1] + data
    }

    /// A transport stream: PAT and PMTs before every group of PES packets, `perPES` frames each, the streams interleaved.
    static func mux(_ programs: [[Stream]], perPES: Int = 2, packetSize: Int = 188) -> [[UInt8]] {
        var counters: [Int: Int] = [:]
        var out: [[UInt8]] = []
        let pmtPIDs = programs.indices.map { 0x1000 + $0 }
        let longest = programs.flatMap { $0 }.map(\.frames.count).max() ?? 0
        var frame = 0
        while frame < longest {
            out += packets(pid: 0, [0] + pat(programs.indices.map { ($0 + 1, pmtPIDs[$0]) }), counter: &counters[0, default: 0])
            for (i, streams) in programs.enumerated() {
                out += packets(pid: pmtPIDs[i], [0] + pmt(number: i + 1, streams), counter: &counters[pmtPIDs[i], default: 0])
            }
            for s in programs.flatMap({ $0 }) where frame < s.frames.count {
                out += packets(pid: s.pid, pes(s.frames[frame..<min(frame + perPES, s.frames.count)]), counter: &counters[s.pid, default: 0])
            }
            frame += perPES
        }
        guard packetSize == 192 else { return out }
        return out.enumerated().map { [0, 0, UInt8($0.offset >> 8 & 0xFF), UInt8($0.offset & 0xFF)] + $0.element }
    }

    static func frames(_ raw: [UInt8]) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var i = 0
        while let size = AC4TransportStream.FrameAssembler.frameSize(raw, at: i), i + size <= raw.count {
            out.append(Array(raw[i..<(i + size)]))
            i += size
        }
        return out
    }
}

/// The process's memory as the system counts it against the app (its physical footprint, compressed and swapped pages too).
enum Footprint {
    static func now() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
    }

    /// How far the footprint rose above its start while `body` ran, sampled every 2 ms. A body that passes 2 GB has its reads
    /// given up, and one that passes 3 GB stops the test run, so a leak can't take the machine's memory.
    static func peakGrowth(_ body: () throws -> Void) rethrows -> Int64 {
        let start = now()
        let peak = Locked<Int64>(0)
        let done = Locked(false)
        let sampler = Thread {
            while !done.withLock({ $0 }) {
                let grown = now() - start
                peak.withLock { $0 = max($0, grown) }
                if grown > 3 << 30 { fatalError("footprint grew by \(grown >> 20) MiB") }
                usleep(2_000)
            }
        }
        sampler.start()
        defer { done.withLock { $0 = true } }
        try NetworkPlaybackCache.cancellingReads(when: { peak.withLock { $0 } > 2 << 30 }) { try body() }
        peak.withLock { $0 = max($0, now() - start) }
        return peak.withLock { $0 }
    }
}

@Suite("Dolby AC-4 in transport streams")
struct AC4TransportTests {
    static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Formats/ajoc-move.ac4")
    static var frames: [[UInt8]] { TSMux.frames([UInt8](try! Data(contentsOf: fixture))) }

    static func write(_ bytes: [UInt8], _ ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        try Data(bytes).write(to: url)
        return url
    }

    /// Every sample of `url` (its AC-4 stream `stream`) as the player decodes it.
    static func decode(_ url: URL, stream: Int? = nil) throws -> [[Float]] {
        let probed = try SourceOpener.probe(url, audioStream: stream)
        let plan = OutputPlan(mode: .pcm, deviceSampleRate: probed.format.sampleRate, decodedSampleRate: probed.format.sampleRate,
                              physicalBitDepth: 32, channels: probed.format.channels, dsdConvertedToPCM: false, reason: "")
        let decoder = try SourceOpener.decoder(for: probed, plan: plan, item: PlayableItem(url: url, audioStream: stream))
        return try PeakGuardTests.readAll(decoder, chunk: 4096)
    }

    @Test("AC-4 in a transport stream plays exactly the raw stream's samples: DVB or registration descriptor, 188 or 192 bytes")
    func plain() throws {
        let raw = try Self.write(Self.frames.flatMap { $0 }, "ac4")
        let expected = try Self.decode(raw)
        #expect(expected[0].count > 20_000)
        for (marking, size, ext) in [(TSMux.Marking.dvb, 188, "ts"), (.registration, 192, "m2ts")] {
            let packets = TSMux.mux([[.init(pid: 0x102, marking: marking, language: "eng", frames: Self.frames)]], packetSize: size)
            let ts = try Self.write(packets.flatMap { $0 }, ext)
            #expect(AC4TransportStream.tracks(at: ts) == [AC4TransportTrack(pid: 0x102, program: 1, language: "eng")])
            #expect(try Self.decode(ts) == expected, "\(ext)")
        }
    }

    @Test("Each AC-4 stream of each programme is listed with its language and plays; a private stream without AC-4 marking is not")
    func programmes() throws {
        let raw = try Self.write(Self.frames.flatMap { $0 }, "ac4")
        let expected = try Self.decode(raw)
        let packets = TSMux.mux([[.init(pid: 0x100, marking: .dvb, language: "eng", frames: Self.frames)],
                                 [.init(pid: 0x200, marking: .registration, language: "spa", frames: Self.frames),
                                  .init(pid: 0x201, marking: .none, language: nil, frames: Self.frames)]])
        let ts = try Self.write(packets.flatMap { $0 }, "ts")
        let listed = SourceInspector.audioStreams(in: ts)
        #expect(listed.map(\.index) == [0x1_0100, 0x1_0200])
        #expect(listed.map(\.language) == ["eng", "spa"])
        #expect(listed.allSatisfy { $0.codec == DolbyAC4.objectCodec && $0.channels == 12 })
        #expect(try SourceInspector.inspectContainer(ts).streams.map(\.index) == [0x1_0100, 0x1_0200])
        for stream in listed { #expect(try Self.decode(ts, stream: stream.index) == expected) }
        #expect(throws: (any Error).self) { try SourceOpener.probe(ts, audioStream: 0x1_0201) }
    }

    @Test("Wrong continuity counters change nothing; a cut start plays from the next I-frame; lost packets skip to the next I-frame")
    func damage() throws {
        let two = Self.frames + Self.frames   // the second copy starts with the only other I-frame
        let stream = TSMux.Stream(pid: 0x102, marking: .dvb, language: nil, frames: two)
        let packets = TSMux.mux([[stream]], perPES: 3)
        func expect(_ bytes: [UInt8], plays kept: [[UInt8]], _ note: String) throws {
            let ts = try Self.write(bytes, "ts")
            let raw = try Self.write(kept.flatMap { $0 }, "ac4")
            let want = try #require(try? Self.decode(raw), "raw \(note)")
            let got = try #require(try? Self.decode(ts), "ts \(note)")
            #expect(got[0].count == want[0].count && got == want, "\(note)")
        }
        // Every counter wrong, 20 ways: the same frames, byte for byte, and the same samples.
        func frames(_ bytes: [UInt8]) -> AC4TransportStream.Index? {
            AC4TransportStream.index({ o, c in Array(bytes[Int(o)..<min(bytes.count, Int(o) + c)]) }, size: Int64(bytes.count), pid: 0x102)
        }
        let all = two.flatMap { $0 }
        var seed: UInt64 = 0xC0C0
        var renumbered = packets
        for round in 0..<20 {
            // Any counter but the one case ISO/IEC 13818-1 2.4.3.3 calls a duplicate: the previous packet's counter on a
            // packet with the same bytes (this synthetic stream has long runs of equal bytes, so that can happen).
            var previous: [UInt8]?
            renumbered = packets.map { p -> [UInt8] in
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                var p = p
                p[3] = p[3] & 0xF0 | UInt8(seed >> 60)
                if p[1] & 0x1F == 0x01, p[2] == 0x02 {
                    if let last = previous, last[3] & 0x0F == p[3] & 0x0F, last[4...] == p[4...] { p[3] = p[3] & 0xF0 | (p[3] &+ 1) & 0x0F }
                    previous = p
                }
                return p
            }
            let bytes = renumbered.flatMap { $0 }
            let index = try #require(frames(bytes))
            #expect(index.frames == 30 && index.droppedFrames == 0 && index.breaks == 1, "round \(round): \(index.frames) \(index.droppedFrames) \(index.breaks)")
            #expect(index.read(0, Int(index.length), from: { o, c in Array(bytes[Int(o)..<min(bytes.count, Int(o) + c)]) }) == all, "round \(round)")
        }
        try expect(renumbered.flatMap { $0 }, plays: two, "counters")
        // A packet sent twice (same counter, same bytes) counts once.
        let audioPackets = packets.indices.filter { packets[$0][1] & 0x1F == 0x01 && packets[$0][2] == 0x02 }
        var doubled = packets
        for i in [audioPackets[3], audioPackets[40]].reversed() { doubled.insert(packets[i], at: i + 1) }
        try expect(doubled.flatMap { $0 }, plays: two, "duplicates")
        // Cut 1000 bytes in: inside a packet, before the PAT repeats; the first copy's I-frame is gone.
        try expect(Array(packets.flatMap { $0 }.dropFirst(1000)), plays: Self.frames, "cut")
        // One AC-4 packet lost inside the first copy's second PES packet (frames 3 to 5).
        let audio = packets.indices.filter { packets[$0][1] & 0x1F == 0x01 && packets[$0][2] == 0x02 }
        let victim = audio[30]
        var lost = packets
        lost.remove(at: victim)
        let ts = try Self.write(lost.flatMap { $0 }, "ts")
        let file = try PlaybackFile(forReadingFrom: ts)
        let index = try #require(AC4TransportStream.index({ readFile(file, $0, $1) }, size: Int64(try file.seekToEnd()), pid: 0x102))
        let keptFirst = index.frames - Self.frames.count
        #expect(keptFirst > 0 && keptFirst < Self.frames.count, "\(keptFirst)")
        // One break: the lost packet. The second copy's counter starting again at 0 is then no further break: the stream is
        // already waiting for an I-frame. The rest of a damaged PES packet goes without its frames being counted.
        #expect(index.breaks == 1, "\(index.breaks)")
        #expect(index.droppedFrames >= 1 && index.droppedFrames <= Self.frames.count - keptFirst, "\(index.droppedFrames)")
        try expect(lost.flatMap { $0 }, plays: Array(Self.frames.prefix(keptFirst)) + Self.frames, "lost")
        // A packet flagged as damaged (transport_error_indicator) counts as lost.
        var flagged = packets
        flagged[victim][1] |= 0x80
        try expect(flagged.flatMap { $0 }, plays: Array(Self.frames.prefix(keptFirst)) + Self.frames, "flagged")
    }

    /// The stream's frames in a transport stream, then `filler` bytes of null packets (as a long recording's video would be),
    /// then the frames again.
    static func long(filler: Int) throws -> URL {
        let ts = TSMux.mux([[.init(pid: 0x102, marking: .dvb, language: "eng", frames: frames)]]).flatMap { $0 }
        let null = [0x47, 0x1F, 0xFF, 0x10] + [UInt8](repeating: 0xFF, count: 184)
        var bytes = ts
        bytes.reserveCapacity(2 * ts.count + filler)
        for _ in 0..<(filler / 188) { bytes += null }
        bytes += ts
        return try write(bytes, "ts")
    }

    @Test("Listing a long transport stream's AC-4 reads its first part; playing it reads the file once, and only whole")
    func longFile() throws {
        let url = try Self.long(filler: 70 << 20)
        defer { try? FileManager.default.removeItem(at: url) }
        let size = Int64(try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        func reading<T>(_ body: () throws -> T) rethrows -> (T, Int64) {
            AC4TransportStream.bytesRead = 0
            let value = try body()
            return (value, AC4TransportStream.bytesRead)
        }
        // What the stream picker and the library list: the first 32 MiB at most for each step, not the whole file each time.
        let (streams, listing) = reading { SourceInspector.transportStreams(url) }
        #expect(streams.map(\.index) == [AC4TransportStream.indexBase + 0x102])
        #expect(listing <= 2 * (AC4TransportStream.tableSearchBytes + (2 << 20)), "\(listing) of \(size)")
        let (listed, presentations) = reading { AC4Decoder.presentations(url: url, transportPID: 0x102) }
        #expect(listed.count == 1)
        #expect(presentations <= AC4TransportStream.tableSearchBytes + (2 << 20), "\(presentations)")
        // Playing it: the whole file, once, and the frames at its end too.
        let decoder = AC4Decoder(url: url, transportPID: 0x102)
        let (_, opening) = try reading { try decoder.open() }
        #expect(opening >= size && opening < size + (2 << 20), "\(opening) of \(size)")
        #expect(decoder.length == Int64(2 * Self.frames.count * 2048))
        try decoder.close()
    }

    @Test("Indexing a long transport stream doesn't hold what it read: memory stays far below the file's size")
    func longFileMemory() throws {
        let url = try Self.long(filler: 512 << 20)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = AC4Decoder(url: url, transportPID: 0x102)
        let peak = try Footprint.peakGrowth { try decoder.open() }
        try decoder.close()
        // Each read is let go of at once; before, every byte read stayed until the open returned (the whole file).
        #expect(peak < 192 << 20, "\(peak >> 20) MiB for a 512 MiB stream")
    }

    @Test("Opening a long raw AC-4 file doesn't hold what it read either")
    func longRawFileMemory() throws {
        let frames = Self.frames
        let copies = (512 << 20) / frames.reduce(0) { $0 + $1.count }
        var bytes: [UInt8] = []
        bytes.reserveCapacity((512 << 20) + 65_536)
        for _ in 0..<copies { for frame in frames { bytes += frame } }
        let url = try Self.write(bytes, "ac4")
        bytes = []
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = AC4Decoder(url: url)
        let peak = try Footprint.peakGrowth { try decoder.open() }
        #expect(decoder.length == Int64(copies * frames.count * 2048))
        try decoder.close()
        #expect(peak < 192 << 20, "\(peak >> 20) MiB for a 512 MiB stream")
    }

    @Test("A new song or a stop gives up the scan of a long transport stream; a read that fails doesn't play a shorter song")
    func scanGivenUp() throws {
        let url = try Self.long(filler: 20 << 20)
        defer { try? FileManager.default.removeItem(at: url) }
        var asked = 0
        let decoder = AC4Decoder(url: url, transportPID: 0x102)
        #expect(throws: CancellationError.self) {
            try NetworkPlaybackCache.cancellingReads(when: { asked += 1; return asked > 3 }) { try decoder.open() }
        }
        #expect(!decoder.isOpen)

        let bytes = [UInt8](try Data(contentsOf: url))
        let whole = try #require(AC4TransportStream.index({ Array(bytes[Int($0)..<min(bytes.count, Int($0) + $1)]) }, size: Int64(bytes.count), pid: 0x102))
        #expect(whole.frames == 2 * Self.frames.count)
        // Reads fail half-way: no index, rather than the first half as if it were all.
        let failing: AC4TransportStream.Reader = { offset, count in
            offset > Int64(bytes.count / 2) ? nil : Array(bytes[Int(offset)..<min(bytes.count, Int(offset) + count)])
        }
        #expect(AC4TransportStream.index(failing, size: Int64(bytes.count), pid: 0x102) == nil)
    }

    @Test("A seek in a transport stream gives what a straight decode gives")
    func seek() throws {
        let ts = try Self.write(TSMux.mux([[.init(pid: 0x102, marking: .dvb, language: nil, frames: Self.frames)]]).flatMap { $0 }, "ts")
        let straight = try Self.decode(ts)
        let probed = try SourceOpener.probe(ts)
        let plan = OutputPlan(mode: .pcm, deviceSampleRate: 48_000, decodedSampleRate: 48_000, physicalBitDepth: 32,
                              channels: probed.format.channels, dsdConvertedToPCM: false, reason: "")
        let decoder = try SourceOpener.decoder(for: probed, plan: plan, item: PlayableItem(url: ts))
        for at in [0, 9_000, 20_000] {
            try decoder.seek(to: AVAudioFramePosition(at))
            let rest = try PeakGuardTests.readAll(decoder, chunk: 4096)
            for c in rest.indices { #expect(rest[c] == Array(straight[c][at...]), "seek to \(at)") }
        }
    }

    /// A sync frame the decoder can't play: a TOC at `rateIndex`, I-frame, then filler.
    static func dummy(_ sequence: Int, rateIndex: Int) -> [UInt8] {
        var bits: [Int] = [1, 0]                                    // bitstream_version 2
        bits += (0..<10).map { sequence >> (9 - $0) & 1 }           // sequence_counter
        bits += [0, 1] + (0..<4).map { rateIndex >> (3 - $0) & 1 } + [1]   // no wait frames, 48 kHz, rate, I-frame
        var toc = [UInt8](repeating: 0xA5, count: 60)
        for (i, b) in bits.enumerated() { toc[i / 8] = toc[i / 8] & ~(0x80 >> UInt8(i % 8)) | UInt8(b) << (7 - UInt8(i % 8)) }
        return [0xAC, 0x40, 0, UInt8(toc.count)] + toc
    }

    @Test("A stream the decoder can't take says AC-4, and the frame rate when that is why")
    func refusal() throws {
        for (rate, words) in [(3, "Dolby AC-4 · 29.97 fps"), (2, "Dolby AC-4")] {
            let frames = (0..<10).map { Self.dummy($0, rateIndex: rate) }
            let ts = try Self.write(TSMux.mux([[.init(pid: 0x40, marking: .registration, language: nil, frames: frames)]]).flatMap { $0 }, "ts")
            #expect(AC4TransportStream.tracks(at: ts).count == 1)
            do {
                _ = try SourceOpener.probe(ts)
                Issue.record("opened")
            } catch {
                #expect(error.localizedDescription == "This file can't be played (\(words)).", "\(error.localizedDescription)")
            }
        }
    }

    /// Walks the raw stream an index describes: whole sync frames, back to back, to its end.
    static func checkFrames(_ index: AC4TransportStream.Index, _ read: AC4TransportStream.Reader) -> Bool {
        guard let bytes = index.read(0, Int(index.length), from: read), bytes.count == Int(index.length) else { return false }
        var i = 0, n = 0
        while i < bytes.count {
            guard let size = AC4TransportStream.FrameAssembler.frameSize(bytes, at: i), i + size <= bytes.count else { return false }
            i += size
            n += 1
        }
        return n == index.frames
    }

    @Test("Fuzz: damaged lengths, counters, flags and tables never crash the reader, and it only ever hands out whole frames")
    func fuzz() throws {
        let clean = TSMux.mux([[.init(pid: 0x100, marking: .dvb, language: "eng", frames: Self.frames)],
                               [.init(pid: 0x200, marking: .registration, language: "fra", frames: Self.frames)]], perPES: 3).flatMap { $0 }
        var seed: UInt64 = 0x5EED_AC40
        func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed >> 33 }
        var opened = 0
        for round in 0..<3_000 {
            var b = clean
            switch round % 5 {
            case 0:  // random bytes overwritten
                for _ in 0..<(1 + Int(next() % 40)) { b[Int(next()) % b.count] = UInt8(truncatingIfNeeded: next()) }
            case 1:  // header fields: adaptation lengths, PES and section lengths, pointers
                for _ in 0..<(1 + Int(next() % 10)) {
                    let packet = Int(next()) % (b.count / 188) * 188
                    b[packet + [3, 4, 5, 8, 9, 10, 12][Int(next() % 7)]] = UInt8(truncatingIfNeeded: next())
                }
            case 2:  // cut anywhere, start and end
                let start = Int(next()) % b.count
                b = Array(b[start..<max(start, b.count - Int(next()) % 5000)])
            case 3:  // bytes inserted or removed
                let at = Int(next()) % b.count
                if next() % 2 == 0 { b.insert(contentsOf: (0..<Int(next() % 300)).map { _ in UInt8(truncatingIfNeeded: next()) }, at: at) }
                else { b.removeSubrange(at..<min(b.count, at + Int(next() % 300))) }
            default:  // noise with sync bytes at the packet stride
                b = (0..<(188 * 40)).map { $0 % 188 == 0 ? 0x47 : UInt8(truncatingIfNeeded: next()) }
            }
            let read: AC4TransportStream.Reader = { offset, count in
                guard offset >= 0, offset <= Int64(b.count) else { return nil }
                return Array(b[Int(offset)..<min(b.count, Int(offset) + count)])
            }
            for track in AC4TransportStream.tracks(read, size: Int64(b.count)) {
                #expect(track.pid >= 0 && track.pid < 0x2000)
                if let index = AC4TransportStream.index(read, size: Int64(b.count), pid: track.pid) {
                    #expect(Self.checkFrames(index, read), "round \(round)")
                    opened += 1
                }
            }
        }
        #expect(opened > 100)
        // And through the decoder, a few of the damaged files must open or fail cleanly.
        for round in 0..<20 {
            var b = clean
            for _ in 0..<(1 + round) { b[Int(next()) % b.count] = UInt8(truncatingIfNeeded: next()) }
            let ts = try Self.write(b, "ts")
            _ = try? Self.decode(ts, stream: 0x1_0100)
        }
    }
}
