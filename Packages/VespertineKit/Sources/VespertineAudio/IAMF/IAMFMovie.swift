// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// ISO BMFF demux for one self-contained IAMF track. Use sample offsets, never
/// search mdat for sync bytes. IAMF carries its own trims even inside an edit.
/// Only moov and moof boxes are read whole. Samples stay in the file as extents.
struct IAMFMovie {
    static let sampleLimit = 1 << 20
    static let boxLimit = 64 << 20
    /// The configuration OBUs, then one extent per sample.
    let prefix: Data
    let extents: [(offset: Int, length: Int)]
    let tags: [String: String]
    let boundaries: [Int]
    let editStart: Int?
    let durations: [Int]
    let timescale: Int
    let editDuration: Int?
    let movieScale: Int

    private struct Box {
        let name: String
        let offset: Int
        let body: Data

        func children(skip: Int = 0) throws -> [Box] {
            var r = IAMFReader(body)
            _ = try r.take(skip)
            var boxes = [Box]()
            while r.remaining > 0 {
                let offset = r.pos
                var size = try r.uint(4)
                let name = String(data: try r.take(4), encoding: .isoLatin1) ?? ""
                if size == 1 { size = try r.uint(8) }
                else if size == 0 { size = r.end - offset }
                let header = r.pos - offset
                try requireIAMF(size >= header && boxes.count < 16384, "Invalid MP4 box")
                boxes.append(Box(name: name, offset: offset, body: try r.take(size - header)))
            }
            return boxes
        }

        func child(_ name: String, skip: Int = 0) throws -> Box {
            let matches = try children(skip: skip).filter { $0.name == name }
            guard matches.count == 1 else { throw IAMFError("Expected one MP4 \(name)") }
            return matches[0]
        }

        func reader(skip: Int = 0) throws -> IAMFReader {
            var r = IAMFReader(body)
            _ = try r.take(skip)
            return r
        }
    }

    init(_ data: Data) throws { try self.init(IAMFMemoryBytes(data)) }

    init(_ bytes: IAMFBytes) throws {
        // Top-level boxes by header only. mdat bodies are never read here.
        var top = [Box](), media = [Range<Int>]()
        var position = 0, held = 0, boxes = 0
        let fileEnd = bytes.count
        while position < fileEnd {
            let head = try bytes.read(position..<min(fileEnd, position + 16))
            var r = IAMFReader(head)
            var size = try r.uint(4)
            let name = String(data: try r.take(4), encoding: .isoLatin1) ?? ""
            if size == 1 { size = try r.uint(8) } else if size == 0 { size = fileEnd - position }
            let header = r.pos
            boxes += 1
            try requireIAMF(size >= header && size <= fileEnd - position && boxes <= 4 * Self.sampleLimit, "Invalid MP4 box")
            if name == "mdat" {
                media.append((position + header)..<(position + size))
            } else if name == "moov" || name == "moof" {
                held += size - header
                try requireIAMF(held <= Self.boxLimit, "Oversized MP4 movie or fragment boxes")
                top.append(Box(name: name, offset: position, body: try bytes.read((position + header)..<(position + size))))
            }
            position += size
        }
        let moovs = top.filter { $0.name == "moov" }
        guard moovs.count == 1 else { throw IAMFError("Expected one MP4 moov") }
        let moov = moovs[0]
        let track = try moov.child("trak")
        func scale(_ box: Box) throws -> Int {
            var r = try box.reader()
            let version = try r.byte()
            try requireIAMF(version <= 1, "Unknown time header version")
            _ = try r.take(version == 1 ? 19 : 11)
            let value = try r.uint(4)
            try requireIAMF((1...1_000_000_000).contains(value), "Invalid MP4 timescale")
            return value
        }
        movieScale = try scale(moov.child("mvhd"))
        timescale = try scale(track.child("mdia").child("mdhd"))
        let table = try track.child("mdia").child("minf").child("stbl")
        let entry = try table.child("stsd").children(skip: 8)
        try requireIAMF(entry.count == 1 && entry[0].name == "iamf", "Requires one IAMF sample entry")
        var config = try entry[0].child("iacb", skip: 28).reader()
        try requireIAMF(try config.byte() == 1, "Unknown iacb version")
        let length = try config.leb(1 << 20)
        try requireIAMF(length == config.remaining, "Invalid iacb descriptor length")
        let descriptors = Data(try config.take(length))
        var last = 0
        var region = 0
        var ends = [Int]()
        var samples = [(offset: Int, length: Int)]()
        var logical = descriptors.count
        func sample(_ offset: Int, _ bytes: Int) throws {
            while region < media.count && offset >= media[region].upperBound { region += 1 }
            try requireIAMF(region < media.count && offset >= last && offset >= media[region].lowerBound &&
                            bytes > 0 && bytes <= media[region].upperBound - offset && ends.count < Self.sampleLimit,
                            "Sample outside media data or out of order")
            last = offset + bytes
            samples.append((offset, bytes))
            logical += bytes
            ends.append(logical)
        }

        try requireIAMF(try !table.children().contains { $0.name == "ctts" }, "Composition offsets in audio")
        var timing = try table.child("stts").reader(skip: 4)
        let timeRows = try timing.uint(4)
        try requireIAMF(timeRows <= Self.sampleLimit && timing.remaining == 8 * timeRows, "MP4 duration table")
        var ticks = [Int]()
        var timeline = 0
        for _ in 0..<timeRows {
            let number = try timing.uint(4), duration = try timing.uint(4)
            try requireIAMF(number > 0 && number <= Self.sampleLimit - ticks.count, "MP4 duration count")
            ticks += repeatElement(duration, count: number)
            timeline += duration * number
        }
        var sizes = try table.child("stsz").reader(skip: 4)
        let fixed = try sizes.uint(4), n = try sizes.uint(4)
        try requireIAMF(n == ticks.count, "MP4 duration and sample counts differ")
        if n > 0 {
            var chunks = try table.child("stsc").reader(skip: 4)
            let rows = try chunks.uint(4)
            try requireIAMF(rows > 0 && rows <= n, "Invalid chunk table")
            var runs = [(Int, Int)]()
            for _ in 0..<rows {
                let first = try chunks.uint(4), count = try chunks.uint(4)
                try requireIAMF(try first > (runs.last?.0 ?? 0) && count > 0 && count <= n && chunks.uint(4) == 1, "Invalid chunk")
                runs.append((first, count))
            }
            let wide = try table.children().contains { $0.name == "co64" }
            var offsets = try table.child(wide ? "co64" : "stco").reader(skip: 4)
            let total = try offsets.uint(4)
            try requireIAMF(total > 0 && total <= n && runs[0].0 == 1, "Invalid chunk count")
            var run = 0
            for chunk in 1...total {
                var offset = try offsets.uint(wide ? 8 : 4)
                if run + 1 < rows && runs[run + 1].0 == chunk { run += 1 }
                for _ in 0..<runs[run].1 {
                    let bytes = fixed == 0 ? try sizes.uint(4) : fixed
                    try sample(offset, bytes)
                    offset = last
                }
            }
            try requireIAMF(ends.count == n && sizes.remaining == 0, "MP4 sample count")
        }

        var origin = 0
        let fragments = top.filter { $0.name == "moof" }
        if !fragments.isEmpty {
            var defaults = try moov.child("mvex").child("trex").reader(skip: 4)
            let trackID = try defaults.uint(4)
            _ = try defaults.take(4)
            let defaultDuration = try defaults.uint(4)
            let defaultSize = try defaults.uint(4)
            for fragment in fragments {
                let traf = try fragment.child("traf")
                var h = try traf.child("tfhd").reader()
                let flags = try h.uint(4)
                try requireIAMF(try h.uint(4) == trackID, "Fragment track ID")
                let base = flags & 1 == 0 ? fragment.offset : try h.uint(8)
                try requireIAMF(base >= 0 && base <= fileEnd, "Fragment base offset")
                if flags & 2 != 0 { try requireIAMF(try h.uint(4) == 1, "Fragment changes sample entry") }
                if let box = try traf.children().first(where: { $0.name == "tfdt" }) {
                    var time = try box.reader()
                    let version = try time.uint(4)
                    try requireIAMF(version == 0 || version == 1 << 24, "Fragment time version")
                    let stamp = try time.uint(version == 0 ? 4 : 8)
                    if ends.isEmpty { origin = stamp }
                    try requireIAMF(stamp >= origin && origin >= 0 && stamp - origin == timeline,
                                    "Discontinuous fragment timeline")
                }
                let duration = flags & 8 == 0 ? defaultDuration : try h.uint(4)
                let size = flags & 16 == 0 ? defaultSize : try h.uint(4)
                var offset = base
                for box in try traf.children() where box.name == "trun" {
                    var run = try box.reader()
                    let options = try run.uint(4), count = try run.uint(4)
                    try requireIAMF(count <= Self.sampleLimit && options & 0x800 == 0, "Unsupported fragment timing")
                    if options & 1 != 0 { offset = base + Int(Int32(bitPattern: UInt32(try run.uint(4)))) }
                    if options & 4 != 0 { _ = try run.take(4) }
                    for _ in 0..<count {
                        let span = options & 256 == 0 ? duration : try run.uint(4)
                        ticks.append(span)
                        timeline += span
                        let bytes = options & 512 == 0 ? size : try run.uint(4)
                        if options & 1024 != 0 { _ = try run.take(4) }
                        try sample(offset, bytes)
                        offset = last
                    }
                    try requireIAMF(run.remaining == 0, "Fragment length")
                }
            }
        }
        if let edit = try track.children().first(where: { $0.name == "edts" }) {
            var r = try edit.child("elst").reader()
            let version = try r.uint(4)
            try requireIAMF(try (version == 0 || version == 1 << 24) && r.uint(4) == 1, "Complex edit list")
            let duration = try r.uint(version == 0 ? 4 : 8)
            try requireIAMF(duration >= 0, "MP4 edit duration")
            editDuration = duration == 0 ? nil : duration
            editStart = try r.uint(version == 0 ? 4 : 8)
            try requireIAMF(try r.uint(4) == 65536, "Non-unit edit speed")
        } else { editStart = nil; editDuration = nil }
        // Some muxers put the edit offset in the first decode timestamp too.
        // It is still the same initial trim and must only be applied once.
        try requireIAMF(origin == 0 || origin == editStart, "Unexpected fragment start")
        durations = ticks
        try requireIAMF(!ends.isEmpty, "Empty MP4")
        prefix = descriptors
        extents = samples
        boundaries = ends
        var metadata = [String: String]()
        let names = ["©nam": "title", "©ART": "artist", "©alb": "album", "aART": "album_artist",
                     "©day": "date", "©gen": "genre", "©wrt": "composer", "©cmt": "comment"]
        if let list = try? moov.child("udta").child("meta").child("ilst", skip: 4) {
            for tag in try list.children() {
                guard let value = try? tag.child("data").body, (8...4104).contains(value.count) else { continue }
                if tag.name == "trkn" || tag.name == "disk" {
                    // A damaged number item loses only that tag.
                    var numbers = IAMFReader(value.dropFirst(8))
                    guard (try? numbers.take(2)) != nil, let id = try? numbers.uint(2), let total = try? numbers.uint(2) else { continue }
                    if id > 0 { metadata[tag.name == "trkn" ? "track" : "disc"] = "\(id)/\(total)" }
                } else if let key = names[tag.name] {
                    metadata[key] = String(data: value.dropFirst(8), encoding: .utf8)
                }
            }
        }
        tags = metadata
    }
}
