// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Random access to a file's bytes. The player reads through its normal file access,
/// so network copies block on missing ranges and honour read cancellation.
protocol IAMFBytes: AnyObject {
    var count: Int { get }
    /// Exactly `range`, or an error. Never called with more than `IAMFStream.largestRead` bytes.
    func read(_ range: Range<Int>) throws -> Data
}

/// Bytes already in memory (tests and small fixtures).
final class IAMFMemoryBytes: IAMFBytes {
    private let data: Data
    init(_ data: Data) { self.data = data }
    var count: Int { data.count }
    func read(_ range: Range<Int>) throws -> Data {
        try requireIAMF(range.lowerBound >= 0 && range.upperBound <= data.count, "Read outside file")
        return data.subdata(in: (data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound))
    }
}

/// The OBU sequence as one logical byte range: an in-memory prefix (an MP4's
/// configuration OBUs) followed by file extents (the whole file, or MP4 samples).
/// Only a small read window is kept. Payloads are read when they are needed.
final class IAMFStream {
    static let window = 1 << 20
    static let largestRead = 32 << 20
    let bytes: IAMFBytes
    let count: Int
    private let prefix: Data
    /// Logical start, file offset and length of each extent, in logical order.
    private let starts: [Int]
    private let offsets: [Int]
    private let lengths: [Int]
    private var cache = Data()
    private var cached = 0..<0

    init(_ bytes: IAMFBytes, prefix: Data = Data(), extents: [(offset: Int, length: Int)]) throws {
        self.bytes = bytes
        self.prefix = Data(prefix)
        var starts = [Int](), offsets = [Int](), lengths = [Int]()
        starts.reserveCapacity(extents.count)
        var logical = prefix.count
        for extent in extents {
            try requireIAMF(extent.offset >= 0 && extent.length > 0 && extent.length <= bytes.count - extent.offset, "Extent outside file")
            if let last = offsets.last, last + lengths[lengths.count - 1] == extent.offset {
                lengths[lengths.count - 1] += extent.length // contiguous samples
            } else {
                starts.append(logical)
                offsets.append(extent.offset)
                lengths.append(extent.length)
            }
            logical += extent.length
        }
        self.starts = starts
        self.offsets = offsets
        self.lengths = lengths
        count = logical
    }

    /// Logical bytes in `range`, read through a window for sequential scanning.
    func peek(_ range: Range<Int>) throws -> Data {
        try requireIAMF(range.lowerBound >= 0 && range.upperBound <= count, "Truncated stream")
        if range.count > Self.window / 4 { return try read(range) }
        if !(cached.lowerBound <= range.lowerBound && range.upperBound <= cached.upperBound) {
            cached = range.lowerBound..<min(count, range.lowerBound + Self.window)
            cache = try read(cached)
        }
        let base = range.lowerBound - cached.lowerBound
        return cache.subdata(in: base..<(base + range.count))
    }

    /// Logical bytes in `range`, read directly.
    func read(_ range: Range<Int>) throws -> Data {
        try requireIAMF(range.lowerBound >= 0 && range.upperBound <= count && range.count <= Self.largestRead, "Read outside stream")
        var result = Data()
        result.reserveCapacity(range.count)
        var position = range.lowerBound
        if position < prefix.count {
            let end = min(range.upperBound, prefix.count)
            result.append(prefix.subdata(in: position..<end))
            position = end
        }
        // The last extent starting at or before the position.
        var lo = 0, hi = starts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid] <= position { lo = mid + 1 } else { hi = mid }
        }
        var index = lo - 1
        while position < range.upperBound {
            try requireIAMF(index >= 0 && index < starts.count, "Read outside stream")
            let inside = position - starts[index]
            let take = min(range.upperBound - position, lengths[index] - inside)
            if take > 0 {
                let chunk = try bytes.read((offsets[index] + inside)..<(offsets[index] + inside + take))
                try requireIAMF(chunk.count == take, "File changed or ended early")
                result.append(chunk)
                position += take
            }
            index += 1
        }
        return result
    }
}

/// One OBU header at a logical position.
struct IAMFOBU {
    let header, kind: Int
    let start, payload, end: Int

    init(_ stream: IAMFStream, at position: Int, limit: Int) throws {
        var r = IAMFReader(try stream.peek(position..<min(limit, position + 9)))
        header = try r.byte()
        kind = header >> 3
        let size = try r.leb(8 << 20)
        start = position
        payload = position + r.pos
        try requireIAMF(size <= limit - payload, "Truncated field or invalid size")
        end = payload + size
    }

    var size: Int { end - payload }
    var audio: Bool { (5...23).contains(kind) }

    /// Audio frame fields: substream ID, trims and the coded packet's logical range.
    func frame(_ stream: IAMFStream) throws -> (id: Int, trim: Int, tail: Int, packet: Range<Int>) {
        var cursor = payload
        func leb(_ limit: Int = 0xffff_ffff) throws -> Int {
            var r = IAMFReader(try stream.peek(cursor..<min(end, cursor + 8)))
            let value = try r.leb(limit)
            cursor += r.pos
            return value
        }
        let trimmed = header & 2 != 0
        let tail = trimmed ? try leb(8192) : 0
        let trim = trimmed ? try leb(8192) : 0
        if header & 1 != 0 {
            let skip = try leb()
            try requireIAMF(skip <= end - cursor, "Truncated field or invalid size")
            cursor += skip
        }
        let id = kind == 5 ? try leb() : kind - 6
        return (id, trim, tail, cursor..<end)
    }
}
