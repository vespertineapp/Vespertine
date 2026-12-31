//
// Vespertine: AC-4 transport streams checked against their own extracted streams. Real broadcast material stays outside the
// repository: this runs only with `VESPERTINE_AC4_DIR` (the folder of transport streams) and `VESPERTINE_AC4_EXTRACTS` (each
// AC-4 PID's PES payloads written out as `<name>.pid<PID>.ac4`, by any independent tool). For every extract, the in-file
// stream (picked as audio stream 0x10000 + PID) and the extract go through the player's own open-and-decode path and must give
// the same samples, or the same refusal. One JSON line per stream goes to `VESPERTINE_AC4_REPORT`, if set.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import Foundation
import SFBAudioEngine
import Testing
@testable import VespertineAudio

@Suite(.serialized)
struct AC4TransportCorpusTests {
    static let env = ProcessInfo.processInfo.environment

    @Test(.enabled(if: env["VESPERTINE_AC4_DIR"] != nil && env["VESPERTINE_AC4_EXTRACTS"] != nil))
    func extractsMatch() throws {
        let folder = URL(fileURLWithPath: Self.env["VESPERTINE_AC4_DIR"]!)
        let extracts = URL(fileURLWithPath: Self.env["VESPERTINE_AC4_EXTRACTS"]!)
        let names = try FileManager.default.contentsOfDirectory(atPath: extracts.path).filter { $0.hasSuffix(".ac4") }.sorted()
        var streams = [String: URL]()
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)!
        where AC4TransportStream.extensions.contains(url.pathExtension.lowercased()) {
            streams[url.deletingPathExtension().lastPathComponent] = url
        }
        #expect(!names.isEmpty)
        for name in names {
            // `<transport stream's name without extension>.pid<PID>.ac4`
            let parts = name.dropLast(4).components(separatedBy: ".pid")
            let pid = try #require(Int(parts.last ?? ""), "\(name)")
            let ts = try #require(streams[parts.dropLast().joined(separator: ".pid")], "transport stream for \(name)")
            let row = Self.compare(ts, stream: AC4TransportStream.indexBase + pid, extract: extracts.appendingPathComponent(name))
            var line = row
            line["extract"] = name
            line["file"] = ts.lastPathComponent
            if let report = Self.env["VESPERTINE_AC4_REPORT"],
               let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) {
                let handle = FileHandle(forWritingAtPath: report) ?? {
                    FileManager.default.createFile(atPath: report, contents: nil)
                    return FileHandle(forWritingAtPath: report)!
                }()
                handle.seekToEndOfFile()
                handle.write(data + Data("\n".utf8))
                try? handle.close()
            }
            #expect(row["identical"] as? Bool == true, "\(name): \(row)")
            // A refusal says why: the frame rate, or what the decoder lacks.
            if let refused = row["refused"] as? String { #expect(refused.contains("Dolby AC-4 · "), "\(name): \(refused)") }
        }
    }

    /// Opens both through the player's path and walks them side by side.
    static func compare(_ ts: URL, stream: Int, extract: URL) -> [String: Any] {
        func open(_ url: URL, _ stream: Int?) -> Result<PCMDecoding, Error> {
            Result { () throws -> PCMDecoding in
                let probed = try SourceOpener.probe(url, audioStream: stream)
                let plan = OutputPlan(mode: .pcm, deviceSampleRate: probed.format.sampleRate,
                                      decodedSampleRate: probed.format.sampleRate, physicalBitDepth: 32,
                                      channels: probed.format.channels, dsdConvertedToPCM: false, reason: "")
                return try SourceOpener.decoder(for: probed, plan: plan, item: PlayableItem(url: url, audioStream: stream))
            }
        }
        let inFile = open(ts, stream), alone = open(extract, nil)
        switch (inFile, alone) {
        case let (.failure(a), .failure(b)):
            let left = a.localizedDescription, right = b.localizedDescription
            return ["identical": left == right, "refused": left, "refusedExtract": right]
        case let (.failure(a), .success):
            return ["identical": false, "refused": a.localizedDescription]
        case let (.success, .failure(b)):
            return ["identical": false, "refusedExtract": b.localizedDescription]
        case let (.success(a), .success(b)):
            guard a.processingFormat == b.processingFormat else {
                return ["identical": false, "format": "\(a.processingFormat)", "formatExtract": "\(b.processingFormat)"]
            }
            let channels = Int(a.processingFormat.channelCount), chunk: AVAudioFrameCount = 4096
            let left = AVAudioPCMBuffer(pcmFormat: a.processingFormat, frameCapacity: chunk)!
            let right = AVAudioPCMBuffer(pcmFormat: b.processingFormat, frameCapacity: chunk)!
            var frames = 0, firstDifference: Int?
            do {
                while firstDifference == nil {
                    try a.decode(into: left, length: chunk)
                    try b.decode(into: right, length: chunk)
                    guard left.frameLength == right.frameLength else { firstDifference = frames; break }
                    let n = Int(left.frameLength)
                    if n == 0 { break }
                    for c in 0..<channels where memcmp(left.floatChannelData![c], right.floatChannelData![c], n * 4) != 0 {
                        firstDifference = frames
                    }
                    frames += n
                }
            } catch {
                return ["identical": false, "error": "\(error)", "frames": frames]
            }
            var row: [String: Any] = ["identical": firstDifference == nil, "frames": frames, "channels": channels,
                                      "rate": a.processingFormat.sampleRate]
            if let firstDifference { row["firstDifference"] = firstDifference }
            if let dropped = ((a as? PeakGuardDecoder)?.inner ?? a) as? AC4Decoder { row["droppedFrames"] = dropped.droppedFrames }
            return row
        }
    }
}
