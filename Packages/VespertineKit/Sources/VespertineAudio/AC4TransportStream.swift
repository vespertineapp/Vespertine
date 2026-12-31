//
// Vespertine: Dolby AC-4 in MPEG transport streams (.ts, .m2ts): broadcast and IPTV recordings.
// SPDX-License-Identifier: GPL-3.0-or-later
//
// ISO/IEC 13818-1 carries the audio as PES packets on a PID that a programme's PMT lists. ETSI TS 103 190-2 Annex D: the PES
// payload is AC-4 sync frames (ETSI TS 103 190-1 Annex G), the first byte of a PES payload starts a frame, stream_type is 0x06
// and an application standard's descriptor marks the stream as AC-4: DVB's AC-4 descriptor (extension descriptor 0x7F, tag
// extension 0x15) or a registration descriptor "AC-4" (as US broadcast recordings carry).
//
// The frames found are handed to the AC-4 decoder as a raw stream: `Index` maps that stream's bytes back to the file, so
// nothing is copied. Every count and offset in the file is checked before use. A recording can be cut anywhere, lose packets
// or carry wrong continuity counters, so a frame is taken only when it is whole: its size ends on the next frame's sync word
// (or the end of the file), a CRC it carries matches, and its sequence counter follows the frame before (TS 103 190-1
// 4.3.3.2.2). After a break the stream resumes at the next I-frame, as a decoder must; the frames lost are counted, not
// replaced, so what follows plays that much earlier.
//

import Foundation

/// One AC-4 stream of a transport stream, as its programme's PMT lists it.
public struct AC4TransportTrack: Sendable, Hashable {
    public let pid: Int
    public let program: Int
    /// ISO 639-2 code from the stream's language descriptor, lowercased.
    public let language: String?
    /// What `PlayableItem.audioStream` takes for this stream: 65536 + PID, apart from FFmpeg's stream indices.
    public var streamIndex: Int { AC4TransportStream.indexBase + pid }
}

enum AC4TransportStream {
    static let extensions: Set<String> = ["ts", "m2ts", "mts", "m2t"]
    static let indexBase = 0x1_0000

    /// The PID an `audioStream` index stands for, when it is one of ours.
    static func pid(forStream index: Int?) -> Int? {
        // Bits 0-12 the PID, bit 16 this base, bits 17-22 any presentation (see `AC4Presentations`).
        guard let index, index & indexBase != 0, index & ~(indexBase | 0x1FFF | AC4Presentations.mask) == 0,
              index & 0x1FFF != 0x1FFF else { return nil }
        return index & 0x1FFF
    }

    /// Reads up to `count` bytes at `offset`; fewer only at the end, nil on an error.
    typealias Reader = (_ offset: Int64, _ count: Int) -> [UInt8]?

    /// How far into a file the tables are looked for, and the frames that tell a stream's presentations or why it can't play.
    static let tableSearchBytes: Int64 = 32 << 20

    /// Bytes the packet walks on this thread have read from files, for tests to see how much of a file a step reads.
    static var bytesRead: Int64 {
        get { Thread.current.threadDictionary[bytesReadKey] as? Int64 ?? 0 }
        set { Thread.current.threadDictionary[bytesReadKey] = newValue }
    }
    private static let bytesReadKey = "org.szeremeta.vespertine.ac4-ts-bytes-read"

    /// How a walk over the packets ended: at the end (or the limit), because `body` stopped it, or on a read that failed.
    enum Walk { case end, stopped, failed }

    // MARK: Packets

    /// Packet length (188, or 192 with a timestamp first as in .m2ts, or 204 with Reed-Solomon bytes) and where the first
    /// sync byte is: the one with five more at that stride after it.
    static func layout(_ head: [UInt8]) -> (size: Int, first: Int)? {
        for size in [188, 192, 204] {
            for start in 0..<min(size, head.count) where (0..<5).allSatisfy({ k in
                let i = start + k * size
                return i < head.count && head[i] == 0x47
            }) {
                return (size, start)
            }
        }
        return nil
    }

    /// Calls `body` with each 188-byte packet, its file offset, and whether bytes were skipped before it (sync lost).
    /// Stops when `body` returns false, at `limit` bytes, at the end, or when a read fails.
    @discardableResult
    static func forEachPacket(_ read: Reader, size fileSize: Int64, limit: Int64? = nil,
                              _ body: (_ offset: Int64, _ packet: ArraySlice<UInt8>, _ resynced: Bool) -> Bool) -> Walk {
        guard fileSize > 0 else { return .end }
        guard let head = read(0, 204 * 6) else { return .failed }
        guard let (stride, first) = layout(head) else { return .end }
        let end = min(fileSize, limit ?? fileSize)
        let chunk = stride * 8192
        var at = Int64(first)
        var resynced = false
        var buffer: [UInt8] = []
        var bufferStart: Int64 = 0
        while at + 188 <= end {
            // Keep at least five packets ahead in the buffer, for resynchronising.
            if at < bufferStart || at + Int64(stride * 5) > bufferStart + Int64(buffer.count),
               bufferStart + Int64(buffer.count) < end || at < bufferStart {
                guard let more = read(at, Int(min(Int64(chunk), end - at))), !more.isEmpty else { return .failed }
                bytesRead += Int64(more.count)
                buffer = more
                bufferStart = at
            }
            let i = Int(at - bufferStart)
            guard i + 188 <= buffer.count else { return .end }
            if buffer[i] != 0x47 {
                // Lost sync: the next place where three packets in a row start with a sync byte.
                var found: Int?
                var j = i + 1
                while j + 2 * stride < buffer.count {
                    if buffer[j] == 0x47, buffer[j + stride] == 0x47, buffer[j + 2 * stride] == 0x47 { found = j; break }
                    j += 1
                }
                if let found {
                    at = bufferStart + Int64(found)
                } else {
                    // Nothing in this buffer: carry on from its last few packets.
                    let next = bufferStart + Int64(max(i + 1, buffer.count - 2 * stride))
                    if next <= at || bufferStart + Int64(buffer.count) >= end { return .end }
                    at = next
                    buffer = []
                }
                resynced = true
                continue
            }
            if !body(at, buffer[i..<(i + 188)], resynced) { return .stopped }
            resynced = false
            at += Int64(stride)
        }
        return .end
    }

    // MARK: Tables

    /// The AC-4 streams of a file's programmes.
    static func tracks(at url: URL) -> [AC4TransportTrack] {
        guard let file = try? PlaybackFile(forReadingFrom: url), let size = try? file.seekToEnd() else { return [] }
        defer { try? file.close() }
        return tracks({ readFile(file, $0, $1) }, size: Int64(size))
    }

    /// The first whole frame of a file's first AC-4 stream, looked for in its first `tableSearchBytes`.
    static func firstFrame(at url: URL) -> [UInt8]? {
        guard let file = try? PlaybackFile(forReadingFrom: url), let size = try? file.seekToEnd() else { return nil }
        defer { try? file.close() }
        let read: Reader = { readFile(file, $0, $1) }
        guard let pid = tracks(read, size: Int64(size)).first?.pid,
              let index = index(read, size: Int64(size), pid: pid, limit: tableSearchBytes) else { return nil }
        return index.read(0, 64, from: read)
    }

    /// The AC-4 streams of every programme, in PAT then PMT order; [] when there is none (or no PAT/PMT is found).
    static func tracks(_ read: Reader, size: Int64) -> [AC4TransportTrack] {
        var programs: [(number: Int, pid: Int)]?
        var pmts: [Int: [AC4TransportTrack]] = [:]
        var sections = SectionAssembler()
        forEachPacket(read, size: size, limit: tableSearchBytes) { _, packet, resynced in
            if resynced { sections.reset() }
            let pid = Int(packet[packet.startIndex + 1] & 0x1F) << 8 | Int(packet[packet.startIndex + 2])
            let wanted = pid == 0 || (programs?.contains { $0.pid == pid } ?? false)
            guard wanted, let payload = payload(packet) else { return true }
            for section in sections.add(pid: pid, payload: payload.bytes, start: payload.start) {
                if pid == 0, programs == nil, let list = parsePAT(section) {
                    programs = list
                } else if let programs, let (number, list) = parsePMT(section), programs.contains(where: { $0.pid == pid && $0.number == number }) {
                    pmts[number] = list
                }
            }
            // Every programme's PMT read: done.
            if let programs, programs.allSatisfy({ pmts[$0.number] != nil }) { return false }
            return true
        }
        guard let programs else { return [] }
        var seen = Set<Int>()
        return programs.flatMap { pmts[$0.number] ?? [] }.filter { seen.insert($0.pid).inserted }
    }

    /// A packet's payload, after any adaptation field, and whether it starts a PES packet or section. nil: none, or damaged.
    static func payload(_ packet: ArraySlice<UInt8>) -> (bytes: ArraySlice<UInt8>, start: Bool)? {
        let b = packet.startIndex
        guard packet.count == 188, packet[b] == 0x47, packet[b + 1] & 0x80 == 0 else { return nil }
        let control = (packet[b + 3] >> 4) & 3
        guard control & 1 == 1 else { return nil }
        var offset = 4
        if control & 2 != 0 {
            offset += 1 + Int(packet[b + 4])
            guard offset <= 188 else { return nil }
        }
        return (packet[(b + offset)...], packet[b + 1] & 0x40 != 0)
    }

    /// Joins PSI sections (ISO/IEC 13818-1 2.4.4) that span packets, per PID, and checks their CRC.
    struct SectionAssembler {
        private var open: [Int: [UInt8]] = [:]
        mutating func reset() { open = [:] }

        mutating func add(pid: Int, payload: ArraySlice<UInt8>, start: Bool) -> [[UInt8]] {
            var bytes: [UInt8]
            if start {
                guard let pointer = payload.first.map(Int.init), 1 + pointer <= payload.count else { open[pid] = nil; return [] }
                // The bytes before the pointer end a section begun earlier.
                var done: [[UInt8]] = []
                if var earlier = open[pid] {
                    earlier += payload[(payload.startIndex + 1)..<(payload.startIndex + 1 + pointer)]
                    done += Self.complete(&earlier)
                }
                bytes = Array(payload[(payload.startIndex + 1 + pointer)...])
                var rest = bytes
                done += Self.complete(&rest)
                open[pid] = rest.isEmpty ? nil : rest
                return done
            }
            guard var earlier = open[pid] else { return [] }
            earlier += payload
            // A section is at most 4096 bytes (1021 for PAT and PMT).
            guard earlier.count <= 4096 + 188 else { open[pid] = nil; return [] }
            let done = Self.complete(&earlier)
            open[pid] = earlier.isEmpty ? nil : earlier
            return done
        }

        /// Takes whole sections off the front of `bytes`; leaves an unfinished one, or nothing once stuffing (0xFF) begins.
        private static func complete(_ bytes: inout [UInt8]) -> [[UInt8]] {
            var out: [[UInt8]] = []
            while bytes.count >= 3, bytes[0] != 0xFF {
                let length = 3 + (Int(bytes[1] & 0x0F) << 8 | Int(bytes[2]))
                guard length <= 4096, length >= 7 else { bytes = []; break }
                guard bytes.count >= length else { break }
                let section = Array(bytes[0..<length])
                bytes.removeFirst(length)
                if crc32(section) == 0 { out.append(section) }
            }
            if bytes.first == 0xFF { bytes = [] }
            return out
        }
    }

    /// CRC-32 of ISO/IEC 13818-1 Annex A (polynomial 0x04C11DB7, initial 0xFFFFFFFF, no reflection): 0 over a whole section.
    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte) << 24
            for _ in 0..<8 { crc = crc & 0x8000_0000 != 0 ? crc << 1 ^ 0x04C1_1DB7 : crc << 1 }
        }
        return crc
    }

    /// Program number and PMT PID of each programme (number 0 is the network PID, left out).
    static func parsePAT(_ s: [UInt8]) -> [(number: Int, pid: Int)]? {
        guard s.count >= 12, s[0] == 0x00 else { return nil }
        var list: [(Int, Int)] = []
        var i = 8
        while i + 4 <= s.count - 4 {
            let number = Int(s[i]) << 8 | Int(s[i + 1])
            let pid = Int(s[i + 2] & 0x1F) << 8 | Int(s[i + 3])
            if number != 0 { list.append((number, pid)) }
            i += 4
        }
        return list
    }

    /// A programme's number and the AC-4 streams its PMT lists.
    static func parsePMT(_ s: [UInt8]) -> (Int, [AC4TransportTrack])? {
        guard s.count >= 16, s[0] == 0x02 else { return nil }
        let number = Int(s[3]) << 8 | Int(s[4])
        let end = s.count - 4
        let programInfo = Int(s[10] & 0x0F) << 8 | Int(s[11])
        var i = 12 + programInfo
        var tracks: [AC4TransportTrack] = []
        while i + 5 <= end {
            let type = s[i]
            let pid = Int(s[i + 1] & 0x1F) << 8 | Int(s[i + 2])
            let infoLength = Int(s[i + 3] & 0x0F) << 8 | Int(s[i + 4])
            let infoEnd = i + 5 + infoLength
            guard infoEnd <= end else { break }
            var ac4 = false
            var language: String?
            var d = i + 5
            while d + 2 <= infoEnd {
                let tag = s[d], length = Int(s[d + 1])
                let body = d + 2
                guard body + length <= infoEnd else { break }
                switch tag {
                case 0x05 where length >= 4 && Array(s[body..<(body + 4)]) == Array("AC-4".utf8): ac4 = true
                case 0x7F where length >= 1 && s[body] == 0x15: ac4 = true
                case 0x0A where length >= 3:
                    let code = String(decoding: s[body..<(body + 3)], as: UTF8.self).lowercased()
                    if code.allSatisfy({ $0.isLetter && $0.isASCII }) { language = code }
                default: break
                }
                d = body + length
            }
            if ac4, type == 0x06 { tracks.append(AC4TransportTrack(pid: pid, program: number, language: language)) }
            i = infoEnd
        }
        return (number, tracks)
    }

    // MARK: Frames

    /// The AC-4 frames of one PID as a raw stream: its bytes, piece by piece, in the file.
    struct Index {
        /// Where the stream's bytes from `streamOffset` on are, `count` of them, in the file.
        struct Piece { let fileOffset: Int64; let streamOffset: Int64; let count: Int32 }
        private(set) var pieces: [Piece] = []
        private(set) var length: Int64 = 0
        private(set) var frames = 0
        /// Frames left out because they were damaged, incomplete or had lost their predecessor (until the next I-frame). A
        /// lower bound: what follows damage inside a PES packet is left out without telling its frames apart.
        private(set) var droppedFrames = 0
        /// Times the stream broke (lost or damaged packets, a sequence counter that jumps).
        private(set) var breaks = 0

        fileprivate mutating func append(_ map: [(Int64, Int)]) {
            for (offset, count) in map where count > 0 {
                pieces.append(Piece(fileOffset: offset, streamOffset: length, count: Int32(count)))
                length += Int64(count)
            }
            frames += 1
        }
        fileprivate mutating func dropped(_ n: Int = 1) { droppedFrames += n }
        fileprivate mutating func broke() { breaks += 1 }

        /// Reads the raw stream's bytes at `offset` from the file.
        func read(_ offset: Int64, _ count: Int, from file: Reader) -> [UInt8]? {
            guard offset >= 0, count >= 0, offset <= length else { return nil }
            var out: [UInt8] = []
            out.reserveCapacity(min(count, Int(length - offset)))
            // The last piece starting at or before `offset`.
            var lo = 0, hi = pieces.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if pieces[mid].streamOffset <= offset { lo = mid + 1 } else { hi = mid }
            }
            var p = lo - 1
            var at = offset
            while out.count < count, p >= 0, p < pieces.count {
                let piece = pieces[p]
                let skip = at - piece.streamOffset
                let take = min(Int64(piece.count) - skip, Int64(count - out.count))
                if take > 0 {
                    guard let bytes = file(piece.fileOffset + skip, Int(take)), bytes.count == Int(take) else { return nil }
                    out += bytes
                    at += take
                }
                p += 1
            }
            return out
        }
    }

    /// The frames of `pid`, in the first `limit` bytes when given. nil when the PID carries no whole AC-4 frame, or a read
    /// failed (a stream cut short by an error must not play as a shorter song).
    static func index(_ read: Reader, size: Int64, pid: Int, limit: Int64? = nil) -> Index? {
        var assembler = FrameAssembler()
        let walk = forEachPacket(read, size: size, limit: limit) { offset, packet, resynced in
            if resynced { assembler.lost() }
            let b = packet.startIndex
            guard Int(packet[b + 1] & 0x1F) << 8 | Int(packet[b + 2]) == pid else { return true }
            assembler.packet(packet, at: offset)
            return true
        }
        guard walk != .failed else { return nil }
        assembler.finish()
        return assembler.index.frames > 0 ? assembler.index : nil
    }

    /// Turns one PID's packets into whole, checked frames.
    struct FrameAssembler {
        private(set) var index = Index()
        /// Bytes of the PES payload not yet taken as frames, and where each run of them is in the file.
        private var pending: [UInt8] = []
        private var map: [(offset: Int64, count: Int)] = []
        /// Taking payload: false until a PES packet starts (at the beginning, and after packets were lost).
        private var inPES = false
        /// PES header bytes still to skip in the next packets.
        private var headerLeft = 0
        private var headerBytes: [UInt8] = []
        private var lastCounter: Int?
        /// The last packet's payload, to tell a repeated packet from a counter that is merely wrong.
        private var lastPayload: ArraySlice<UInt8> = []
        /// The sequence counter of the last frame taken, nil after a break: the next frame must then be an I-frame.
        private var lastSequence: Int?
        private var started = false

        mutating func lost() {
            if !pending.isEmpty { index.dropped() }
            pending = []; map = []
            inPES = false
            lastCounter = nil
            if started { index.broke() }
            lastSequence = nil
        }

        mutating func packet(_ packet: ArraySlice<UInt8>, at offset: Int64) {
            let b = packet.startIndex
            // transport_error_indicator: the packet is known to be damaged.
            if packet[b + 1] & 0x80 != 0 { lost(); return }
            let control = (packet[b + 3] >> 4) & 3
            let counter = Int(packet[b + 3] & 0x0F)
            var start = 4
            var discontinuity = false
            if control & 2 != 0 {
                let length = Int(packet[b + 4])
                guard 5 + length <= 188 else { lost(); return }
                if length > 0 { discontinuity = packet[b + 5] & 0x80 != 0 }
                start = 5 + length
            }
            guard control & 1 == 1 else { return }
            var payload = packet[(b + start)...]
            // A repeated packet (13818-1 2.4.3.3: same counter, same bytes) adds nothing. Any other gap or repeat in the
            // counter may be lost packets or a muxer that numbers them wrongly: the frame checks below decide.
            if let last = lastCounter, !discontinuity, counter == last, payload.elementsEqual(lastPayload) { return }
            lastCounter = counter
            lastPayload = payload
            if packet[b + 1] & 0x40 != 0 {
                // A new PES packet: whatever is pending must have been whole frames; a part frame left over is damage.
                take(atEnd: true)
                if !pending.isEmpty { index.dropped(); breakStream() }
                pending = []; map = []
                inPES = true
                headerBytes = []
                headerLeft = -1
            }
            guard inPES else { return }
            var fileOffset = offset + Int64(start)
            if headerLeft != 0 {
                // The PES header: 00 00 01, stream_id, length (2), flags (2), header length, then that many bytes.
                let need = headerLeft < 0 ? 9 - headerBytes.count : headerLeft
                let n = min(need, payload.count)
                if headerLeft < 0 {
                    headerBytes += payload.prefix(n)
                    payload = payload.dropFirst(n)
                    fileOffset += Int64(n)
                    guard headerBytes.count == 9 else { return }
                    guard headerBytes[0] == 0, headerBytes[1] == 0, headerBytes[2] == 1, headerBytes[3] == 0xBD,
                          headerBytes[6] & 0xC0 == 0x80 else { inPES = false; return }
                    headerLeft = Int(headerBytes[8])
                    let skip = min(headerLeft, payload.count)
                    payload = payload.dropFirst(skip)
                    fileOffset += Int64(skip)
                    headerLeft -= skip
                } else {
                    payload = payload.dropFirst(n)
                    fileOffset += Int64(n)
                    headerLeft -= n
                }
                if headerLeft != 0 { return }
            }
            guard !payload.isEmpty else { return }
            pending += payload
            map.append((fileOffset, payload.count))
            take(atEnd: false)
            // A frame can't be larger than a PES packet's buffer (131 072 bytes, TS 103 190-2 D.2.4) and a bit.
            if pending.count > 262_144 { index.dropped(); breakStream(); pending = []; map = []; inPES = false }
        }

        mutating func finish() { take(atEnd: true) }

        private mutating func breakStream() {
            if started { index.broke() }
            lastSequence = nil
        }

        /// Takes whole frames off the front of `pending`. A frame is whole when the bytes after it start the next frame,
        /// or, at the end of a PES packet or the file (`atEnd`), when it ends exactly there.
        private mutating func take(atEnd: Bool) {
            var used = 0
            while pending.count - used >= 4 {
                guard let size = Self.frameSize(pending, at: used) else {
                    // Not a frame where one must start: the rest of this PES packet is lost.
                    index.dropped(); breakStream()
                    used = pending.count
                    inPES = false
                    break
                }
                let next = used + size
                if next > pending.count { break }
                if !atEnd || next < pending.count {
                    // Followed by more: it must be the next frame's sync word.
                    guard next + 2 <= pending.count else { break }
                    guard pending[next] == 0xAC, pending[next + 1] & 0xFE == 0x40 else {
                        index.dropped(); breakStream()
                        used = pending.count
                        inPES = false
                        break
                    }
                }
                accept(from: used, count: size)
                used = next
            }
            if used > 0 { consume(used) }
        }

        /// The whole sync frame's length at `at` (sync word, size, payload, any CRC), or nil when the bytes there aren't one.
        static func frameSize(_ b: [UInt8], at i: Int) -> Int? {
            guard i + 4 <= b.count, b[i] == 0xAC, b[i + 1] & 0xFE == 0x40 else { return nil }
            var header = 4
            var size = Int(b[i + 2]) << 8 | Int(b[i + 3])
            if size == 0xFFFF {
                guard i + 7 <= b.count else { return nil }
                size = Int(b[i + 4]) << 16 | Int(b[i + 5]) << 8 | Int(b[i + 6])
                header = 7
            }
            guard size > 0, size <= 0xFF_FFFF else { return nil }
            return header + size + (b[i + 1] == 0x41 ? 2 : 0)
        }

        private mutating func accept(from start: Int, count: Int) {
            let frame = Array(pending[start..<(start + count)])
            // A CRC that doesn't match (0xAC41 frames, TS 103 190-1 G.4.2): damaged.
            if frame[1] == 0x41 {
                guard crc16(Array(frame[2..<(count - 2)]) + Array(frame[(count - 2)...])) == 0 else {
                    index.dropped(); breakStream(); return
                }
            }
            guard let toc = DolbyAC4.tocHeader(frame) else { index.dropped(); breakStream(); return }
            // TS 103 190-1 4.3.3.2.2: the counter goes up by one, wraps from 1020 to 1, or follows a splice (0).
            if let last = lastSequence {
                let follows = toc.sequence == last + 1 || (toc.sequence == 1 && last == 1020) || (last == 0 && toc.sequence != 0)
                if !follows { breakStream() }
            }
            // At the start and after a break, only an I-frame can be decoded.
            guard lastSequence != nil || toc.iframe else {
                if started { index.dropped() }
                return
            }
            started = true
            lastSequence = toc.sequence
            // The frame's bytes, by where they are in the file.
            var pieces: [(Int64, Int)] = []
            var skip = start, left = count
            for run in map {
                if skip >= run.count { skip -= run.count; continue }
                let n = min(run.count - skip, left)
                pieces.append((run.offset + Int64(skip), n))
                left -= n
                skip = 0
                if left == 0 { break }
            }
            index.append(pieces)
        }

        /// Drops the first `count` bytes of `pending` and of `map`.
        private mutating func consume(_ count: Int) {
            pending.removeFirst(count)
            var left = count
            while left > 0, let first = map.first {
                if first.count <= left { left -= first.count; map.removeFirst() } else {
                    map[0] = (first.offset + Int64(left), first.count - left)
                    left = 0
                }
            }
        }
    }

    /// CRC-16 of TS 103 190-1 G.4.2 (polynomial 0x8005, initial 0, no reflection): 0 over the protected bytes and the CRC word.
    static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? crc << 1 ^ 0x8005 : crc << 1 }
        }
        return crc
    }
}

extension DolbyAC4 {
    /// The start of a raw sync frame's TOC (TS 103 190-1 4.2.1): sequence counter, frame rate index and whether it is an I-frame.
    static func tocHeader(_ b: [UInt8]) -> (sequence: Int, frameRateIndex: Int, iframe: Bool)? {
        guard b.count >= 4, b[0] == 0xAC, b[1] & 0xFE == 0x40 else { return nil }
        var bit = (b[2] == 0xFF && b[3] == 0xFF ? 7 : 4) * 8
        func read(_ n: Int) -> Int? {
            var v = 0
            for _ in 0..<n {
                guard bit / 8 < b.count else { return nil }
                v = v << 1 | Int(b[bit / 8] >> (7 - bit % 8)) & 1
                bit += 1
            }
            return v
        }
        guard let version = read(2) else { return nil }
        if version == 3 {
            // variable_bits(2)
            var guardCount = 0
            while true {
                guard read(2) != nil, let more = read(1) else { return nil }
                guardCount += 1
                if more == 0 || guardCount > 8 { break }
            }
        }
        // sequence_counter, b_wait_frames [wait_frames, br_code], fs_index, frame_rate_index, b_iframe_global.
        guard let sequence = read(10), let wait = read(1) else { return nil }
        if wait == 1 {
            guard let frames = read(3) else { return nil }
            if frames > 0, read(2) == nil { return nil }
        }
        guard read(1) != nil, let rate = read(4), let iframe = read(1) else { return nil }
        return (sequence, rate, iframe == 1)
    }
}
