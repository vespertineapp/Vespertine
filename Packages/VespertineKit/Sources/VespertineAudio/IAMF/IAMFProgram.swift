// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

struct IAMFError: LocalizedError, CustomStringConvertible {
    let description: String
    init(_ detail: String) { description = "Eclipsa Audio (IAMF) — " + detail }
    var errorDescription: String? { description }
}

func requireIAMF(_ condition: Bool, _ detail: String) throws {
    if !condition { throw IAMFError(detail) }
}

/// All offsets are relative to one immutable, bounded file snapshot. A child cannot
/// read beyond its parent even when a length prefix is larger than the whole file.
struct IAMFReader {
    let data: Data
    var pos: Int
    let end: Int
    var remaining: Int { end - pos }

    init(_ data: Data) {
        self.data = data
        pos = data.startIndex
        end = data.endIndex
    }

    mutating func take(_ n: Int) throws -> Data {
        try requireIAMF(n >= 0 && n <= remaining, "Truncated field or invalid size")
        defer { pos += n }
        return data[pos..<(pos + n)]
    }

    mutating func byte() throws -> Int {
        guard pos < end else { throw IAMFError("Truncated field") }
        defer { pos += 1 }
        return Int(data[pos])
    }

    mutating func uint(_ n: Int) throws -> Int {
        try take(n).reduce(0) { $0 << 8 | Int($1) }
    }

    mutating func signed() throws -> Int {
        Int(Int16(bitPattern: UInt16(try uint(2))))
    }

    mutating func leb(_ limit: Int = 0xffff_ffff) throws -> Int {
        var value = 0
        for i in 0..<8 {
            let b = try byte()
            value |= (b & 127) << (i * 7)
            if b < 128 {
                try requireIAMF(value <= limit, "Integer exceeds IAMF limit")
                return value
            }
        }
        throw IAMFError("Unterminated LEB128")
    }

    mutating func string() throws -> String {
        let start = pos
        while pos - start < 128 {
            if try byte() == 0, let s = String(data: data[start..<(pos - 1)], encoding: .utf8) { return s }
        }
        throw IAMFError("Invalid label")
    }

    mutating func fourCC() throws -> String { String(decoding: try take(4), as: UTF8.self) }
}

struct IAMFCodec {
    let name: String
    let samples, rate, bits: Int
    let little: Bool
    let cookie: Data
    private(set) var preSkip: Int?
    /// Frames to decode before a seek target: the negated roll distance.
    let preroll: Int
    var lossy: Bool { name == "Opus" || name == "AAC" }

    init(_ reader: inout IAMFReader) throws {
        let id = try reader.fourCC()
        samples = try reader.leb(8192)
        try requireIAMF(samples > 0, "Empty frame")
        let roll = try reader.signed()
        try requireIAMF(roll <= 0, "Positive roll distance")
        preroll = -roll
        let config = try reader.take(reader.remaining)
        var r = IAMFReader(config)
        switch id {
        case "ipcm":
            name = "LPCM"
            let order = try r.byte()
            little = order == 1
            bits = try r.byte()
            rate = try r.uint(4)
            try requireIAMF(order < 2 && [16, 24, 32].contains(bits) && roll == 0, "Unsupported PCM format")
            cookie = Data()
        case "Opus":
            name = "Opus"
            little = false
            bits = 0
            rate = 48000
            try requireIAMF(try r.byte() == 1, "Unsupported Opus version")
            _ = try r.byte() // The element's coupling determines the actual channel count.
            preSkip = try r.uint(2)
            try requireIAMF(roll == -((3840 + samples - 1) / samples) && preSkip != 0, "Opus roll distance or pre-skip")
            _ = try r.uint(4)
            try requireIAMF(try r.uint(3) == 0 && [120, 240, 480, 960, 1920, 2880].contains(samples), "Unsupported Opus frame")
            cookie = Data()
        case "fLaC":
            try requireIAMF(roll == 0, "FLAC roll distance")
            name = "FLAC"
            little = false
            try requireIAMF(try r.byte() & 127 == 0 && r.uint(3) == 34, "Missing FLAC STREAMINFO")
            let info = try r.take(34)
            var s = IAMFReader(info)
            _ = try s.take(10)
            let word = try s.uint(4)
            rate = word >> 12
            bits = ((word >> 4) & 31) + 1
            try requireIAMF([16, 24, 32].contains(bits), "FLAC bit depth")
            cookie = info
        case "mp4a":
            try requireIAMF(roll == -1, "AAC roll distance")
            name = "AAC"
            bits = 0
            little = false
            // ISO 14496-1 DecoderConfigDescriptor, AAC-LC AudioSpecificConfig.
            func size(_ r: inout IAMFReader) throws -> Int {
                var result = 0
                for _ in 0..<4 {
                    let b = try r.byte()
                    result = result * 128 + (b & 127)
                    if b < 128 { return result }
                }
                throw IAMFError("AAC descriptor size")
            }
            try requireIAMF(try r.byte() == 4 && size(&r) == r.remaining && r.byte() == 64 && r.byte() == 21, "AAC descriptor")
            _ = try r.take(11)
            try requireIAMF(try r.byte() == 5 && size(&r) == 2, "AAC config size")
            let asc = try r.uint(2)
            let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
            let index = (asc >> 7) & 15
            try requireIAMF(index < rates.count && asc >> 11 == 2 && asc & 127 == 16 && samples == 1024, "Requires AAC-LC")
            rate = rates[index]
            cookie = Data([UInt8(asc >> 8), UInt8(asc & 255)])
        default: throw IAMFError("Unknown codec")
        }
        try requireIAMF((8000...192000).contains(rate) && r.remaining == 0, "Unsupported codec configuration")
    }
}

struct IAMFLayer {
    let layout, streams, pairs: Int
    let recon: Bool
    let flags, gain: Int
}

struct IAMFElement {
    let codec: Int
    let ids, widths: [Int]
    var layers: [IAMFLayer] = []
    var scene: [[Float]] = []
    var objects = 0
    var demix: Int?
    var recon: Int?
    var mode = 0
    var weight = 0
}

struct IAMFLoudness {
    let system, integrated, peak: Int
    let truePeak: Int?
    let anchors: [Int: Int]
}

struct IAMFMix {
    struct Submix {
        let elements: [(id: Int, gain: IAMFGain)]
        let output: IAMFGain
        let layouts: [IAMFLoudness]
    }
    let id: Int
    let labels: [String]
    let submixes: [Submix]
    let positions: [Int: [IAMFPosition]]
    let positionIDs: [Int: Int]
    let tags: [String: String]
}

struct IAMFUnit {
    let start: Int
    var trim = 0
    var tail = 0
    /// Logical bytes from the first to the last audio frame OBU of this unit.
    var span = 0..<0
    var params: [Int: [IAMFSegment]] = [:]
    var elapsed: [Int: Int] = [:]
}

struct IAMFProgram {
    /// About 5.8 hours of 20 ms frames. The index costs well under 100 bytes per unit.
    static let unitLimit = 1 << 20
    static let obuLimit = 24 << 20
    static let spanLimit = 16 << 20
    let stream: IAMFStream
    private(set) var rate = 0
    private(set) var frames = 0
    private(set) var samples = 0
    private(set) var codecs: [Int: IAMFCodec] = [:]
    private(set) var elements: [Int: IAMFElement] = [:]
    private(set) var mixes: [IAMFMix] = []
    private(set) var units: [IAMFUnit] = []
    private(set) var tags: [String: String] = [:]
    private var definitions: [Int: IAMFDefinition] = [:]
    private var streams: [Int: (codec: Int, width: Int)] = [:]
    private var segmentCount = 0
    private var profile = 0
    private var unknownCodecs: Set<Int> = []
    private var excluded: [Int: String] = [:]
    private var mixIDs: Set<Int> = []

    init(_ input: Data) throws { try self.init(IAMFMemoryBytes(input)) }

    init(_ bytes: IAMFBytes) throws {
        try requireIAMF(bytes.count >= 8, "Empty file")
        var boundaries: [Int]?
        var movieTiming: IAMFMovie?
        if try bytes.read(0..<1)[0] >> 3 == 31 {
            stream = try IAMFStream(bytes, extents: [(0, bytes.count)])
        } else {
            let movie = try IAMFMovie(bytes)
            stream = try IAMFStream(bytes, prefix: movie.prefix, extents: movie.extents)
            tags = movie.tags
            boundaries = movie.boundaries
            movieTiming = movie
        }
        let end = stream.count
        var position = 0
        var unit = IAMFUnit(start: 0)
        var seen = Set<Int>()
        var sequence = false
        var occurrences = [Int: Int]()
        var hasTiming = false
        var count = 0
        while position < end {
            let obu = try IAMFOBU(stream, at: position, limit: end)
            position = obu.end
            let kind = obu.kind, header = obu.header
            count += 1
            try requireIAMF(count <= Self.obuLimit && (sequence || kind == 31), "Invalid sequence or too many OBUs")
            if header & 4 != 0 {
                try requireIAMF(kind <= 2 || kind == 31, "Redundant audio data")
                continue
            }
            if kind <= 2 || kind == 31 {
                try requireIAMF(units.isEmpty && seen.isEmpty && obu.size <= 65536, "Sequence change or oversized descriptor")
            }
            if obu.audio {
                let frame = try obu.frame(stream)
                let id = frame.id, trim = frame.trim, tail = frame.tail
                if mixes.isEmpty { throw IAMFError(excluded.values.sorted().first ?? "No supported presentation") }
                guard let substream = streams[id], !seen.contains(id) else {
                    throw IAMFError("Missing, duplicate or unknown substream")
                }
                // Keep the packet boundary of excluded elements. Their codec,
                // payload and timing can never supply samples to a selected mix.
                let size = frame.packet.count
                if substream.width > 0 {
                    guard let codec = codecs[substream.codec] else { throw IAMFError("Missing packet codec") }
                    try requireIAMF(trim + tail <= samples && size > 0, "Invalid audio trim or empty packet")
                    if codec.name == "LPCM" {
                        try requireIAMF(size == samples * substream.width * (codec.bits / 8), "PCM packet length")
                    } else {
                        try requireIAMF(size <= 131072, "Oversized compressed packet")
                    }
                    if hasTiming {
                        try requireIAMF(trim == unit.trim && tail == unit.tail, "Inconsistent substream trims")
                    }
                    hasTiming = true
                    unit.trim = trim
                    unit.tail = tail
                }
                if seen.isEmpty { unit.span = obu.start..<obu.end }
                unit.span = unit.span.lowerBound..<obu.end
                try requireIAMF(unit.span.count <= Self.spanLimit, "Oversized temporal unit")
                seen.insert(id)
                if seen.count == streams.count {
                    try requireIAMF(units.count < Self.unitLimit, "Too many temporal units")
                    if let boundaries {
                        try requireIAMF(units.count < boundaries.count && position <= boundaries[units.count], "MP4 temporal unit length")
                        let sampleEnd = boundaries[units.count]
                        while position < sampleEnd {
                            let reserved = try IAMFOBU(stream, at: position, limit: end)
                            try requireIAMF((24...30).contains(reserved.kind), "Extra MP4 audio data")
                            position = reserved.end
                        }
                        try requireIAMF(position == sampleEnd, "Reserved OBU crosses MP4 sample")
                    }
                    units.append(unit)
                    frames += samples - unit.trim - unit.tail
                    hasTiming = false
                    seen.removeAll(keepingCapacity: true)
                    var following = IAMFUnit(start: frames)
                    for (key, block) in unit.params {
                        let elapsed = (unit.elapsed[key] ?? 0) + samples
                        if let end = block.last?.range.upperBound, elapsed < end {
                            segmentCount += block.count
                            try requireIAMF(segmentCount <= 500_000, "Excessive parameter span")
                            following.params[key] = block
                            following.elapsed[key] = elapsed
                        }
                    }
                    unit = following
                }
                continue
            }
            guard kind <= 4 || kind == 31 else { continue } // length-delimited metadata and reserved OBUs
            try requireIAMF(obu.size <= 1 << 20, "Oversized parameter block")
            var b = IAMFReader(try stream.peek(obu.payload..<obu.end))
            if header & 1 != 0 { _ = try b.take(b.leb()) }
            switch kind {
            case 31:
                try requireIAMF(try !sequence && b.fourCC() == "iamf", "Unsupported sequence profile")
                profile = try b.byte()
                try requireIAMF(profile <= 5, "Unsupported sequence profile")
                let additional = try b.byte()
                if additional <= 5 { profile = max(profile, additional) }
                sequence = true
            case 0:
                let id = try b.leb()
                try requireIAMF(codecs.count + unknownCodecs.count < 16 && codecs[id] == nil && !unknownCodecs.contains(id),
                                "Duplicate or excess codec")
                var check = b
                if !["ipcm", "fLaC", "Opus", "mp4a"].contains(try check.fourCC()) {
                    unknownCodecs.insert(id)
                    continue
                }
                let codec = try IAMFCodec(&b)
                try requireIAMF(rate == 0 || (rate == codec.rate && samples == codec.samples), "Mixed sampling grids")
                rate = codec.rate
                samples = codec.samples
                codecs[id] = codec
            case 1: try element(&b)
            case 2: try mix(&b, optional: header & 2 != 0)
            case 3:
                let id = try b.leb()
                guard let definition = definitions[id] else { continue } // not used by these presentations
                try requireIAMF(unit.params[id] == nil && seen.isEmpty, "Repeated or late parameter")
                occurrences[id, default: 0] += 1
                let segments = try definition.block(&b, samples: samples, rate: rate)
                segmentCount += segments.count
                try requireIAMF(segmentCount <= 500_000, "Too many automation segments")
                unit.params[id] = segments
            default:
                try requireIAMF(seen.isEmpty && unit.params.count == unit.elapsed.count, "Incomplete temporal unit")
            }
        }
        if let boundaries { try requireIAMF(units.count == boundaries.count, "Missing MP4 sample") }
        if profile < 3 {
            try requireIAMF(occurrences.values.allSatisfy { $0 == units.count }, "Incomplete parameter timeline")
        }
        let initial = units.prefix(while: { $0.start == 0 }).reduce(0) { $0 + $1.trim }
        for codec in codecs.values {
            if let skip = codec.preSkip { try requireIAMF(skip == initial, "Opus pre-skip differs from OBU trim") }
        }
        if let movie = movieTiming {
            try requireIAMF(movie.timescale == rate && movie.durations.count == units.count, "IAMF media timescale or sample count")
            for (duration, unit) in zip(movie.durations, units) {
                // A fully discarded last packet may retain its nominal duration.
                let discarded = unit.tail == samples && unit.start == frames && duration == samples
                try requireIAMF(discarded || duration == samples - unit.tail, "MP4 duration differs from OBU trim")
            }
            if let edit = movie.editStart { try requireIAMF(initial == edit, "MP4 edit differs from OBU trim") }
            if let duration = movie.editDuration {
                let expected = Double(frames) * Double(movie.movieScale) / Double(rate)
                try requireIAMF(abs(expected - Double(duration)) < 1, "MP4 edit cuts audio")
            }
        }
        try requireIAMF(frames > 0 && seen.isEmpty && unit.params.isEmpty && !mixes.isEmpty, "Missing mix or incomplete audio")
    }

    /// Re-read one unit's coded packets, checking them against the index.
    func packets(_ unit: IAMFUnit) throws -> [Int: Data] {
        let bytes = try stream.read(unit.span)
        let local = try IAMFStream(IAMFMemoryBytes(bytes), extents: [(0, bytes.count)])
        var result = [Int: Data]()
        var position = 0
        while position < bytes.count {
            let obu = try IAMFOBU(local, at: position, limit: bytes.count)
            position = obu.end
            if !obu.audio || obu.header & 4 != 0 { continue }
            let frame = try obu.frame(local)
            guard let stream = streams[frame.id], result[frame.id] == nil else { throw IAMFError("File changed while playing") }
            if stream.width > 0 {
                try requireIAMF(frame.trim == unit.trim && frame.tail == unit.tail, "File changed while playing")
                result[frame.id] = bytes.subdata(in: frame.packet)
            } else {
                result[frame.id] = Data()
            }
        }
        try requireIAMF(result.count == streams.count, "File changed while playing")
        return result
    }

    private mutating func definition(_ r: inout IAMFReader, type: Int, layers: [Int] = []) throws -> Int {
        let id = try r.leb()
        let def = try IAMFDefinition(&r, type: type, layers: layers)
        try requireIAMF(definitions.count < 256 && (definitions[id] == nil || definitions[id] == def), "Conflicting parameter definitions")
        definitions[id] = def
        return id
    }

    private mutating func element(_ r: inout IAMFReader) throws {
        let id = try r.leb(), kind = try r.byte() >> 5, cid = try r.leb()
        try requireIAMF(elements[id] == nil && excluded[id] == nil && elements.count + excluded.count < 32 &&
                        (codecs[cid] != nil || unknownCodecs.contains(cid)), "Invalid element or codec ID")
        let count = try r.leb(32)
        try requireIAMF(count > 0 && streams.count + count <= 64, "Substream limit")
        let ids = try (0..<count).map { _ in try r.leb() }
        for stream in ids {
            try requireIAMF(streams[stream] == nil, "Duplicate substream ID")
            streams[stream] = (cid, 0)
        }
        if unknownCodecs.contains(cid) { excluded[id] = "Unknown element codec"; return }
        if kind > 2 || (kind == 2 && profile < 3) { excluded[id] = "Reserved audio element"; return }
        var widths = [Int]()
        var layers = [IAMFLayer]()
        var scene = [[Float]]()
        var demix: Int?, recon: Int?
        var mode = 0, weight = 0
        for _ in 0..<(try r.leb(2)) {
            let type = try r.leb()
            switch type {
            case 1:
                demix = try definition(&r, type: 1)
                mode = try r.byte() >> 5
                weight = try r.byte() >> 4
                try requireIAMF(mode & 3 != 3 && weight <= 10, "Invalid demixing mode")
            case 2: recon = try definition(&r, type: 2)
            case 10...: _ = try r.take(r.leb())
            default: throw IAMFError("Unsupported element parameter")
            }
        }
        switch kind {
        case 0:
            let n = try r.byte() >> 5
            try requireIAMF((1...6).contains(n), "Invalid layer count")
            for index in 0..<n {
                let flags = try r.byte(), m = try r.byte(), pairs = try r.byte()
                let mask = flags & 8 == 0 ? 0 : try r.byte() >> 2
                let gain = flags & 8 == 0 ? 0 : try r.signed()
                var layout = flags >> 4
                if layout == 15 && index == 0 { layout = 16 + (try r.byte()) }
                if !(layout <= 8 || (16...35).contains(layout)) {
                    excluded[id] = "Unsupported speaker layer \(layout)"
                    return
                }
                try requireIAMF(m > 0 && pairs <= m && m <= count, "Channel group dimensions")
                widths += (0..<m).map { $0 < pairs ? 2 : 1 }
                layers.append(IAMFLayer(layout: layout, streams: m, pairs: pairs, recon: flags & 4 != 0, flags: mask, gain: gain))
            }
            if let recon { definitions[recon]?.layers = layers.indices.filter { layers[$0].recon } }
        case 1:
            let coding = try r.leb()
            if coding > 1 { excluded[id] = "Unknown ambisonics mode"; return }
            let projection = coding == 1
            let c = try r.byte(), n = try r.byte(), pairs = projection ? try r.byte() : 0
            try requireIAMF(n == count && pairs <= n && n + pairs <= c && [1, 4, 9, 16, 25].contains(c), "Invalid ambisonics dimensions")
            widths = (0..<n).map { $0 < pairs ? 2 : 1 }
            scene = Array(repeating: [Float](repeating: 0, count: c), count: n + pairs)
            if projection {
                for i in scene.indices {
                    for j in 0..<c { scene[i][j] = Float(try r.signed()) / 32768 }
                }
            } else {
                for j in 0..<c {
                    let i = try r.byte()
                    if i == 255 { continue }
                    try requireIAMF(i < n, "Ambisonics map index")
                    scene[i][j] = 1
                }
            }
        case 2:
            try requireIAMF(profile >= 3 && count == 1 && demix == nil && recon == nil, "Object substream or profile")
            var config = IAMFReader(try r.take(r.leb()))
            let objects = try config.byte()
            try requireIAMF(objects == 1 || objects == 2, "Unsupported object count")
            widths = [objects]
        default: throw IAMFError("Reserved audio element")
        }
        try requireIAMF(widths.count == count && r.remaining == 0, "Element length or channel count")
        for (i, stream) in ids.enumerated() {
            streams[stream] = (cid, widths[i])
        }
        elements[id] = IAMFElement(codec: cid, ids: ids, widths: widths, layers: layers, scene: scene,
                                   objects: kind == 2 ? widths[0] : 0, demix: demix, recon: recon, mode: mode, weight: weight)
    }

    private mutating func gain(_ r: inout IAMFReader) throws -> IAMFGain {
        let id = try definition(&r, type: 0)
        return IAMFGain(id: id, level: try r.signed())
    }

    private mutating func mix(_ r: inout IAMFReader, optional: Bool) throws {
        let id = try r.leb(), count = try r.leb(32)
        try requireIAMF(mixIDs.count < 32 && mixIDs.insert(id).inserted, "Duplicate or excess presentation")
        for _ in 0..<count { _ = try r.string() }
        let labels = try (0..<count).map { _ in try r.string() }
        var subs = [IAMFMix.Submix]()
        var positions = [Int: [IAMFPosition]]()
        var positionIDs = [Int: Int]()
        let subCount = try r.leb(16)
        if subCount == 0 { return }
        for _ in 0..<subCount {
            var tracks: [(Int, IAMFGain)] = []
            for _ in 0..<(try r.leb(32)) {
                let element = try r.leb()
                if excluded[element] != nil { return }
                try requireIAMF(elements[element] != nil && !tracks.contains { $0.0 == element }, "Unknown or repeated element")
                for _ in 0..<count { _ = try r.string() }
                let rendering = try r.byte()
                try requireIAMF(profile != 0 || rendering >> 6 < 2, "Simple profile headphone mode")
                let size = try r.leb()
                var extensionData = IAMFReader(try r.take(size))
                var offset = 0
                let objects = elements[element]?.objects ?? 0
                if profile >= 3 && (size > 0 || objects > 0) {
                    let params = try extensionData.leb()
                    try requireIAMF(params == (objects == 0 ? 0 : 1), "Object position definition count")
                    if objects > 0 {
                        let type = try extensionData.leb()
                        try requireIAMF((objects == 1 ? 3...5 : 6...8).contains(type), "Unsupported object position type")
                        positionIDs[element] = try definition(&extensionData, type: type)
                        positions[element] = try (0..<objects).map { _ in try IAMFPosition(&extensionData, type: type) }
                    }
                    if rendering & 32 != 0 {
                        let kind = try extensionData.byte()
                        offset = try extensionData.signed()
                        if kind == 1 {
                            let minimum = try extensionData.signed(), maximum = try extensionData.signed()
                            try requireIAMF(minimum <= 0 && maximum >= 0, "Invalid element gain range")
                        } else { try requireIAMF(kind == 0, "Unknown element gain offset") }
                    }
                }
                var elementGain = try gain(&r)
                elementGain.offset = offset
                tracks.append((element, elementGain))
            }
            let output = try gain(&r)
            var layouts = [IAMFLoudness]()
            for _ in 0..<(try r.leb(32)) {
                let flag = try r.byte(), info = try r.byte()
                let system = flag >> 6 == 2 ? (flag >> 2) & 15 : -1
                let level = try r.signed(), peak = try r.signed()
                let truePeak = info & 1 == 0 ? nil : try r.signed()
                var anchors: [Int: Int] = [:]
                if info & 2 != 0 {
                    for _ in 0..<(try r.byte()) {
                        let key = try r.byte()
                        try requireIAMF(anchors[key] == nil, "Repeated loudness anchor")
                        anchors[key] = try r.signed()
                    }
                }
                if info & 252 != 0 { _ = try r.take(r.leb()) }
                layouts.append(IAMFLoudness(system: system, integrated: level, peak: peak, truePeak: truePeak, anchors: anchors))
            }
            try requireIAMF(!tracks.isEmpty && !layouts.isEmpty, "Empty submix")
            subs.append(.init(elements: tracks, output: output, layouts: layouts))
        }
        try requireIAMF(!subs.isEmpty && subs.count <= 2 && (subs.count == 1 || profile >= 3), "Invalid submix count for profile")
        let ids = subs.flatMap { $0.elements.map(\.id) }
        try requireIAMF(Set(ids).count == ids.count && (profile > 0 || ids.count <= 1) &&
                        (profile != 1 || ids.count <= 2), "Invalid element count for profile")
        var tags = [String: String]()
        if r.remaining > 0 {
            for _ in 0..<(try r.byte()) {
                let key = try r.string()
                tags[key.lowercased()] = try r.string()
            }
        }
        if optional {
            let size = try r.leb()
            try requireIAMF(size >= 2, "Short optional mix fields")
            _ = try r.take(size)
        }
        try requireIAMF(r.remaining == 0, "Extended mix presentation")
        mixes.append(.init(id: id, labels: labels, submixes: subs, positions: positions, positionIDs: positionIDs, tags: tags))
    }
}
