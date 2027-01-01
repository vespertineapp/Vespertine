//
// Vespertine: choosing an AC-4 presentation. A presentation is picked through the audio-stream index other multi-stream files
// use; picking the first is the default's exact samples, picking one the stream lacks is refused as AC-4, and the listing never
// crashes on damaged streams. Real streams with several presentations are checked only with `VESPERTINE_AC4_DIR`: each listed
// version must decode, the default must be the first one listed, and different presentations must not be the same audio.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Dolby AC-4 presentations", .serialized)
struct AC4PresentationTests {
    static let env = ProcessInfo.processInfo.environment

    @Test("A presentation's audio-stream index names it, and a transport stream's PID beside it; other indices pick nothing")
    func indices() {
        for p in 0..<AC4Presentations.limit {
            let plain = AC4Presentations.stream(pid: nil, presentation: p)
            #expect(AC4Presentations.presentation(forStream: plain) == p)
            #expect(AC4TransportStream.pid(forStream: plain) == nil)
            let ts = AC4Presentations.stream(pid: 0x1FFE, presentation: p)
            #expect(AC4Presentations.presentation(forStream: ts) == p)
            #expect(PlayableItem(url: URL(fileURLWithPath: "/test.ts"), audioStream: ts).hasExplicitAC4Presentation)
            #expect(PlayableItem(url: URL(fileURLWithPath: "/test.ac4"), audioStream: plain).hasExplicitAC4Presentation)
            #expect(AC4TransportStream.pid(forStream: ts) == 0x1FFE)
        }
        #expect(AC4TransportStream.pid(forStream: 0x1_0100) == 0x100)
        #expect(AC4Presentations.presentation(forStream: 0x1_0100) == nil)
        // FFmpeg's own stream numbers, a null PID, stray bits, negatives.
        for other in [nil, -1, 0, 1, 7, 0x1_1FFF, 0x80_0000, 1 << 23 | 1 << 17, Int.max, Int.min] {
            #expect(AC4Presentations.presentation(forStream: other) == nil)
            #expect(AC4TransportStream.pid(forStream: other) == nil)
        }
    }

    @Test("Picking the first presentation plays the default's samples, raw or in a transport stream; one the stream lacks is refused")
    func pick() throws {
        let raw = AC4TransportTests.fixture
        let listed = AC4Decoder.presentations(url: raw)
        #expect(listed.map(\.index) == [0])
        // One presentation: nothing to choose, so no versions.
        #expect(SourceInspector.ac4PresentationStreams(in: raw).isEmpty)
        let expected = try AC4TransportTests.decode(raw)
        #expect(try AC4TransportTests.decode(raw, stream: AC4Presentations.stream(pid: nil, presentation: 0)) == expected)
        Self.refused(raw, stream: AC4Presentations.stream(pid: nil, presentation: 1))
        // Sent whole, a receiver would play the one it prefers: a picked one is never offered to the link.
        let rates: [Double] = [48_000, 192_000, 768_000]
        #expect(try SourceOpener.probe(raw, ac4Rates: rates).ac4Carrier != nil)
        #expect(try SourceOpener.probe(raw, audioStream: AC4Presentations.stream(pid: nil, presentation: 0), ac4Rates: rates).ac4Carrier == nil)

        let packets = TSMux.mux([[.init(pid: 0x102, marking: .dvb, language: "eng", frames: AC4TransportTests.frames)]])
        let ts = try AC4TransportTests.write(packets.flatMap { $0 }, "ts")
        #expect(AC4Decoder.presentations(url: ts, transportPID: 0x102).map(\.index) == [0])
        #expect(try AC4TransportTests.decode(ts, stream: AC4Presentations.stream(pid: 0x102, presentation: 0)) == expected)
        Self.refused(ts, stream: AC4Presentations.stream(pid: 0x102, presentation: 1))
    }

    @Test("A transport stream with one other stream keeps that stream at the file's location when its AC-4 is listed beside it")
    func plainStream() throws {
        // Dolby Digital beside AC-4: before AC-4 was listed, the file was that one stream's track, at the file's location.
        let ac3 = [UInt8](try Data(contentsOf: Bundle.module.url(forResource: "dolby-digital-tones.ac3", withExtension: nil, subdirectory: "Fixtures")!))
        let ac4 = AC4TransportTests.frames
        let pieces = (0..<ac4.count).map { i in Array(ac3[(ac3.count * i / ac4.count)..<(ac3.count * (i + 1) / ac4.count)]) }
        let packets = TSMux.mux([[.init(pid: 0x101, marking: .ac3, language: nil, frames: pieces),
                                  .init(pid: 0x102, marking: .dvb, language: "eng", frames: ac4)]])
        let ts = try AC4TransportTests.write(packets.flatMap { $0 }, "ts")
        defer { try? FileManager.default.removeItem(at: ts) }
        let inspection = try SourceInspector.inspectContainer(ts)
        let dolby = try #require(inspection.streams.first { $0.codec == "Dolby Digital" })
        #expect(inspection.streams.map(\.index) == [dolby.index, AC4TransportStream.indexBase + 0x102])
        #expect(inspection.plainStream == dolby.index)
        // With none picked, it is that stream that plays.
        #expect(try SourceOpener.probe(ts).format.codec == "Dolby Digital")

        // AC-4 alone: its stream is the file's.
        let alone = try AC4TransportTests.write(TSMux.mux([[.init(pid: 0x102, marking: .dvb, language: "eng", frames: ac4)]]).flatMap { $0 }, "ts")
        defer { try? FileManager.default.removeItem(at: alone) }
        #expect(try SourceInspector.inspectContainer(alone).plainStream == AC4TransportStream.indexBase + 0x102)
    }

    static func refused(_ url: URL, stream: Int) {
        do { _ = try AC4TransportTests.decode(url, stream: stream); Issue.record("\(url.lastPathComponent) #\(stream) played") }
        catch let error as SourceOpenerError {
            guard case .undecodable(.ac4, _) = error else { Issue.record("\(error)"); return }
        } catch { Issue.record("\(error)") }
    }

    @Test("Listing the presentations of damaged streams never crashes and never claims more than the TOC allows")
    func damaged() throws {
        let clean = [UInt8](try Data(contentsOf: AC4TransportTests.fixture))
        var seed: UInt64 = 0xAC4_9E5
        func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed >> 33 }
        for round in 0..<150 {
            var b = clean
            switch round % 3 {
            case 0: for _ in 0..<(1 + round) { b[Int(next()) % b.count] = UInt8(truncatingIfNeeded: next()) }
            case 1: b = Array(b.prefix(Int(next()) % b.count))
            default:  // the first frame's TOC: presentation counts and fields
                for _ in 0..<(1 + round % 8) { b[4 + Int(next() % 24)] = UInt8(truncatingIfNeeded: next()) }
            }
            let url = try AC4TransportTests.write(b, "ac4")
            defer { try? FileManager.default.removeItem(at: url) }
            let listed = AC4Decoder.presentations(url: url)
            #expect(listed.count <= AC4Presentations.limit)
            #expect(listed.allSatisfy { $0.index >= 0 })
        }
    }

    /// Real streams with several presentations.
    @Test(.enabled(if: env["VESPERTINE_AC4_DIR"] != nil))
    func realStreams() throws {
        let folder = URL(fileURLWithPath: Self.env["VESPERTINE_AC4_DIR"]!)
        let urls = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { ["ac4", "mp4", "ts"].contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }
        var lines: [String] = []
        for url in urls {
            let pids: [Int?] = url.pathExtension.lowercased() == "ts" ? AC4TransportStream.tracks(at: url).map(\.pid) : [nil]
            for pid in pids {
                let listed = AC4Decoder.presentations(url: url, transportPID: pid)
                guard listed.count > 1 else { continue }
                let versions = SourceInspector.presentationStreams(url, pid: pid)
                lines.append("\(url.lastPathComponent)\(pid.map { " pid \($0)" } ?? ""): \(listed.count) presentations; "
                             + listed.map { "#\($0.index) [\($0.language ?? "-")] \($0.summary) / \($0.kind)" }.joined(separator: "; ")
                             + " → versions " + versions.map { "\(AC4Presentations.presentation(forStream: $0.index) ?? -1): \($0.title ?? "-")" }.joined(separator: ", "))
                guard !versions.isEmpty else { continue }
                // The default (no pick) is the first version listed; each version decodes; versions aren't all one audio.
                let seconds = 10 * 48_000
                func head(_ stream: Int?) throws -> [[Float]] {
                    let probed = try pid.map { try SourceOpener.transportAC4(url, pid: $0, estimateIMS: false, sceneLayout: .surround714,
                                                                             presentation: stream.flatMap(AC4Presentations.presentation(forStream:))) }
                        ?? SourceOpener.probe(url, audioStream: stream)
                    let plan = OutputPlan(mode: .pcm, deviceSampleRate: probed.format.sampleRate, decodedSampleRate: probed.format.sampleRate,
                                          physicalBitDepth: 32, channels: probed.format.channels, dsdConvertedToPCM: false, reason: "")
                    let decoder = try SourceOpener.decoder(for: probed, plan: plan, item: PlayableItem(url: url, audioStream: stream))
                    var out = [[Float]](repeating: [], count: Int(decoder.processingFormat.channelCount))
                    let buffer = AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 4096)!
                    while out[0].count < seconds {
                        try decoder.decode(into: buffer, length: 4096)
                        if buffer.frameLength == 0 { break }
                        for c in out.indices { out[c] += UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength)) }
                    }
                    return out
                }
                let heads = try versions.map { try head($0.index) }
                #expect(try head(nil) == heads[0], "\(url.lastPathComponent): default is the first version")
                #expect(heads.allSatisfy { $0[0].count > 48_000 }, "\(url.lastPathComponent)")
                #expect(Set(heads.map { $0.description.hashValue }).count > 1, "\(url.lastPathComponent): versions differ")
                #expect(Set(versions.map(\.title)).count == versions.count, "\(url.lastPathComponent): versions are told apart")
            }
        }
        if let report = Self.env["VESPERTINE_AC4_PRESENTATIONS"] {
            try (lines.joined(separator: "\n") + "\n").write(toFile: report, atomically: true, encoding: .utf8)
        }
    }
}
