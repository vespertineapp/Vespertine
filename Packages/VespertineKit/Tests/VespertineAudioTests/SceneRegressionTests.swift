// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import CoreAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Immersive routing and replay")
struct SceneRegressionTests {
    func fixture(_ name: String) -> URL {
        Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/Formats")!
    }

    @Test("Changing only the HDMI carrier request invalidates the held AC-4 probe")
    func carrierChanges() throws {
        func receiver(_ id: UInt32, _ rate: Double) -> OutputDevice {
            let link = EncodedFormat(formatID: DolbyAC4.formatID, minRate: rate, maxRate: rate, channels: 2)
            return OutputDevice(id: id, uid: "hdmi-\(id)", name: "Test", manufacturer: "", modelUID: nil,
                                transport: .hdmi, nominalSampleRate: 48_000, capabilities: TrueHDOutputTests.receiver([link]),
                                hasHardwareVolume: false, isDefault: id == 1)
        }
        let a = receiver(1, 48_000), b = receiver(2, 192_000)
        let engine = PlaybackEngine()
        defer { engine.stopAndWait() }
        engine.outputListing = { [a, b] in [a, b] }
        engine.sessionFactory = { _, plan in
            let session = try OutputSession(simulating: plan, rate: plan.deviceSampleRate, bufferFrames: 512)
            session.simulated!.held = true
            return session
        }
        func reached(_ mode: OutputPlan.Mode, _ rate: Double) -> Bool {
            let deadline = Date().addingTimeInterval(3)
            repeat {
                if let plan = engine.snapshot.signalPath?.plan, plan.mode == mode, plan.deviceSampleRate == rate { return true }
                Thread.sleep(forTimeInterval: 0.01)
            } while Date() < deadline
            return false
        }
        var settings = EngineSettings()
        settings.deviceUID = a.uid
        engine.update(settings: settings)
        engine.play(PlayableItem(url: fixture("ajoc-move.ac4")))
        try #require(reached(.pcm, 48_000))
        settings.bitstreamDeviceUIDs = [a.uid, b.uid]
        engine.update(settings: settings)
        #expect(reached(.bitstream, 48_000))
        settings.deviceUID = b.uid
        engine.update(settings: settings)
        #expect(reached(.bitstream, 192_000))
    }

    @Test("A gapless boundary cannot reuse a converter across a centre/sub swap")
    func destinationOrder() {
        var plan = OutputPlan(mode: .pcm, deviceSampleRate: 48_000, decodedSampleRate: 48_000,
                              physicalBitDepth: 24, channels: 16, dsdConvertedToPCM: false, reason: "")
        plan.routeLabels = ImmersiveLayout.surround916.roles.map(\.channelLabel)
        var swapped = plan
        swapped.routeLabels?.swapAt(2, 3)
        #expect(!plan.isDeviceCompatible(with: swapped))
        #expect(DeviceMonitor.formatAddresses.contains {
            $0.mSelector == kAudioDevicePropertyPreferredChannelLayout && $0.mScope == kAudioObjectPropertyScopeOutput
        })
    }

    @Test("A secondary-only sub receives the primary LFE after permutation", arguments: [kAudioChannelLabel_LFE2, kAudioChannelLabel_LFE3])
    func subAlias(_ label: AudioChannelLabel) throws {
        let source = ImmersiveLayout.surround916.roles.map(\.channelLabel)
        var outputs = source
        outputs[3] = label
        outputs.swapAt(2, 3)
        let map = try #require(ChannelLayouts.speakerMap(source: source, outputs: outputs))
        #expect(map[2] == 3 && map[3] == 2)
        #expect(Set(map) == Set(0..<16))
        #expect(ChannelLayouts.speakerMap(source: [kAudioChannelLabel_LFEScreen], outputs: [label, kAudioChannelLabel_LFEScreen]) == [-1, 0])
    }

    @Test("Carrier status checks link width independently from the rendered bed", arguments: [2, 8, 16])
    func carrierBadge(_ width: Int) {
        let channels = width == 16 ? 2 : width
        let rate = channels == 2 && width != 16 ? 768_000.0 : 192_000
        let device = TrueHDOutputTests.receiver([TrueHDOutputTests.mat(rate, channels: channels)])
        let source = SourceFormat(encoding: width == 16 ? .lossy : .pcm,
                                  codec: width == 16 ? DolbyAtmos.codecName : "Dolby Atmos (TrueHD)",
                                  sampleRate: 48_000, bitDepth: nil, channels: width == 16 ? 16 : 12)
        let plan = FormatPlanner.plan(source: source, device: device, bitstream: true)
        let link = AppliedFormat(sampleRate: rate, physicalBitDepth: 16, physicalIsInteger: true,
                                 virtualChannels: channels, exclusive: true, bufferFrames: 512)
        let path = SignalPath(source: source, decoderName: "", plan: plan, applied: link, deviceName: "AVR", deviceUID: "test",
                              deviceProfile: DeviceProfile(kind: .usbDAC, tag: "USB", canBeBitPerfect: true, symbol: "x"),
                              volume: .hardware, replayGainDB: nil)
        #expect(path.statusLine.hasPrefix("BITSTREAM"))
        var bad = path
        bad.applied.exclusive = false
        #expect(!bad.statusLine.hasPrefix("BITSTREAM"))
        bad = path
        bad.concealedFrames = 1
        #expect(!bad.statusLine.hasPrefix("BITSTREAM"))
        bad = path
        bad.volume = .digital(dB: -6)
        #expect(!bad.statusLine.hasPrefix("BITSTREAM"))
        bad = path
        bad.applied.physicalFormatKnown = false
        #expect(!bad.statusLine.hasPrefix("BITSTREAM"))
    }

    @Test("A superseding command cancels scene seeks", arguments: ["ajoc-move.ac4", "joc-714.ec3", "atmos-scene.thd"])
    func cancelledSeek(_ name: String) throws {
        let decoder = try SourceOpener.pcmDecoder(for: fixture(name))
        #expect(throws: CancellationError.self) {
            try NetworkPlaybackCache.cancellingReads(when: { true }) { try decoder.seek(to: decoder.length / 2) }
        }
    }

    @Test("A packet reader must count access units instead of rounding unknown timestamps")
    func packetClock() throws {
        let url = fixture("atmos-scene.thd")
        let units = TrueHDUnits.split(Array(try Data(contentsOf: url))).units
        let source = try FFmpegTrueHDSource(url: url)
        for index in [1701, 769, 1800, 0] {
            let major = try #require(units[0...index].lastIndex(where: TrueHDUnits.hasMajorSync))
            let at = try source.seek(toSample: Int64(index * 40 + 19))
            #expect(at == Int64(major * 40))
            let actual = try source.next()
            #expect(actual == units[major])
        }
    }
}

extension SceneRegressionTests {
    // Two TrueHD tracks at millisecond resolution. Offsetting the entire cluster
    // keeps presentation time distinct from the decoded sample ordinal.
    private func container() throws -> URL {
        func element(_ id: [UInt8], _ data: [UInt8]) -> [UInt8] {
            let n = data.count
            let size: [UInt8] = [0x10, UInt8(n >> 16), UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]
            return id + size + data
        }
        let header = element([0x1a, 0x45, 0xdf, 0xa3], element([0x42, 0x82], Array("matroska".utf8)))
        let scale = element([0x2a, 0xd7, 0xb1], [0x0f, 0x42, 0x40])
        let duration = withUnsafeBytes(of: Double(2171).bitPattern.bigEndian) { Array($0) }
        let info = element([0x15, 0x49, 0xa9, 0x66], scale + element([0x44, 0x89], duration))
        let rate = withUnsafeBytes(of: Double(48_000).bitPattern.bigEndian) { Array($0) }
        let audio = element([0xe1], element([0xb5], rate) + element([0x9f], [8]))
        func track(_ id: UInt8) -> [UInt8] {
            let fields = element([0xd7], [id]) + element([0x73, 0xc5], [id]) + element([0x83], [2])
            return element([0xae], fields + element([0x86], Array("A_TRUEHD".utf8)) + audio)
        }
        let tracks = element([0x16, 0x54, 0xae, 0x6b], track(1) + track(2))
        var blocks = element([0xe7], [171])
        let units = TrueHDUnits.split(Array(try Data(contentsOf: fixture("atmos-scene.thd")))).units
        for (i, unit) in units.enumerated() {
            let time = (i * 40 + 24) / 48
            let flags: UInt8 = TrueHDUnits.hasMajorSync(unit) ? 128 : 0
            for id: UInt8 in [0x81, 0x82] {
                let bytes = id == 0x81 && i == 1900 ? units[1899] : unit
                let prefix: [UInt8] = [id, UInt8(time >> 8), UInt8(truncatingIfNeeded: time), flags]
                blocks += element([0xa3], prefix + bytes)
            }
        }
        let cluster = element([0x1f, 0x43, 0xb6, 0x75], blocks)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mka")
        try Data(header + element([0x18, 0x53, 0x80, 0x67], info + tracks + cluster)).write(to: out)
        return out
    }

    @Test("Damage from a later packet cannot poison a clean restart")
    func seekClearsDamage() throws {
        let packets = try FFmpegTrueHDSource(url: fixture("atmos-scene.thd"))
        _ = try packets.next()
        // Feed the packet boundary directly. A demuxer may drop partial tails.
        packets.enqueue([0, 12, 0])
        try #require(packets.damagedPackets > 0)
        _ = try packets.seek(toSample: 0)
        #expect(packets.damagedPackets == 0)
    }

    @Test("Offset Matroska track two preserves every channel at coarse timestamps")
    func selectedStream() throws {
        let url = try container()
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = try TrueHDObjectDecoder(url: url, stream: 1)
        try decoder.open()
        let reference = try SourceOpener.pcmDecoder(for: fixture("atmos-scene.thd"))
        let all = try #require(AVAudioPCMBuffer(pcmFormat: reference.processingFormat, frameCapacity: 96_000))
        try reference.decode(into: all)
        try #require(all.frameLength == 96_000)
        let b = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 1_001))
        for start in [75_991, 120, 0, 94_999] {
            try decoder.seek(to: Int64(start))
            try decoder.decode(into: b)
            try #require(b.frameLength == 1_001)
            for c in 0..<12 {
                let slice = UnsafeBufferPointer(start: all.floatChannelData![c] + start, count: 1_001)
                #expect(slice.elementsEqual(UnsafeBufferPointer(start: b.floatChannelData![c], count: 1_001)), "sample \(start) plane \(c)")
            }
        }
        let packets = try FFmpegTrueHDSource(url: url, stream: 1)
        let units = TrueHDUnits.split(Array(try Data(contentsOf: fixture("atmos-scene.thd")))).units
        for i in units.indices where TrueHDUnits.hasMajorSync(units[i]) {
            let position = try packets.seek(toSample: Int64(i * 40 + 18))
            #expect(position == Int64(i * 40))
        }
    }
}
