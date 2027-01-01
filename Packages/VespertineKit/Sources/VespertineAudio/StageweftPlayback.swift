// SPDX-License-Identifier: GPL-3.0-or-later
#if canImport(Stageweft)
import Foundation
import Stageweft

/// Worker-side bridge. Keep this independent of Core Audio so the same
/// routing, seeking and transfer code can be exercised on Linux.
final class StageweftPlayback {
    typealias Speaker = Stageweft.Decoder.Speaker
    typealias Source = Stageweft.Decoder.Source

    /// The TOC is useful even before the numeric tables are installed.
    static var canInspect: Bool {
        ProcessInfo.processInfo.environment["VESPERTINE_STAGEWEFT_TABLES"] != ""
    }

    static var tables: URL? {
        let directory: URL
        if let path = ProcessInfo.processInfo.environment["VESPERTINE_STAGEWEFT_TABLES"] {
            guard !path.isEmpty else { return nil }
            directory = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
            directory = base.appendingPathComponent("Vespertine/Stageweft", isDirectory: true)
        }
        return FileManager.default.isReadableFile(atPath: directory.appendingPathComponent("books").path) ? directory : nil
    }

    let decoder: Stageweft.Decoder
    let track: Stageweft.Decoder.Presentation
    let speakers: [Speaker]
    let columns: [Int]
    private var scratch: [Float] = []
    var isScene: Bool { track.ajoc || track.directObjects }
    var compatibleStereo: Bool { track.version == 2 }

    // Vespertine's scene order keeps 7.1.4 as a prefix of 9.1.6.
    // Native 5.1 puts LFE last. A 5.1.4 bed can occupy 12 columns.
    static func route(_ carrier: [Speaker], active: UInt32, scene: Bool) -> (speakers: [Speaker], columns: [Int])? {
        let order: [Speaker] = [.left, .right, .center, .lfe, .backLeft, .backRight, .sideLeft, .sideRight,
                                .topFrontLeft, .topFrontRight, .topBackLeft, .topBackRight,
                                .wideLeft, .wideRight, .topSideLeft, .topSideRight, .backCenter]
        guard !carrier.isEmpty, carrier.count <= 24, active > 0, active >> carrier.count == 0 else { return nil }
        var map: [Speaker: Int] = [:]
        for (column, role) in carrier.enumerated() where active & (1 << column) != 0 {
            guard order.contains(role), map.updateValue(column, forKey: role) == nil else { return nil }
        }
        if !scene, carrier.contains(.topFrontLeft), carrier.contains(.topBackLeft),
           (map[.topFrontLeft] != nil) != (map[.topBackLeft] != nil) {
            // A single pair in the 7.X.4 carrier is at the sides overhead.
            let front = map[.topFrontLeft] != nil
            map[.topSideLeft] = map.removeValue(forKey: front ? .topFrontLeft : .topBackLeft)
            map[.topSideRight] = map.removeValue(forKey: front ? .topFrontRight : .topBackRight)
        }
        let speakers = order.filter { map[$0] != nil }
        guard speakers.count == active.nonzeroBitCount else { return nil }
        if scene {
            guard [12, 16].contains(carrier.count), speakers == Array(order.prefix(carrier.count)) else { return nil }
        }
        return (speakers, speakers.compactMap { map[$0] })
    }

    init?(source: Source, tables: URL, presentation: Int?, wide: Bool, estimateIMS: Bool) throws {
        let available = try Stageweft.Decoder.presentations(in: source)
        guard let chosen = available.first(where: { presentation == nil ? $0.enabled : Int($0.index) == presentation }),
              chosen.enabled, !chosen.multiPID else { return nil }
        let render = chosen.ajoc || chosen.directObjects
        // Keep the existing estimated-IMS path when the user requested it.
        if !render, estimateIMS, chosen.version == 2 || chosen.preVirtualized { return nil }
        let layout: Stageweft.Decoder.Layout = render ? (wide ? .nineOneSix : .sevenOneFour) : .native
        let selection: Stageweft.Decoder.Selection
        // Some packagers mark every MP4 sample but the first as dependent. The frames say which ones really are,
        // so they win. Without a conflict this changes nothing.
        var options: Stageweft.Decoder.Options = source.container == .mp4 ? [.repairSync] : []
        if chosen.version == 2 {
            guard source.container == .mp4, !render, available.count == 1 else { return nil }
            selection = .index(0)
            options.insert(.stereoDescription)
        } else if let id = chosen.id, available.filter({ $0.enabled && $0.id == id }).count == 1 {
            // Follow the same language across TOC reordering.
            selection = .id(id)
        } else {
            selection = .index(chosen.index)
        }
        var controls = Stageweft.Decoder.Playback()
        controls.seekPoints = render ? 2 : 4
        let engine = try Stageweft.Decoder(source: source, tables: tables, selection: selection,
                                           layout: layout, options: options, playback: controls)
        guard engine.frames <= UInt64(Int64.max), !render || engine.sampleRate == 48_000,
              let route = Self.route(engine.speakers, active: engine.activeColumnMask, scene: render),
              try engine.prepare(frames: 4096) else { return nil }
        decoder = engine
        track = chosen
        speakers = route.speakers
        columns = route.columns
    }

    func seek(to frame: UInt64) throws {
        let previous = decoder.progress.position
        try decoder.seek(to: frame)
        do {
            if frame < decoder.frames { try decoder.prepare(frames: 4096) }
        } catch {
            try? decoder.seek(to: previous)
            throw error
        }
    }

    func read(into planes: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int) throws -> Int {
        precondition((1...32_768).contains(frames))
        let needed = frames * decoder.channels
        if scratch.count < needed { scratch = .init(repeating: 0, count: needed) }
        let count = try scratch.withUnsafeMutableBufferPointer {
            try decoder.read(into: UnsafeMutableBufferPointer(rebasing: $0[..<needed]))
        }
        // Stageweft already returns full-scale float PCM. Each destination
        // takes a named column, with no second gain or quantization step.
        for (output, column) in columns.enumerated() {
            let plane = planes[output]
            for i in 0..<count { plane[i] = scratch[i * decoder.channels + column] }
        }
        return count
    }
}
#endif
