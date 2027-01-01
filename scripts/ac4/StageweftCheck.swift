// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Client
import Stageweft
import VespertineAC4

@main
struct StageweftCheck {
    typealias Engine = Stageweft.Decoder
    typealias Bridge = StageweftPlayback
    typealias Source = Engine.Source

    static func check(_ directory: URL, _ name: String, index: Int, layout: Engine.Layout, columns: [Int]) throws {
        let url = directory.appendingPathComponent(name)
        let original = name == "swap" ? directory.appendingPathComponent("dual") : url
        let engine = try Engine(source: Source(file: original, container: .sync), tables: directory,
                                selection: .index(UInt32(index)), layout: layout)
        guard let bridge = try Bridge(source: Source(file: url, container: .sync), tables: directory,
                                      presentation: index, wide: layout == .nineOneSix, estimateIMS: false)
        else { fatalError("Cannot open \(name)") }
        precondition(bridge.columns == columns && bridge.decoder.frames == engine.frames)
        precondition(bridge.isScene == (layout != .native))
        var truth = [Float](repeating: 0, count: Int(engine.frames) * engine.channels)
        let decoded = try engine.read(into: &truth)
        precondition(decoded == engine.frames && truth.contains { $0 != 0 })
        let planes = columns.map { _ in UnsafeMutablePointer<Float>.allocate(capacity: 997) }
        defer { planes.forEach { $0.deallocate() } }
        func read(at position: Int) throws -> Int {
            let count = try planes.withUnsafeBufferPointer { try bridge.read(into: $0.baseAddress!, frames: 997) }
            precondition(count == min(997, decoded - position))
            for (channel, column) in columns.enumerated() {
                for i in 0..<count {
                    precondition(planes[channel][i] == truth[(position + i) * engine.channels + column])
                }
            }
            return count
        }
        var at = 0
        while true {
            let n = try read(at: at)
            if n == 0 { break }
            at += n
        }
        for position in [decoded / 2, 0, 7777, decoded - 1, decoded] {
            try bridge.seek(to: UInt64(position))
            _ = try read(at: position)
        }
        print("Verified \(name) · \(columns.count) columns · \(decoded) frames · 5 exact seeks")
    }

    // Read the same planar feeds as the player, including the channel reorder.
    static func checkMotion(_ scene: Bridge, wide: Bool) throws {
        var roles: [Engine.Speaker] = [.left, .right, .center, .lfe, .backLeft, .backRight,
            .sideLeft, .sideRight, .topFrontLeft, .topFrontRight, .topBackLeft, .topBackRight]
        if wide { roles += [.wideLeft, .wideRight, .topSideLeft, .topSideRight] }
        precondition(scene.isScene && scene.speakers == roles)
        precondition(scene.decoder.frames == 30_720 && scene.decoder.sampleRate == 48_000)
        let planes = roles.map { _ in UnsafeMutablePointer<Float>.allocate(capacity: 997) }
        defer { planes.forEach { $0.deallocate() } }
        func read() throws -> Int {
            try planes.withUnsafeBufferPointer { try scene.read(into: $0.baseAddress!, frames: 997) }
        }
        var samples = [[Float]](repeating: [], count: roles.count)
        while true {
            let count = try read()
            precondition(count == min(997, 30_720 - samples[0].count))
            if count == 0 { break }
            for channel in roles.indices {
                samples[channel].append(contentsOf: UnsafeBufferPointer(start: planes[channel], count: count))
            }
        }
        precondition(samples.allSatisfy { $0.count == 30_720 && $0.allSatisfy(\.isFinite) })
        func rms(_ channel: Int, _ start: Int) -> Float {
            (samples[channel][start..<(start + 2048)].reduce(0) { $0 + $1 * $1 } / 2048).squareRoot()
        }
        for channel in [0, 1, 3, 4, 5, 7, 8, 9] {
            for start in [8192, 20_480] {
                precondition((0.03...0.055).contains(rms(channel, start)))
            }
        }
        for channel in roles.indices where channel == 6 || channel == 10 || channel >= 12 {
            precondition(samples[channel].allSatisfy { $0 == 0 })
        }
        precondition(rms(2, 8192) > 0.03 && rms(11, 8192) == 0)
        precondition(rms(2, 14_336) > 0.01 && rms(11, 14_336) > 0.01)
        precondition(rms(2, 20_480) == 0 && rms(11, 20_480) > 0.03)
        precondition(samples[11].firstIndex(where: { $0 != 0 }) == 15_360)

        try scene.seek(to: 15_300)
        let count = try read()
        precondition(count == 997)
        for channel in roles.indices {
            let block = UnsafeBufferPointer(start: planes[channel], count: count)
            precondition(block.elementsEqual(samples[channel][15_300..<16_297]))
        }
        print("Verified A-JOC · \(roles.count) speakers · 30720 frames · centre to top back right · exact seek")
    }

    static func main() throws {
        precondition(linked_probe() == 1)
        precondition(check_client() == 1)
        // Both API families must remain usable in one Swift target.
        let _: (OpaquePointer, UInt64) -> Bool = vac4_seek
        let _: (OpaquePointer) -> Void = vac4_close
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fixture = URL(fileURLWithPath: CommandLine.arguments[2])
        // Inspection needs no tables. Only use ETSI data to play this fixture.
        let tracks = try Engine.presentations(in: Source(file: fixture, container: .sync))
        precondition(tracks.first?.ajoc == true && tracks.first?.objects == 8)
        if let path = ProcessInfo.processInfo.environment["VESPERTINE_STAGEWEFT_TABLES"], !path.isEmpty {
            let tables = URL(fileURLWithPath: path, isDirectory: true)
            for wide in [false, true] {
                guard let scene = try Bridge(source: Source(file: fixture, container: .sync), tables: tables,
                                             presentation: nil, wide: wide, estimateIMS: false)
                else { fatalError("A-JOC preflight failed") }
                try checkMotion(scene, wide: wide)
            }
        }
        let native: [Engine.Speaker] = [.left, .right, .center, .sideLeft, .sideRight,
            .topFrontLeft, .topFrontRight, .backLeft, .backRight, .topBackLeft, .topBackRight, .lfe]
        let sparse = Bridge.route(native, active: 0xe7f, scene: false)
        precondition(sparse?.columns == [0, 1, 2, 11, 3, 4, 5, 6, 9, 10])
        let height = Bridge.route(native, active: 0x87f, scene: false)
        precondition(height?.speakers.suffix(2) == [.topSideLeft, .topSideRight])
        precondition(Bridge.route([.left, .left], active: 3, scene: false) == nil)
        precondition(Bridge.route([.screenRight], active: 1, scene: false) == nil)
        let dual = try Source(file: directory.appendingPathComponent("dual"), container: .sync)
        for (index, estimate) in [(0, true), (7, false)] {
            let skipped = try Bridge(source: dual, tables: directory, presentation: index, wide: true, estimateIMS: estimate)
            precondition(skipped == nil)
        }
        var cancelled = false
        let data = try Data(contentsOf: directory.appendingPathComponent("mono-13"))
        let source = try Source(size: UInt64(data.count), container: .sync, cancelled: { cancelled }) { at, buffer in
            data.copyBytes(to: buffer, from: Int(at)..<(Int(at) + buffer.count))
        }
        guard let cancellable = try Bridge(source: source, tables: directory, presentation: nil, wide: false, estimateIMS: false)
        else { fatalError("Cannot open mono-13") }
        cancelled = true
        do {
            try cancellable.seek(to: 20_000)
            fatalError("An interrupted seek succeeded")
        } catch let error as Stageweft.DecoderError {
            precondition(error.code == 14 && cancellable.decoder.progress.position == 0)
        }
        cancelled = false
        try cancellable.seek(to: 20_000)
        precondition(cancellable.decoder.progress.position == 20_000)
        try check(directory, "mono-3", index: 0, layout: .native, columns: [0])
        try check(directory, "swap", index: 1, layout: .native, columns: [0, 1, 2, 5, 3, 4])
        try check(directory, "direct", index: 0, layout: .sevenOneFour,
                  columns: [0, 1, 2, 3, 6, 7, 4, 5, 8, 9, 10, 11])
        try check(directory, "direct", index: 0, layout: .nineOneSix,
                  columns: [0, 1, 2, 3, 6, 7, 4, 5, 10, 11, 14, 15, 8, 9, 12, 13])
    }
}
