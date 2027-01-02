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
        let back = (decoder as? SceneRecoveryReporting)?.objectStart.map(Int.init) ?? length
        try #require(back >= hit + 6144 && back <= length || back == length)
        if decoder is TrueHDObjectDecoder, hit <= 1709 * 40 { try #require(back < length) }
        if decoder is JOCDecoder, hit <= 12 * 1536 { try #require(back < length) }
        // Check the entire interval on channels, then the return separately.
        let prefix = max(0, hit - 2_048)
        for c in samples.indices {
            try #require(samples[c].prefix(prefix).elementsEqual(clean[c].prefix(prefix)))
            if !order.contains(c) { try #require(samples[c][hit..<back].allSatisfy { $0 == 0 }) }
        }
        var xy = 0.0, xx = 0.0
        for (input, output) in order.enumerated() {
            for i in hit..<back {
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
            for i in hit..<back {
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
        if back < length {
            try #require(back + 240 + 6144 <= length)
            var peak: Float = 0
            for c in samples.indices {
                let input = order.indices.filter { order[$0] == c }.min()
                for f in back..<(back + 240) {
                    let t = Float(f - back + 1) / 240
                    let mapped = input.map { bed[$0][f] * Float(gain) } ?? 0
                    let expected = mapped * (1 - t) + clean[c][f] * t
                    peak = max(peak, abs(samples[c][f] - expected))
                }
                for f in (back + 240)..<length { peak = max(peak, abs(samples[c][f] - clean[c][f])) }
            }
            print("Return hit \(hit), at \(back), overlap and tail error \(peak)")
            try #require(peak < 0.000001)
        }
        guard seek else { return }
        for start in [hit + 23, hit - 157, 0, length - 41, hit - 10, back - 50] {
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
        var initial = false, switched = false, restored = false
        repeat {
            let s = engine.snapshot
            if let path = s.signalPath {
                if s.position < 0.3 { initial = initial || path.decoderName.contains("oadec") }
                if s.position > 0.5, path.decoderName.contains("channel bed") {
                    switched = true
                }
                if switched, s.position > 1.0, path.decoderName.contains("oadec") {
                    restored = true
                    break
                }
            }
            Thread.sleep(forTimeInterval: 0.01)
        } while Date() < deadline
        #expect(initial && switched && restored)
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
            let back = Int(try #require(decoder.objectStart))
            try #require(back >= packet * 40 + 6144 && back + 240 < 96_000)
            #expect(result[8...].allSatisfy { $0[(packet * 40)..<back].allSatisfy { $0 == 0 } })
            let reference = try read(SourceOpener.pcmDecoder(for: TrueHDScene.url!), frames: 96_000)
            for c in result.indices {
                #expect(result[c][(back + 240)...].elementsEqual(reference[c][(back + 240)...]))
            }
        }
    }
}

extension SceneRecoveryTests {
    @Test("An interrupted verification window stays on channels and a later failure cannot flap",
          .enabled(if: TrueHDScene.available))
    func boundedReturn() throws {
        let url = try #require(TrueHDScene.url)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let raw = try #require(try file.read(upToCount: 546_457))
        try #require(raw.count == 546_456)
        let units = TrueHDUnits.split(Array(raw)).units
        try #require(units.count == 2400)
        let reference = try read(SourceOpener.pcmDecoder(for: url), frames: 96_000)
        for hits in [[38, 540], [38, 900], [38, 540, 940, 1400, 1840], [2100]] {
            var bytes = raw
            for hit in hits {
                let end = units.prefix(hit + 1).reduce(0) { $0 + $1.count }
                try #require((1...bytes.count).contains(end))
                bytes[end - 1] ^= 1
            }
            let copy = try copy(bytes, ext: "thd")
            defer { try? FileManager.default.removeItem(at: copy) }
            let decoder = try #require(SourceOpener.pcmDecoder(for: copy) as? TrueHDObjectDecoder)
            let output = try read(decoder, frames: 96_000, chunk: 503)
            try #require(decoder.bedStart == Int64(hits[0] * 40))
            if hits.count == 2 {
                let back = Int(try #require(decoder.objectStart))
                let end = hits[1] == 900 ? 900 * 40 : 96_000
                if hits[1] == 540 { #expect(back >= 540 * 40 + 6144) }
                try #require(back + 240 + 6144 <= end - 240)
                for c in output.indices {
                    #expect(output[c][(back + 240)..<(end - 240)].elementsEqual(reference[c][(back + 240)..<(end - 240)]))
                }
                if hits[1] == 900 {
                    #expect(decoder.handoffs.finalBed == Int64(end))
                    #expect(output[8...].allSatisfy { $0[end...].allSatisfy { $0 == 0 } })
                }
            } else {
                #expect(decoder.objectStart == nil)
                #expect(output[8...].allSatisfy { $0[(hits[0] * 40)...].allSatisfy { $0 == 0 } })
            }
        }
    }
}

extension SceneRecoveryTests {
    @Test("Late, malformed or missing candidate blocks release only the channel mix")
    func untrustedReturn() throws {
        let url = try #require(Bundle.module.url(forResource: "joc-714.ec3", withExtension: nil, subdirectory: "Fixtures/Formats"))
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let bytes = try #require(try input.read(upToCount: 25 * 4096 + 1))
        try #require(bytes.count == 25 * 4096)
        let block = [Float](repeating: 0.1, count: 1536 * 12)
        let recovery = try SceneRecovery(trueHD: false, layout: .surround714)
        var index = 0
        func packet() throws {
            let start = (index % 25) * 4096
            try #require(start <= bytes.count - 4096)
            try recovery.enqueue(Array(bytes[start..<(start + 4096)]), frames: 1536)
            index += 1
        }
        try packet()
        _ = try recovery.output(block, frames: 1536)
        try packet()
        _ = try recovery.output([], frames: nil)
        try #require(recovery.canTry)
        try packet()
        recovery.beginVerification(frames: 1536)
        // With no samples after three complete units the candidate has
        // exceeded the allowed lag. The primary clock must keep moving.
        _ = try recovery.output([], frames: 0)
        try packet()
        _ = try recovery.output([], frames: 0)
        try packet()
        let released = try recovery.output([], frames: 0)
        try #require(!recovery.verifying && released.count == 3 * 1536 * 12)
        // Count released frames from the original loss. No new renderer
        // while even a full warm-up would leave the next check too early.
        while index < 29 {
            #expect(!recovery.canTry)
            try packet()
            _ = try recovery.output([], frames: nil)
        }
        try #require(recovery.canTry)
        var seed: UInt32 = 511
        var corrupt = block
        for i in corrupt.indices {
            seed = seed &* 1664525 &+ 1013904223
            corrupt[i] = Float(bitPattern: seed)
        }
        for bad in [Array(block.dropLast()), corrupt] {
            try packet()
            recovery.beginVerification(frames: 1536)
            try #require(recovery.verifying)
            let result = try recovery.output(bad, frames: 1536)
            try #require(result.count == block.count && !recovery.verifying)
            #expect(result.allSatisfy { $0.isFinite })
        }
        #expect(!recovery.canTry && recovery.objectStart == nil)
        for length in [-1, 0, 1537, .max] {
            #expect(throws: DTSError.self) { try recovery.enqueue([], frames: length) }
        }
        #expect(throws: DTSError.self) { try recovery.enqueue([UInt8](repeating: 0, count: 65_537), frames: 40) }
    }
}

extension SceneRecoveryTests {
    /// A fresh renderer can lack state that only an earlier part of the stream carried (trims, a programme change).
    /// Its samples are finite and on time, yet at the wrong level. The return must notice and stay on channels.
    @Test("A candidate at the wrong level never replaces the channel mix", arguments: [Float(1), 0.7, 1.4, 0])
    func returnLevel(_ scale: Float) throws {
        let url = try #require(Bundle.module.url(forResource: "joc-714.ec3", withExtension: nil, subdirectory: "Fixtures/Formats"))
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let bytes = try #require(try input.read(upToCount: 25 * 4096 + 1))
        try #require(bytes.count == 25 * 4096)
        // Two recoveries see the same packets and the same failure. The mirror never tries a return,
        // so it releases the channel mix at the frozen gain: the level a correct candidate would have.
        let recovery = try SceneRecovery(trueHD: false, layout: .surround714)
        let mirror = try SceneRecovery(trueHD: false, layout: .surround714)
        let block = [Float](repeating: 0.05, count: 1536 * 12)
        for index in 0..<15 {
            let packet = Array(bytes[(index * 4096)..<((index + 1) * 4096)])
            try recovery.enqueue(packet, frames: 1536)
            try mirror.enqueue(packet, frames: 1536)
            switch index {
            case 0..<4:
                _ = try recovery.output(block, frames: 1536)
                _ = try mirror.output(block, frames: 1536)
            case 4:
                _ = try recovery.output([], frames: nil)
                _ = try mirror.output([], frames: nil)
            default:
                if index == 5 {
                    try #require(recovery.canTry)
                    recovery.beginVerification(frames: 1536)
                }
                let reference = try mirror.output([], frames: nil)
                try #require(reference.count == 1536 * 12)
                _ = try recovery.output(reference.map { $0 * scale }, frames: 1536)
            }
        }
        try #require(!recovery.verifying)
        if scale == 1 {
            #expect(recovery.objectStart != nil)
        } else {
            #expect(recovery.objectStart == nil, "returned to a candidate scaled by \(scale)")
        }
    }
}

extension SceneRecoveryTests {
    private func damagedJOC(_ packets: [Int], copies: Int) throws -> URL {
        let url = try #require(Bundle.module.url(forResource: "joc-714.ec3", withExtension: nil, subdirectory: "Fixtures/Formats"))
        let clip = try Data(contentsOf: url)
        var bytes = Data()
        for _ in 0..<copies { bytes.append(clip) }
        for packet in packets { bytes[(packet + 1) * 4096 - 1] ^= 1 }
        return try copy(bytes, ext: "ec3")
    }

    private func checkBudget(_ decoder: PCMDecoding, losses: Int, returns: Int) throws {
        let view = try #require(decoder as? SceneRecoveryReporting)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 997))
        func drain() throws {
            while decoder.position < decoder.length {
                try decoder.decode(into: pcm)
                try #require(pcm.frameLength > 0)
            }
        }
        try drain()
        let marks = view.handoffs
        try #require(marks.losses.count == losses && marks.returns.count == returns)
        for trim: Int64 in [0, 113] {
            let timeline = marks.trimmed(by: trim)
            for (i, loss) in timeline.losses.enumerated() {
                #expect(!timeline.onBed(at: Double(loss - 1) / 48_000))
                #expect(timeline.onBed(at: Double(loss) / 48_000))
                guard i < returns else { continue }
                let back = timeline.returns[i]
                if i > 0 || returns < 3 { #expect(back - loss >= 48_000) }
                #expect(timeline.onBed(at: Double(back + 239) / 48_000))
                #expect(!timeline.onBed(at: Double(back + 240) / 48_000))
            }
            #expect(timeline.onBed(at: Double(decoder.length - trim - 1) / 48_000))
        }
        try decoder.seek(to: 0)
        #expect(view.handoffs.losses.isEmpty && view.handoffs.returns.isEmpty)
        try drain()
        #expect(view.handoffs.losses == marks.losses)
        #expect(view.handoffs.returns == marks.returns)
    }

    @Test("JOC rests through clustered faults, returns three times and resets on seek")
    func jocBudget() throws {
        let file = try damagedJOC([25, 87, 95, 150, 212, 275], copies: 13)
        defer { try? FileManager.default.removeItem(at: file) }
        let decoder = JOCDecoder(url: file, source: try ElementaryDolbySource(url: file), stream: nil)
        try decoder.open()
        try checkBudget(decoder, losses: 4, returns: 3)
        let hits: [Int64] = [25, 87, 150, 212]
        let losses = hits.map { (hit: Int64) -> Int64 in hit * 1536 - 1568 }
        #expect(decoder.handoffs.losses == losses)
    }

    @Test("A fault in the pending JOC window spends a slot without releasing the candidate")
    func interruption() throws {
        let file = try damagedJOC([25, 34, 87, 150, 212], copies: 11)
        defer { try? FileManager.default.removeItem(at: file) }
        let decoder = JOCDecoder(url: file, source: try ElementaryDolbySource(url: file), stream: nil)
        try decoder.open()
        try checkBudget(decoder, losses: 3, returns: 2)
        let hits: [Int64] = [25, 87, 150]
        let losses = hits.map { (hit: Int64) -> Int64 in hit * 1536 - 1568 }
        #expect(decoder.handoffs.losses == losses)
    }

    @Test("TrueHD returns on later major syncs, stops after three charges and resets on seek",
          .enabled(if: TrueHDScene.available))
    func trueHDBudget() throws {
        let clip = try Data(contentsOf: try #require(TrueHDScene.url))
        let units = TrueHDUnits.split(Array(clip)).units
        var bytes = Data()
        for _ in 0..<6 { bytes.append(clip) }
        for packet in [480, 2400, 4320, 7200, 9600] {
            let base = (packet / units.count) * clip.count
            let end = units.prefix(packet % units.count + 1).reduce(base) { $0 + $1.count }
            bytes[end - 1] ^= 1
        }
        let file = try copy(bytes, ext: "mlp")
        defer { try? FileManager.default.removeItem(at: file) }
        let decoder = try #require(SourceOpener.pcmDecoder(for: file) as? TrueHDObjectDecoder)
        try checkBudget(decoder, losses: 4, returns: 3)
        let hits: [Int64] = [480, 2400, 4320, 7200]
        let losses = hits.map { (hit: Int64) -> Int64 in hit * 40 }
        #expect(decoder.handoffs.losses == losses)
    }

    @Test("The signal path follows every return and starts a new budget at a gapless join")
    func gaplessBudget() throws {
        let file = try damagedJOC([25, 87, 150, 212], copies: 10)
        defer { try? FileManager.default.removeItem(at: file) }
        let run = SceneMixLatencyTests.Run()
        defer { run.engine.stopAndWait() }
        let a = PlayableItem(url: file), b = PlayableItem(url: file)
        run.engine.nextItemProvider = { $0.id == a.id ? b : nil }
        run.engine.play(a)
        func heard(_ item: PlayableItem, after start: Double, before end: Double, bed: Bool) -> Bool {
            run.reached(15) { snapshot in
                guard snapshot.item?.id == item.id, snapshot.position >= start, snapshot.position < end,
                      let path = snapshot.signalPath else { return false }
                if bed { return path.channelMixHeard && path.sceneMix == nil && path.decoderName.contains("channel bed") }
                return SceneMixWordingTests.renders(path) && path.sceneMix == .off
            }
        }
        try #require(heard(a, after: 0.8, before: 0.96, bed: true))
        try #require(heard(a, after: 1.3, before: 2.5, bed: false))
        try #require(heard(a, after: 2.9, before: 3.7, bed: true))
        try #require(heard(a, after: 4.1, before: 4.7, bed: false))
        try #require(heard(a, after: 5.0, before: 5.7, bed: true))
        try #require(heard(a, after: 6.2, before: 6.7, bed: false))
        try #require(heard(a, after: 7.2, before: 7.9, bed: true))
        try #require(heard(b, after: 0.8, before: 0.96, bed: true))
        try #require(heard(b, after: 1.3, before: 2.5, bed: false))
        #expect(run.outputs.withLock { $0.count } == 1)
    }
}

extension SceneRecoveryTests {
    @Test("An initial level failure spends a slot, and a marginal retry needs consecutive passes")
    func evidence() throws {
        let url = try #require(Bundle.module.url(forResource: "joc-714.ec3", withExtension: nil, subdirectory: "Fixtures/Formats"))
        let bytes = try Data(contentsOf: url)
        let recovery = try SceneRecovery(trueHD: false, layout: .surround714)
        let mirror = try SceneRecovery(trueHD: false, layout: .surround714)
        let initial = [Float](repeating: 0.05, count: 1536 * 12)
        // The mirror supplies the same decoded channels at the frozen gain.
        // Use a repeated active stretch so silence cannot qualify a window.
        var cursor = 0
        func send(_ count: Int, scale: Float, begin: Bool = false) throws {
            for i in 0..<count {
                let start = (cursor % 10) * 4096
                let packet = Array(bytes[start..<(start + 4096)])
                try recovery.enqueue(packet, frames: 1536)
                try mirror.enqueue(packet, frames: 1536)
                if cursor < 4 {
                    _ = try recovery.output(initial, frames: 1536)
                    _ = try mirror.output(initial, frames: 1536)
                } else {
                    let bed = try mirror.output([], frames: nil)
                    if begin && i == 0 {
                        try #require(recovery.canTry)
                        recovery.beginVerification(frames: 1536)
                    }
                    if recovery.verifying {
                        _ = try recovery.output(bed.map { $0 * scale }, frames: 1536)
                    } else {
                        _ = try recovery.output([], frames: nil)
                    }
                }
                cursor += 1
            }
        }
        try send(5, scale: 1)
        try send(9, scale: 1.25, begin: true)
        try #require(!recovery.verifying && recovery.onBed && !recovery.canTry)
        try send(18, scale: 1)
        try send(9, scale: 1.15, begin: true)
        try #require(recovery.verifying && recovery.onBed)
        // A 1.94 dB gap now defers the decision and clears the earlier pass.
        try send(5, scale: 1.25)
        try send(5, scale: 1.15)
        try #require(recovery.verifying && recovery.onBed)
        let marker = Int64(cursor * 1536)
        try send(5, scale: 1.15)
        #expect(recovery.objectStart == marker)
        #expect(!recovery.onBed && !recovery.verifying)
    }
}

extension SceneRecoveryTests {
    @Test("A transient shared by both mixes passes, an isolated burst or reversal does not")
    func localAgreement() {
        var bed = [Float](repeating: 0, count: 7680 * 12)
        for f in 0..<7680 { bed[12 * f] = 0.01 }
        var scene = bed
        for f in 240..<320 { scene[12 * f] = -0.01 }
        #expect(!SceneRecovery.consistent(scene, with: bed, gain: 1, layout: .surround714))
        scene = bed
        scene[6624 * 12] = 0.9
        scene[7679 * 12 + 3] = 0.8
        #expect(!SceneRecovery.consistent(scene, with: bed, gain: 1, layout: .surround714))
        #expect(SceneRecovery.consistent(scene, with: scene, gain: 1, layout: .surround714))
    }

    @Test("A retry checks the last packet and leaves the gain alone on the next loss", arguments: [0, 3])
    func lateMismatch(_ channel: Int) throws {
        let url = try #require(Bundle.module.url(forResource: "joc-714.ec3", withExtension: nil, subdirectory: "Fixtures/Formats"))
        let bytes = try Data(contentsOf: url)
        let recovery = try SceneRecovery(trueHD: false, layout: .surround714)
        let mirror = try SceneRecovery(trueHD: false, layout: .surround714)
        var packet = 0
        func enqueue() throws -> [Float] {
            let start = packet % 10 * 4096
            packet += 1
            let data = Array(bytes[start..<(start + 4096)])
            try recovery.enqueue(data, frames: 1536)
            try mirror.enqueue(data, frames: 1536)
            return mirror.waiting()
        }
        for _ in 0..<5 { _ = try recovery.output(enqueue(), frames: 1536) }
        for attempt in 1...2 {
            _ = try enqueue()
            _ = try recovery.output([], frames: nil)
            while !recovery.canTry && packet < 100 {
                _ = try enqueue()
                _ = try recovery.output([], frames: nil)
            }
            try #require(recovery.canTry)
            recovery.beginVerification(frames: 1536)
            for index in 0..<9 {
                let bed = try enqueue()
                var scene = bed
                if attempt == 2 && index == 8 {
                    // Frame 6,624 is 480 frames into the fifth packet after warm-up.
                    for f in 480..<1536 { scene[f * 12 + channel] = 0.8 }
                }
                let output = try recovery.output(scene, frames: 1536)
                if attempt == 2 && index == 8 {
                    #expect(output.suffix(bed.count).elementsEqual(bed))
                }
            }
            #expect(recovery.handoffs.returns.count == 1)
        }
        let bed = try enqueue()
        let next = try recovery.output([], frames: nil)
        #expect(next.elementsEqual(bed))
        #expect(recovery.measuredGain == 1)
    }
}

extension SceneRecoveryTests {
    @Test("A crossfade shows the incoming mix at and after the midpoint", arguments: [91, 110])
    func overlapStatus(_ fault: Int) throws {
        let clean = try SceneMixTests.repeatedJOC(12)
        let damaged = try damagedJOC([fault, fault + 2], copies: 12)
        let run = SceneMixLatencyTests.Run()
        defer {
            run.engine.stopAndWait()
            for file in [clean, damaged] { try? FileManager.default.removeItem(at: file) }
        }
        var settings = EngineSettings()
        settings.deviceUID = "sim-1"
        settings.atmosBySystem = false
        settings.transitions.enabled = true
        settings.transitions.trimSilence = false
        settings.transitions.crossfadeSeconds = 6
        run.engine.update(settings: settings)
        run.engine.setSceneMix(.objects)
        let a = PlayableItem(url: clean), b = PlayableItem(url: damaged)
        run.engine.nextItemProvider = { $0.id == a.id ? b : nil }
        run.engine.play(a)
        try #require(run.reached { $0.item?.id == a.id && $0.signalPath?.sceneMix == .objects })
        try #require(run.reached(20) {
            $0.item?.id == a.id && $0.signalPath?.transition?.audible == true && $0.signalPath?.channelMixHeard == false
        })
        #expect(run.reached(15) { snapshot in
            guard snapshot.item?.id == b.id, snapshot.position >= max(3, Double(fault) * 0.032),
                  snapshot.position < 5.4, let path = snapshot.signalPath else { return false }
            return path.transition?.audible == true && path.channelMixHeard && path.sceneMix == nil
        })
    }
}
