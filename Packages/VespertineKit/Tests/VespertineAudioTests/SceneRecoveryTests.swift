// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import CVespertineDTS
import Foundation
import SFBAudioEngine
import Testing
@testable import VespertineAudio

@Suite("Object playback after damage", .serialized)
struct SceneRecoveryTests {
    private func read(_ decoder: PCMDecoding, frames: Int, chunk: Int = 997) throws -> [[Float]] {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: UInt32(chunk)))
        var samples = [[Float]](repeating: [], count: Int(buffer.format.channelCount))
        while samples[0].count < frames {
            try decoder.decode(into: buffer, length: UInt32(min(chunk, frames - samples[0].count)))
            try #require(buffer.frameLength > 0)
            for c in samples.indices {
                samples[c] += UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength))
            }
        }
        try #require(samples.allSatisfy { $0.allSatisfy(\.isFinite) })
        return samples
    }

    private func check(_ decoder: PCMDecoding, length: Int, hit: Int, bed: [[Float]], order: [Int],
                       clean: [[Float]], referenceGain: Double, seek: Bool) throws {
        let format = decoder.processingFormat
        let samples = try read(decoder, frames: length)
        try #require(decoder.position == Int64(length))
        let end = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 41))
        try decoder.decode(into: end)
        #expect(end.frameLength == 0)
        #expect(decoder.processingFormat == format)
        // The last good samples overlap at the same indices, even when a renderer
        // buffers more than one packet. No channel beyond the bed may come back.
        let prefix = max(0, hit - 2_048)
        for c in samples.indices {
            try #require(samples[c].prefix(prefix).elementsEqual(clean[c].prefix(prefix)))
            if !order.contains(c) { try #require(samples[c][hit...].allSatisfy { $0 == 0 }) }
        }
        var xy = 0.0, xx = 0.0
        for (input, output) in order.enumerated() {
            for i in hit..<length {
                let x = Double(bed[input][i])
                xy += x * Double(samples[output][i])
                xx += x * x
            }
        }
        let gain = xy / xx
        // Compare the frozen gain with the clean, whole-track RMS ratio.
        try #require(abs(20 * log10(gain / referenceGain)) < 1)
        var delta = 0.0
        for (input, output) in order.enumerated() {
            for i in hit..<length {
                delta = max(delta, abs(Double(samples[output][i]) - gain * Double(bed[input][i])))
            }
        }
        print("Recovery at \(hit), frames \(length), gain \(gain), maximum bed residual \(delta)")
        try #require(delta < 0.000001)
        let handoff = hit - (decoder is JOCDecoder ? 1568 : 0)
        var fadeError: Float = 0
        for i in 0..<240 {
            let t = Float(i + 1) / 240
            let f = handoff - 240 + i
            for c in samples.indices {
                let mapped = order.firstIndex(of: c).map { bed[$0][f] * Float(gain) } ?? 0
                let expected = clean[c][f] * (1 - t) + mapped * t
                fadeError = max(fadeError, abs(samples[c][f] - expected))
            }
        }
        try #require(fadeError < 0.000001)
        guard seek else { return }
        for start in [hit + 23, hit - 157, 0, length - 41, hit - 10] {
            try decoder.seek(to: Int64(start))
            let slice = try read(decoder, frames: min(503, length - start), chunk: 79)
            for c in slice.indices {
                try #require(samples[c][start...].prefix(slice[c].count).elementsEqual(slice[c]))
            }
        }
    }

    private func rmsRatio(_ clean: [[Float]], _ bed: [[Float]]) -> Double {
        func energy(_ samples: [[Float]]) -> Double {
            samples.reduce(0) { $0 + $1.reduce(0.0) { $0 + Double($1) * Double($1) } }
        }
        return sqrt(energy(clean) / energy(bed))
    }

    private func copy(_ data: Data, ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        try data.write(to: url)
        return url
    }

    @Test("A fresh renderer needs more than a later audio restart", .enabled(if: TrueHDScene.available))
    func restart() throws {
        let units = TrueHDUnits.split(Array(try Data(contentsOf: TrueHDScene.url!))).units
        var rendered = [Int]()
        for i in units.indices where TrueHDUnits.hasMajorSync(units[i]) {
            let session = try #require(vthd_open())
            defer { vthd_close(session) }
            var pcm = [Float](repeating: 0, count: 480)
            if vthd_push(session, units[i], Int32(units[i].count), &pcm, 40) == 40 { rendered.append(i) }
        }
        #expect(rendered == [0])
    }

    @Test("A damaged object substream leaves the same 7.1 bed on the sample clock", .enabled(if: TrueHDScene.available))
    func trueHD() throws {
        let url = TrueHDScene.url!
        let clean = try read(SourceOpener.pcmDecoder(for: url), frames: 96_000)
        let bed = try read(SourceOpener.pcmDecoder(for: url, renderDolbyObjects: false), frames: 96_000)
        let original = try Data(contentsOf: url)
        let units = TrueHDUnits.split(Array(original)).units
        let ratio = rmsRatio(clean, bed)
        var seed: UInt32 = 142
        let random = (0..<8).map { _ in
            seed = seed &* 1664525 &+ 1013904223
            return 100 + Int(seed % 2200)
        }
        for (index, unit) in ([125, 513, 1000, 1709, 2380, 38, 230, 537, 729] + random).enumerated() {
            var damaged = original
            let end = units.prefix(unit + 1).reduce(0) { $0 + $1.count }
            // Four packets include a 64-byte evolution update. Damage
            // different bytes inside it as well as final substream checksums.
            let offset = (5...8).contains(index) ? index * 6 : 1
            damaged[end - offset] ^= 1 << (index % 8)
            let file = try copy(damaged, ext: "thd")
            defer { try? FileManager.default.removeItem(at: file) }
            let decoder = try SourceOpener.pcmDecoder(for: file)
            try #require(decoder is TrueHDObjectDecoder)
            try check(decoder, length: 96_000, hit: unit * 40, bed: bed,
                      order: Array(0..<8), clean: clean, referenceGain: ratio, seek: index == 1)
        }
    }

    @Test("A bad JOC update keeps the independent 5.1 channels in place", arguments: ["joc-714.ec3", "joc-916.ec3"])
    func joc(_ name: String) throws {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/Formats"))
        let bytes = try Data(contentsOf: url)
        let layout: ImmersiveLayout = name.contains("916") ? .surround916 : .surround714
        func open(_ file: URL) throws -> JOCDecoder {
            let decoder = JOCDecoder(url: file, source: try ElementaryDolbySource(url: file), stream: nil, sceneLayout: layout)
            try decoder.open()
            return decoder
        }
        let clean = try read(open(url), frames: 38_400)
        let reference = FFmpegDecoder(url: url)
        try reference.open()
        let bed = try read(reference, frames: 38_400)
        let ratio = rmsRatio(clean, bed)
        var seed: UInt32 = 701
        for index in 0..<10 {
            seed = seed &* 1664525 &+ 1013904223
            let packet = index == 0 ? 7 : 3 + Int(seed % 21)
            var damaged = bytes
            damaged[(packet + 1) * 4096 - 1 - Int(seed % 64)] ^= 1 << (index % 8)
            let file = try copy(damaged, ext: "ec3")
            defer { try? FileManager.default.removeItem(at: file) }
            try check(open(file), length: 38_400, hit: packet * 1536, bed: bed,
                      order: [0, 1, 2, 3, 6, 7], clean: clean, referenceGain: ratio, seek: index == 0)
        }
    }
}

extension SceneRecoveryTests {
    @Test("The signal path follows the playhead across damage on a simulated session", .enabled(if: TrueHDScene.available))
    func signalPath() throws {
        var data = try Data(contentsOf: TrueHDScene.url!)
        let offset = TrueHDUnits.split(Array(data)).units.prefix(514).reduce(0) { $0 + $1.count }
        data[offset - 1] ^= 1
        let url = try copy(data, ext: "thd")
        defer { try? FileManager.default.removeItem(at: url) }
        let device = OutputDevice(id: 1, uid: "test", name: "Test", manufacturer: "", modelUID: nil,
                                  transport: .hdmi, nominalSampleRate: 48_000, capabilities: TrueHDOutputTests.receiver(nil),
                                  hasHardwareVolume: false, isDefault: true)
        let engine = PlaybackEngine()
        defer { engine.stopAndWait() }
        engine.outputListing = { [device] in [device] }
        engine.sessionFactory = { _, plan in
            try OutputSession(simulating: plan, rate: plan.deviceSampleRate, bufferFrames: 512)
        }
        var settings = EngineSettings()
        settings.deviceUID = device.uid
        engine.update(settings: settings)
        engine.play(PlayableItem(url: url))
        let deadline = Date().addingTimeInterval(6)
        var initial = false, switched = false
        repeat {
            let s = engine.snapshot
            if let path = s.signalPath {
                if s.position < 0.3 { initial = initial || path.decoderName.contains("oadec") }
                if s.position > 0.5, path.decoderName.contains("channel bed") {
                    switched = true
                    break
                }
            }
            Thread.sleep(forTimeInterval: 0.01)
        } while Date() < deadline
        #expect(initial && switched)
    }

    @Test("A missing unit does not shift the following restart", .enabled(if: TrueHDScene.available))
    func missing() throws {
        var units = TrueHDUnits.split(Array(try Data(contentsOf: TrueHDScene.url!))).units
        units.remove(at: 124)
        let url = try copy(Data(units.joined()), ext: "thd")
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = try SourceOpener.pcmDecoder(for: url)
        let all = try read(decoder, frames: 96_000)
        #expect(all[8...].allSatisfy { $0[5000...].allSatisfy { $0 == 0 } })
        #expect(decoder.length == 96_000)
        try decoder.seek(to: 4_980)
        let sought = try read(decoder, frames: 600)
        for c in sought.indices { #expect(sought[c].elementsEqual(all[c][4980..<5580])) }
    }

    @Test("A 5.1 programme replacing objects still uses the original output layout", .enabled(if: TrueHDScene.available))
    func programme() throws {
        let units = TrueHDUnits.split(Array(try Data(contentsOf: TrueHDScene.url!))).units
        let plain = try Data(contentsOf: SceneRegressionTests.plainTrueHD)
        let url = try copy(Data(units.prefix(500).joined()) + plain, ext: "thd")
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = try SourceOpener.pcmDecoder(for: url)
        try #require(decoder is TrueHDObjectDecoder)
        let samples = try read(decoder, frames: 20_000 + 47_120)
        #expect(samples.count == 12)
        for c in [4, 5, 8, 9, 10, 11] { #expect(samples[c][20_000...].allSatisfy { $0 == 0 }) }
        for c in [0, 1, 6, 7] { #expect(samples[c][20_000...].contains { abs($0) > 0.001 }) }
    }
}

extension SceneRecoveryTests {
    @Test("A-JOC with no separate bed reports the missing fallback", arguments: [13514, 11799, 9481, 13316])
    func noAJOCBed(_ offset: Int) throws {
        let url = try #require(Bundle.module.url(forResource: "ajoc-move.ac4", withExtension: nil, subdirectory: "Fixtures/Formats"))
        var data = try Data(contentsOf: url)
        let bit = try #require([13514: 2, 11799: 3, 9481: 1, 13316: 4][offset])
        data[offset] ^= 1 << bit
        let file = try copy(data, ext: "ac4")
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = AC4Decoder(url: file)
        try reader.open()
        try #require(reader.objects > 0)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: 4096))
        do {
            for _ in 0..<9 {
                try reader.decode(into: pcm)
                if pcm.frameLength == 0 { break }
            }
            Issue.record("Expected an unavailable presentation")
        } catch {
            #expect(error.localizedDescription.contains("channel bed"))
        }
    }
}

extension SceneRecoveryTests {
    @Test("A lost syncframe cannot move later JOC audio earlier")
    func lostSyncframe() throws {
        let url = try #require(Bundle.module.url(forResource: "joc-714.ec3", withExtension: nil, subdirectory: "Fixtures/Formats"))
        var data = try Data(contentsOf: url)
        data.resetBytes(in: (8 * 4096)..<(9 * 4096))
        let file = try copy(data, ext: "ec3")
        defer { try? FileManager.default.removeItem(at: file) }
        let decoder = try SourceOpener.pcmDecoder(for: file)
        try #require(decoder is JOCDecoder)
        let result = try read(decoder, frames: 38_400)
        #expect(result[8...].allSatisfy { $0[(9 * 1536)...].allSatisfy { $0 == 0 } })
        try decoder.seek(to: 21_125)
        let slice = try read(decoder, frames: 891)
        for c in slice.indices { #expect(slice[c].elementsEqual(result[c][21_125..<22_016])) }
    }
}

extension SceneRecoveryTests {
    @Test("A direct seek can reach the corrected tail before any sequential playback", .enabled(if: TrueHDScene.available))
    func seekPastDeletion() throws {
        var units = TrueHDUnits.split(Array(try Data(contentsOf: TrueHDScene.url!))).units
        units.remove(at: 124)
        let url = try copy(Data(units.joined()), ext: "thd")
        defer { try? FileManager.default.removeItem(at: url) }
        let bed = try read(SourceOpener.pcmDecoder(for: TrueHDScene.url!, renderDolbyObjects: false), frames: 96_000)
        let decoder = try SourceOpener.pcmDecoder(for: url)
        try decoder.seek(to: 95_980)
        let tail = try read(decoder, frames: 20)
        #expect(tail[8...].allSatisfy { $0.allSatisfy { $0 == 0 } })
        let start = 95_980
        var energy = 0.0, cross = 0.0
        for c in bed.indices {
            for i in 0..<20 {
                energy += Double(bed[c][start + i]) * Double(bed[c][start + i])
                cross += Double(bed[c][start + i]) * Double(tail[c][i])
            }
        }
        let gain = Float(cross / energy)
        try #require(gain >= 0.5 && gain <= 2)
        for c in bed.indices {
            for i in 0..<20 { #expect(abs(tail[c][i] - gain * bed[c][start + i]) < 0.000001) }
        }
    }

    @Test("An erased last raw JOC unit preserves the end time")
    func erasedEnd() throws {
        let url = try #require(Bundle.module.url(forResource: "joc-714.ec3", withExtension: nil, subdirectory: "Fixtures/Formats"))
        var data = try Data(contentsOf: url)
        data.resetBytes(in: (24 * 4096)..<(25 * 4096))
        let file = try copy(data, ext: "ec3")
        defer { try? FileManager.default.removeItem(at: file) }
        let decoder = try #require(SourceOpener.pcmDecoder(for: file) as? JOCDecoder)
        let result = try read(decoder, frames: 38_400)
        #expect(decoder.concealedFrames == 1536)
        #expect(result.allSatisfy { $0.suffix(1536).allSatisfy { $0 == 0 } })
        try decoder.seek(to: 38_390)
        _ = try read(decoder, frames: 10)
    }
}

extension SceneRecoveryTests {
    @Test("A cleared evolution field must not leave stale objects playing", .enabled(if: TrueHDScene.available))
    func clearedEvolution() throws {
        let original = try Data(contentsOf: TrueHDScene.url!)
        let units = TrueHDUnits.split(Array(original)).units
        for packet in [38, 230, 537, 729] {
            var data = original
            let end = units.prefix(packet + 1).reduce(0) { $0 + $1.count }
            try #require(data[(end - 64)..<(end - 62)].elementsEqual([0x10, 0x1f]))
            data.resetBytes(in: (end - 64)..<end)
            let file = try copy(data, ext: "thd")
            defer { try? FileManager.default.removeItem(at: file) }
            let decoder = try #require(SourceOpener.pcmDecoder(for: file) as? TrueHDObjectDecoder)
            let result = try read(decoder, frames: 96_000)
            #expect(decoder.bedStart == Int64(packet * 40))
            #expect(decoder.concealedFrames == 0)
            #expect(result[8...].allSatisfy { $0[(packet * 40)...].allSatisfy { $0 == 0 } })
        }
    }
}
