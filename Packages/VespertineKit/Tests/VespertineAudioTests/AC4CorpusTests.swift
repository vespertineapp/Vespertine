// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import SFBAudioEngine
import Testing
@testable import VespertineAudio

/// A report on one local AC-4 file, through the player's own opening and decoding path: what opens or is refused (and
/// the message), the layout, the length, levels per channel, speed, and seeks against a straight decode. Listening
/// material stays outside the repository: this runs only with `VESPERTINE_AC4_DIR` (the local folder) and
/// `VESPERTINE_AC4_REPORT` (a JSON lines file to append to). It reports every `.ac4`, `.mp4`, `.m4a` and `.ts` in the
/// folder, or only `VESPERTINE_AC4_FILE` when that is set; one file per run gives a per-file peak memory figure.
/// `VESPERTINE_AC4_REFERENCE` (a folder) also writes the first 30 s of the straight decode as interleaved Float32 with
/// a JSON sidecar.
@Suite("Dolby AC-4 corpus report")
struct AC4CorpusTests {
    private static let env = ProcessInfo.processInfo.environment

    @Test(.enabled(if: env["VESPERTINE_AC4_DIR"] != nil && env["VESPERTINE_AC4_REPORT"] != nil))
    func report() throws {
        let urls: [URL]
        if let one = Self.env["VESPERTINE_AC4_FILE"] {
            urls = [URL(fileURLWithPath: one)]
        } else {
            let folder = URL(fileURLWithPath: Self.env["VESPERTINE_AC4_DIR"]!)
            let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            urls = all.filter { ["ac4", "mp4", "m4a", "ts"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.path < $1.path }
        }
        for url in urls { try Self.report(url) }
    }

    private static func report(_ url: URL) throws {
        var row: [String: Any] = ["file": url.lastPathComponent, "recognized": UndecodedFormat.undecodable(at: url)?.rawValue ?? "",
                                  "frameRateIndex": DolbyAC4.frameRateIndex(at: url) ?? -1,
                                  "codecParameter": DolbyAC4.codecParameter(at: url) ?? ""]
        for (mode, estimate) in [("default", false), ("render714", true)] {
            row[mode] = measure(url, estimateIMS: estimate, reference: mode == "default" ? env["VESPERTINE_AC4_REFERENCE"] : nil)
        }
        row["peakFootprintMB"] = peakFootprint() / 1_048_576
        let line = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) + Data("\n".utf8)
        let out = URL(fileURLWithPath: env["VESPERTINE_AC4_REPORT"]!)
        if !FileManager.default.fileExists(atPath: out.path) { FileManager.default.createFile(atPath: out.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: out)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    /// The highest physical footprint of this process so far, in bytes (one file per test process).
    private static func peakFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? UInt64(info.ledger_phys_footprint_peak) : 0
    }

    private static func measure(_ url: URL, estimateIMS: Bool, reference: String?) -> [String: Any] {
        var r: [String: Any] = [:]
        let source: ProbedSource
        do {
            source = try SourceOpener.probe(url, estimateIMS: estimateIMS)
        } catch {
            r["opened"] = false
            r["message"] = error.localizedDescription
            return r
        }
        r["opened"] = true
        r["codec"] = source.format.codec
        r["decoder"] = source.decoderName
        r["channels"] = source.format.channels
        r["labels"] = source.format.channelLabels ?? []
        r["sampleRate"] = source.format.sampleRate
        let plan = OutputPlan(mode: .pcm, deviceSampleRate: source.format.sampleRate, decodedSampleRate: source.format.sampleRate,
                              physicalBitDepth: 32, channels: source.format.channels, dsdConvertedToPCM: false, reason: "")
        let pcm: PCMDecoding
        do {
            pcm = try SourceOpener.decoder(for: source, plan: plan, item: PlayableItem(url: url))
        } catch {
            r["decodes"] = false
            r["message"] = error.localizedDescription
            return r
        }
        let channels = Int(pcm.processingFormat.channelCount)
        let order = speakers(pcm.processingFormat)
        r["layout"] = order
        r["length"] = pcm.length
        guard let buffer = AVAudioPCMBuffer(pcmFormat: pcm.processingFormat, frameCapacity: 8192) else { return r }
        var peak = [Float](repeating: 0, count: channels), squares = [Double](repeating: 0, count: channels)
        var nan = 0, clipped = 0, total: Int64 = 0
        // Five seek targets, spread over the file, each checked over 4096 frames.
        let window = 4096
        let span = Double(pcm.length - Int64(window))
        let targets: [Int64] = (1...5).map { (k: Int) -> Int64 in Int64(span * Double(k) / 6) }
        var straight = [Int64: [[Float]]]()
        let referenceFrames = Int64(30 * pcm.processingFormat.sampleRate)
        var interleaved = [Float]()
        let started = Date()
        do {
            while true {
                try pcm.decode(into: buffer)
                let n = Int(buffer.frameLength)
                if n == 0 { break }
                for c in 0..<channels {
                    let data = buffer.floatChannelData![c]
                    for i in 0..<n {
                        let v = data[i]
                        if !v.isFinite { nan += 1; continue }
                        if abs(v) >= 1 { clipped += 1 }
                        peak[c] = max(peak[c], abs(v))
                        squares[c] += Double(v * v)
                    }
                }
                for t in targets where t < total + Int64(n) && t + Int64(window) > total {
                    var w = straight[t] ?? [[Float]](repeating: [], count: channels)
                    let from = max(0, Int(t - total)), to = min(n, Int(t + Int64(window) - total))
                    for c in 0..<channels { w[c].append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![c] + from, count: to - from)) }
                    straight[t] = w
                }
                if reference != nil, total < referenceFrames {
                    for i in 0..<min(n, Int(referenceFrames - total)) {
                        for c in 0..<channels { interleaved.append(buffer.floatChannelData![c][i]) }
                    }
                }
                total += Int64(n)
            }
            r["decodes"] = total == pcm.length
        } catch {
            r["decodes"] = false
            r["message"] = error.localizedDescription
        }
        let seconds = Date().timeIntervalSince(started)
        r["decodedFrames"] = total
        r["decodeSeconds"] = seconds
        r["realtime"] = Double(total) / pcm.processingFormat.sampleRate / max(seconds, 1e-6)
        r["peak"] = peak
        r["rmsDB"] = squares.map { total > 0 ? 10 * log10(max($0 / Double(total), 1e-20)) : -200 }
        r["nan"] = nan
        r["clipped"] = clipped
        var seeks: [[String: Any]] = []
        for t in targets {
            guard let expected = straight[t], expected[0].count == window else { continue }
            var s: [String: Any] = ["at": t]
            do {
                try pcm.seek(to: t)
                var after = [[Float]](repeating: [], count: channels)
                while after[0].count < window {
                    try pcm.decode(into: buffer, length: AVAudioFrameCount(window - after[0].count))
                    guard buffer.frameLength > 0 else { break }
                    for c in 0..<channels {
                        after[c].append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength)))
                    }
                }
                guard after[0].count == window else { s["error"] = "short read"; seeks.append(s); continue }
                var raw: Float = 0, low: Float = 0, energy = 0.0
                for c in 0..<channels {
                    for i in 0..<window { raw = max(raw, abs(after[c][i] - expected[c][i])) }
                    let (a, b) = (ExpandedPlaybackTests.lowPass(expected[c]), ExpandedPlaybackTests.lowPass(after[c]))
                    let edge = ExpandedPlaybackTests.taps
                    for i in edge..<(window - edge) { low = max(low, abs(a[i] - b[i])) }
                    func high(_ x: [Float], _ l: [Float]) -> Double { zip(x, l).reduce(0) { $0 + Double(($1.0 - $1.1) * ($1.0 - $1.1)) } / Double(window) }
                    let (ea, eb) = (high(expected[c], a), high(after[c], b))
                    if ea > 1e-10 || eb > 1e-10 { energy = max(energy, abs(10 * log10(max(eb, 1e-20) / max(ea, 1e-20)))) }
                }
                s["maxDiff"] = raw
                s["lowDiff"] = low
                s["highEnergyDB"] = energy
            } catch {
                s["error"] = error.localizedDescription
            }
            seeks.append(s)
        }
        r["seeks"] = seeks
        r["limitedFrames"] = (pcm as? PeakLimitReporting)?.limitedFrames ?? 0
        // The same decode without the guard for peaks above full scale, as it played before it: peak and samples at or over 1.
        if let bare = (pcm as? PeakGuardDecoder)?.inner {
            var peak = [Float](repeating: 0, count: channels), clipped = 0
            do {
                try bare.seek(to: 0)
                while true {
                    try bare.decode(into: buffer)
                    let n = Int(buffer.frameLength)
                    if n == 0 { break }
                    for c in 0..<channels {
                        for i in 0..<n { let v = abs(buffer.floatChannelData![c][i]); if v >= 1 { clipped += 1 }; peak[c] = max(peak[c], v) }
                    }
                }
                r["unguarded"] = ["peak": peak, "clipped": clipped]
            } catch {
                r["unguarded"] = ["error": error.localizedDescription]
            }
        }
        if let reference, !interleaved.isEmpty {
            let folder = URL(fileURLWithPath: reference)
            let base = folder.appendingPathComponent(url.lastPathComponent)
            try? interleaved.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: base.appendingPathExtension("f32"))
            let sidecar: [String: Any] = [
                "source": url.lastPathComponent, "format": "float32 little-endian, interleaved", "sampleRate": pcm.processingFormat.sampleRate,
                "channels": channels, "order": order, "frames": interleaved.count / channels,
                "fullLength": pcm.length, "decoder": source.decoderName, "codec": source.format.codec,
                "scale": "as the player plays it: the decoder's PCM × 0.5, no DRC, peaks above full scale turned down",
                "delay": "none removed beyond the container's priming; the decoder's own delay is not known here",
            ]
            if let json = try? JSONSerialization.data(withJSONObject: sidecar, options: [.prettyPrinted, .sortedKeys]) {
                try? json.write(to: base.appendingPathExtension("json"))
            }
        }
        return r
    }

    private static let names: [AudioChannelLabel: String] = [
        kAudioChannelLabel_Left: "L", kAudioChannelLabel_Right: "R", kAudioChannelLabel_Center: "C",
        kAudioChannelLabel_LFEScreen: "LFE", kAudioChannelLabel_LeftSurround: "Ls", kAudioChannelLabel_RightSurround: "Rs",
        kAudioChannelLabel_RearSurroundLeft: "Lrs", kAudioChannelLabel_RearSurroundRight: "Rrs",
        kAudioChannelLabel_LeftCenter: "Lc", kAudioChannelLabel_RightCenter: "Rc", kAudioChannelLabel_CenterSurround: "Cs",
        kAudioChannelLabel_TopCenterSurround: "Tc", kAudioChannelLabel_VerticalHeightLeft: "Tfl",
        kAudioChannelLabel_VerticalHeightCenter: "Tfc", kAudioChannelLabel_VerticalHeightRight: "Tfr",
        kAudioChannelLabel_LeftTopRear: "Tbl", kAudioChannelLabel_TopBackCenter: "Tbc", kAudioChannelLabel_RightTopRear: "Tbr",
        kAudioChannelLabel_LeftTopMiddle: "Tsl", kAudioChannelLabel_RightTopMiddle: "Tsr",
    ]

    /// The speaker of each output channel, in order, as the decoder declares it to the player.
    private static func speakers(_ format: AVAudioFormat) -> [String] {
        guard let layout = format.channelLayout else { return [] }
        let acl = layout.layout
        guard acl.pointee.mChannelLayoutTag == kAudioChannelLayoutTag_UseChannelDescriptions else {
            return ["layout tag \(acl.pointee.mChannelLayoutTag)"]
        }
        let offset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions)!
        let descriptions = (UnsafeRawPointer(acl) + offset).assumingMemoryBound(to: AudioChannelDescription.self)
        return (0..<Int(acl.pointee.mNumberChannelDescriptions)).map {
            names[descriptions[$0].mChannelLabel] ?? "label \(descriptions[$0].mChannelLabel)"
        }
    }
}
