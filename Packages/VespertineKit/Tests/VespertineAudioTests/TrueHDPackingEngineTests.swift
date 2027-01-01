// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Foundation
import Testing
@testable import VespertineAudio

/// The engine with "Keep speakers in place" on, on a simulated HDMI receiver: stereo packs as stereo TrueHD, pause and
/// seek keep the carrier running (no relock), a 5.1 song at another rate follows in the same carrier as a new TrueHD
/// stream, the time shown accounts for the packing delay, and stopping lets the device go.
extension TrueHDPackingTests {
    static func writeWAV(rate: Double, channels: Int, seconds: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-pack-\(UUID()).wav")
        let layout = AVAudioChannelLayout(layoutTag: channels == 6 ? kAudioChannelLayoutTag_MPEG_5_1_A : kAudioChannelLayoutTag_Stereo)!
        var settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                                       AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        settings[AVChannelLayoutKey] = Data(bytes: layout.layout, count: MemoryLayout<AudioChannelLayout>.size)
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        for c in 0..<channels {
            let f = 220.0 * Double(c + 1)
            for i in 0..<Int(frames) { buffer.floatChannelData![c][i] = Float(0.25 * sin(2 * .pi * f * Double(i) / rate)) }
        }
        try file.write(from: buffer)
        return url
    }

    @Test("The engine packs stereo, holds the carrier through pause and seek, moves to 5.1 in the same carrier, and lets it go on stop")
    func engine() throws {
        let stereo = try Self.writeWAV(rate: 48_000, channels: 2, seconds: 8)
        let surround = try Self.writeWAV(rate: 96_000, channels: 6, seconds: 4)
        defer { for url in [stereo, surround] { try? FileManager.default.removeItem(at: url) } }
        var caps = TrueHDOutputTests.receiver([TrueHDOutputTests.mat(768_000, channels: 2)])
        caps.encodedFormats?.append(EncodedFormat(formatID: BitstreamFormat.trueHDThirdFormatID, minRate: 768_000, maxRate: 768_000, channels: 2))
        let device = OutputDevice(id: 4270, uid: "sim-pack", name: "HDMI receiver", manufacturer: "", modelUID: nil, transport: .hdmi,
                                  nominalSampleRate: 48_000, capabilities: caps, hasHardwareVolume: false, isDefault: true)
        #expect(TrueHDPacking.offered(by: caps))
        let engine = PlaybackEngine()
        let carriers = Locked<[TrueHDCarrier]>([])
        let plain = Locked(0)
        engine.outputListing = { [device] }
        engine.sessionFactory = { [carriers, plain] (_: OutputDevice, plan: OutputPlan) throws -> OutputSession in
            guard let pack = plan.packed else {
                plain.withLock { $0 += 1 }
                return try OutputSession(simulating: plan, rate: plan.deviceSampleRate)
            }
            let carrier = try carriers.withLock { (list: inout [TrueHDCarrier]) throws -> TrueHDCarrier in
                if let last = list.last, last.isAlive, last.carrierRate == pack.carrierRate { return last }
                let made = try TrueHDCarrier(simulating: pack, rate: plan.deviceSampleRate)
                list.append(made)
                return made
            }
            return try OutputSession(simulatingPacked: plan, carrier: carrier)
        }
        var settings = EngineSettings()
        settings.deviceUID = device.uid
        settings.packTrueHDDeviceUIDs = [device.uid]
        engine.update(settings: settings)
        defer { engine.stopAndWait() }
        // Asked again after a seek: the stereo song is always followed by the 5.1 one, and that by nothing.
        engine.nextItemProvider = { item in item.url == stereo ? PlayableItem(url: surround) : nil }

        func wait(_ seconds: Double, until done: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline { if done() { return true }; Thread.sleep(forTimeInterval: 0.01) }
            return done()
        }
        func bursts() -> Int { carriers.withLock { $0.last?.statistics.bursts ?? 0 } }

        engine.play(PlayableItem(url: stereo))
        try #require(wait(10) { engine.snapshot.state == .playing && engine.snapshot.position > 0.5 }, "the song never played")
        let path = try #require(engine.snapshot.signalPath)
        #expect(path.plan.packed?.channels == 2 && path.plan.deviceSampleRate == 48_000, "packed as \(String(describing: path.plan.packed)) at \(path.plan.deviceSampleRate)")
        #expect(path.plan.reason.contains("Dolby TrueHD stereo at 48 kHz"), "reason: \(path.plan.reason)")
        #expect(carriers.withLock { $0.count } == 1 && plain.withLock { $0 } == 0)
        let carrier = try #require(carriers.withLock { $0.first })
        // What is shown is what is heard: behind the render by the packing delay, never ahead of the carrier.
        let session = try #require(engine.currentSessionForTesting)
        let lead = Double(session.renderLead) / session.applied.sampleRate
        print("TrueHD packing in the engine: render lead \(Int(lead * 1000)) ms")
        #expect(lead > 0.02 && lead < 0.2)

        // Pause: the time stops, the carrier goes on (silence in the same stream: nothing for the receiver to relock).
        engine.pause()
        #expect(wait(2) { engine.snapshot.state == .paused })
        Thread.sleep(forTimeInterval: 0.2)
        let pausedAt = engine.snapshot.position
        let burstsPaused = bursts()
        Thread.sleep(forTimeInterval: 0.8)
        #expect(abs(engine.snapshot.position - pausedAt) < 0.001, "the time moved while paused: \(pausedAt) → \(engine.snapshot.position)")
        #expect(bursts() > burstsPaused, "the carrier stopped while paused")
        #expect(carrier.isAlive && carrier.statistics.streams == 1)

        engine.resume()
        #expect(wait(3) { engine.snapshot.state == .playing && engine.snapshot.position > pausedAt + 0.2 }, "didn't resume")

        // Seek: the carrier and its stream stay; the time is the new place, not the old one.
        engine.seek(to: 5)
        #expect(wait(3) { engine.snapshot.position >= 5 && engine.snapshot.position < 6.5 }, "seek: \(engine.snapshot.position)")
        #expect(carrier.isAlive && carrier.statistics.streams == 1 && carriers.withLock { $0.count } == 1)

        // The 5.1 song at 96 kHz follows the stereo one in the same carrier: a new TrueHD stream, no new device format.
        #expect(wait(8) { engine.snapshot.signalPath?.plan.packed?.channels == 6 }, "the 5.1 song never played packed")
        #expect(wait(3) { engine.snapshot.position > 0.5 && engine.snapshot.position < 4 })
        #expect(engine.snapshot.signalPath?.plan.deviceSampleRate == 96_000)
        #expect(carriers.withLock { $0.count } == 1 && carrier.isAlive, "the carrier was replaced for the next song")
        #expect(carrier.statistics.streams == 2 && carrier.streamFormat?.channels == 6)
        let stats = carrier.statistics
        #expect(stats.droppedBursts == 0 && stats.encodeErrors == 0 && stats.oversize == 0 && stats.checkFailures == 0,
                "\(stats)")

        // Stop lets the device go, as stopping PCM does.
        engine.stop()
        #expect(wait(3) { engine.snapshot.state == .stopped })
        #expect(wait(3) { !carrier.isAlive }, "the carrier kept the device after stop")
        print("TrueHD packing in the engine: \(stats.streams) streams, \(stats.bursts) bursts, \(stats.unitsEncoded) units in the 5.1 stream, largest \(stats.largestUnit) B")
    }
}
