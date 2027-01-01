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
    /// FFmpeg's TrueHD encoder, 5.1 at 48 kHz, 1178 access units. Packet tests need no object presentation.
    static let plainTrueHD = Bundle.module.url(forResource: "truehd-tones.thd", withExtension: nil, subdirectory: "Fixtures")!
    static let objectsOff = !TrueHDScene.available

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

    @Test("A configured centre/sub swap reopens the output; unnamed outputs join, each song routed by its own converter")
    func destinationOrder() {
        var plan = OutputPlan(mode: .pcm, deviceSampleRate: 48_000, decodedSampleRate: 48_000,
                              physicalBitDepth: 24, channels: 16, dsdConvertedToPCM: false, reason: "")
        plan.destinationLabels = ImmersiveLayout.surround916.roles.map(\.channelLabel)
        var swapped = plan
        swapped.destinationLabels?.swapAt(2, 3)
        #expect(!plan.isDeviceCompatible(with: swapped))
        // Unnamed outputs: every song gets its own converter, so a different source order joins gaplessly
        // (MultichannelDeviceTests.sameCountDifferentLayout renders it).
        var unnamed = OutputPlan(mode: .pcm, deviceSampleRate: 48_000, decodedSampleRate: 48_000,
                                 physicalBitDepth: 24, channels: 16, dsdConvertedToPCM: false, reason: "")
        unnamed.routeLabels = ImmersiveLayout.surround916.roles.map(\.channelLabel)
        var reordered = unnamed
        reordered.routeLabels?.swapAt(2, 3)
        #expect(unnamed.isDeviceCompatible(with: reordered))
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
        // The 16-channel render is DD+ Atmos. Its two-channel carrier is cec3,
        // while the two TrueHD cases use MAT.
        let id = width == 16 ? BitstreamFormat.eac3LinkFormatID : BitstreamFormat.trueHDFormatID
        let device = TrueHDOutputTests.receiver([EncodedFormat(formatID: id, minRate: rate, maxRate: rate, channels: channels)])
        let source = SourceFormat(encoding: width == 16 ? .lossy : .pcm,
                                  codec: width == 16 ? DolbyAtmos.codecName : "Dolby Atmos (TrueHD)",
                                  sampleRate: 48_000, bitDepth: nil, channels: width == 16 ? 16 : 12)
        let plan = FormatPlanner.plan(source: source, device: device, bitstream: true)
        #expect(plan.carrier == .encoded(id, rate: rate, channels: channels))
        if width == 16 {
            let onlyMAT = TrueHDOutputTests.receiver([TrueHDOutputTests.mat(rate, channels: channels)])
            #expect(FormatPlanner.plan(source: source, device: onlyMAT, bitstream: true).mode == .pcm)
        }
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
        bad = path
        bad.deviceProfile.canBeBitPerfect = false
        #expect(!bad.statusLine.hasPrefix("BITSTREAM"))
        bad = path
        bad.plan.deviceSampleRate = 96_000
        bad.applied.sampleRate = 96_000
        #expect(!bad.statusLine.hasPrefix("BITSTREAM"))
        bad = path
        bad.foldedOnto = "stereo"
        #expect(!bad.statusLine.hasPrefix("BITSTREAM"))
    }

    static let sceneFiles = ["ajoc-move.ac4", "joc-714.ec3"] + (TrueHDScene.available ? ["atmos-scene"] : [])

    @Test("A superseding command cancels scene seeks", arguments: sceneFiles)
    func cancelledSeek(_ name: String) throws {
        let decoder = try SourceOpener.pcmDecoder(for: name == "atmos-scene" ? TrueHDScene.url! : fixture(name))
        #expect(throws: CancellationError.self) {
            try NetworkPlaybackCache.cancellingReads(when: { true }) { try decoder.seek(to: decoder.length / 2) }
        }
    }

    @Test("A packet reader must count access units instead of rounding unknown timestamps")
    func packetClock() throws {
        let url = Self.plainTrueHD
        let units = TrueHDUnits.split(Array(try Data(contentsOf: url))).units
        try #require(units.count == 1178)
        let source = try FFmpegTrueHDSource(url: url)
        for index in [1101, 769, 1170, 0] {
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
    private func container(_ source: URL) throws -> URL {
        let units = TrueHDUnits.split(Array(try Data(contentsOf: source))).units
        func element(_ id: [UInt8], _ data: [UInt8]) -> [UInt8] {
            let n = data.count
            let size: [UInt8] = [0x10, UInt8(n >> 16), UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]
            return id + size + data
        }
        let header = element([0x1a, 0x45, 0xdf, 0xa3], element([0x42, 0x82], Array("matroska".utf8)))
        let scale = element([0x2a, 0xd7, 0xb1], [0x0f, 0x42, 0x40])
        let duration = withUnsafeBytes(of: Double(units.count * 40 / 48 + 171).bitPattern.bigEndian) { Array($0) }
        let info = element([0x15, 0x49, 0xa9, 0x66], scale + element([0x44, 0x89], duration))
        let rate = withUnsafeBytes(of: Double(48_000).bitPattern.bigEndian) { Array($0) }
        let audio = element([0xe1], element([0xb5], rate) + element([0x9f], [8]))
        func track(_ id: UInt8) -> [UInt8] {
            let fields = element([0xd7], [id]) + element([0x73, 0xc5], [id]) + element([0x83], [2])
            return element([0xae], fields + element([0x86], Array("A_TRUEHD".utf8)) + audio)
        }
        let tracks = element([0x16, 0x54, 0xae, 0x6b], track(1) + track(2))
        var blocks = element([0xe7], [171])
        let broken = units.count * 19 / 24
        for (i, unit) in units.enumerated() {
            let time = (i * 40 + 24) / 48
            let flags: UInt8 = TrueHDUnits.hasMajorSync(unit) ? 128 : 0
            for id: UInt8 in [0x81, 0x82] {
                let bytes = id == 0x81 && i == broken ? units[broken - 1] : unit
                let prefix: [UInt8] = [id, UInt8(time >> 8), UInt8(truncatingIfNeeded: time), flags]
                blocks += element([0xa3], prefix + bytes)
            }
        }
        let cluster = element([0x1f, 0x43, 0xb6, 0x75], blocks)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mka")
        try Data(header + element([0x18, 0x53, 0x80, 0x67], info + tracks + cluster)).write(to: out)
        return out
    }

    @Test("A TrueHD stream without an object presentation stays on the channel decoder")
    func plainTrueHDRefusesObjects() throws {
        #expect(throws: (any Error).self) {
            let decoder = try TrueHDObjectDecoder(url: Self.plainTrueHD, stream: nil)
            try decoder.open()
        }
        let source = try SourceOpener.probe(Self.plainTrueHD)
        #expect(source.format.codec != "Dolby Atmos (TrueHD)")
        #expect(!source.decoderName.contains("oadec"))
        #expect(source.format.channels == 6)
        #expect(!(try SourceOpener.pcmDecoder(for: Self.plainTrueHD) is TrueHDObjectDecoder))
    }

    @Test("Damage from a later packet cannot poison a clean restart")
    func seekClearsDamage() throws {
        let packets = try FFmpegTrueHDSource(url: Self.plainTrueHD)
        _ = try packets.next()
        // Feed the packet boundary directly. A demuxer may drop partial tails.
        packets.enqueue([0, 12, 0])
        try #require(packets.damagedPackets > 0)
        _ = try packets.seek(toSample: 0)
        #expect(packets.damagedPackets == 0)
    }

    @Test("Track two of an offset Matroska file seeks to major syncs by access unit count")
    func selectedPackets() throws {
        let url = try container(Self.plainTrueHD)
        defer { try? FileManager.default.removeItem(at: url) }
        let packets = try FFmpegTrueHDSource(url: url, stream: 1)
        let units = TrueHDUnits.split(Array(try Data(contentsOf: Self.plainTrueHD))).units
        var checked = 0
        for i in units.indices where TrueHDUnits.hasMajorSync(units[i]) {
            let position = try packets.seek(toSample: Int64(i * 40 + 18))
            #expect(position == Int64(i * 40))
            checked += 1
        }
        #expect(checked == 74)
    }

    @Test("Offset Matroska track two preserves every channel at coarse timestamps", .disabled(if: objectsOff))
    func selectedStream() throws {
        let scene = TrueHDScene.url!
        let url = try container(scene)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = try TrueHDObjectDecoder(url: url, stream: 1)
        try decoder.open()
        let reference = try SourceOpener.pcmDecoder(for: scene)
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
        try decoder.decode(into: b)
        #expect(b.frameLength == 0)
        #expect(decoder.length == 96_000)
        let packets = try FFmpegTrueHDSource(url: url, stream: 1)
        let units = TrueHDUnits.split(Array(try Data(contentsOf: scene))).units
        for i in units.indices where TrueHDUnits.hasMajorSync(units[i]) {
            let position = try packets.seek(toSample: Int64(i * 40 + 18))
            #expect(position == Int64(i * 40))
        }
    }
}

extension SceneRegressionTests {
    @Test("The same configured width can have different speaker assignments")
    func configuredLayout() throws {
        let order = ImmersiveLayout.surround916.roles.map(\.channelLabel)
        var device = TrueHDOutputTests.receiver(nil)
        device.outputChannels = 16
        device.speakerLayoutChannels = 16
        device.speakerLabels = order
        let file = SourceFormat(encoding: .pcm, codec: "WAV", sampleRate: 48_000, bitDepth: 24, channels: 16, channelLabels: order)
        let first = FormatPlanner.plan(source: file, device: device)
        device.speakerLabels?.swapAt(2, 3)
        let second = FormatPlanner.plan(source: file, device: device)
        #expect(!first.isDeviceCompatible(with: second))
        let labels = try #require(second.destinationLabels)
        let speakers = try #require(ChannelLayouts.layout(labels: labels))
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: speakers)
        let scene = ImmersiveLayout.surround916.format
        let map = try #require(OutputSession.speakerMap(from: scene, to: format, plan: second))
        #expect(map[2] == 3 && map[3] == 2)
        let input = try #require(AVAudioPCMBuffer(pcmFormat: scene, frameCapacity: 32))
        input.frameLength = 32
        for c in 0..<16 {
            input.floatChannelData![c].update(repeating: 0, count: 32)
            input.floatChannelData![c][c] = 1
        }
        let output = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32))
        let converter = try #require(OutputSession.converter(from: scene, to: format, plan: second))
        try converter.convert(to: output, from: input)
        try #require(output.frameLength == 32)
        for c in 0..<16 {
            let row = UnsafeBufferPointer(start: output.floatChannelData![c], count: 32)
            #expect(row[map[c]] == 1 && row.filter { $0 != 0 }.count == 1)
        }
    }

    @Test("A carrier-only preflight belongs to a set of eligible rates")
    func carrierOnly() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ac4")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([0xac, 0x40, 0, 5, 0x80, 7, 0x70, 0xa5, 0xa5]).write(to: url)
        let link = try SourceOpener.probe(url, ac4Rates: [48_000, 192_000])
        #expect(link.format.codec == DolbyAC4.codecName)
        #expect(link.matchesScene(.surround714, estimateIMS: false, ac4Rates: [192_000, 48_000]))
        #expect(!link.matchesScene(.surround714, estimateIMS: false, ac4Rates: [192_000]))
        #expect(!link.matchesScene(.surround714, estimateIMS: false))
    }

    @Test("Bed override, library inspection and receiver remain independent", .disabled(if: objectsOff))
    func trueHDBed() throws {
        let url = TrueHDScene.url!
        let bed = try SourceOpener.probe(url, renderTrueHDObjects: false)
        let scene = try SourceOpener.probe(url)
        let inspected = try SourceInspector.inspectContainer(url)
        #expect(inspected.format.channels == bed.format.channels)
        #expect(scene.format.bedChannels == bed.format.channels)
        #expect(bed.format.channels < 12 && bed.decoderName.contains("bed"))
        #expect(!scene.matchesScene(.surround714, estimateIMS: false, renderTrueHDObjects: false))
        #expect(!bed.matchesScene(.surround714, estimateIMS: false))
        let receiver = TrueHDOutputTests.receiver([TrueHDOutputTests.mat(768_000, channels: 2)])
        func burst(_ probe: ProbedSource) throws -> [Int16] {
            let plan = FormatPlanner.plan(source: probe.format, device: receiver, bitstream: true)
            let decoder = try SourceOpener.decoder(for: probe, plan: plan, item: PlayableItem(url: url))
            let b = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 15_360))
            try decoder.decode(into: b)
            try #require(b.frameLength == 15_360)
            return Array(UnsafeBufferPointer(start: b.int16ChannelData![0], count: 30_720))
        }
        let original = try burst(bed)
        let rendered = try burst(scene)
        #expect(original.elementsEqual(rendered))
        let plan = FormatPlanner.plan(source: scene.format, device: receiver, bitstream: true)
        let container = try container(url)
        defer { try? FileManager.default.removeItem(at: container) }
        let selected = try SourceOpener.probe(container, audioStream: 1)
        let left = try SourceOpener.decoder(for: bed, plan: plan, item: PlayableItem(url: url))
        let right = try SourceOpener.decoder(for: selected, plan: plan, item: PlayableItem(url: container, audioStream: 1))
        let a = try #require(AVAudioPCMBuffer(pcmFormat: left.processingFormat, frameCapacity: 12_701))
        let b = try #require(AVAudioPCMBuffer(pcmFormat: right.processingFormat, frameCapacity: 12_701))
        var compared = 0
        repeat {
            try left.decode(into: a)
            try right.decode(into: b)
            try #require(a.frameLength == b.frameLength)
            let words = Int(a.frameLength) * 2
            let reference = UnsafeBufferPointer(start: a.int16ChannelData![0], count: words)
            #expect(reference.elementsEqual(UnsafeBufferPointer(start: b.int16ChannelData![0], count: words)))
            compared += words
        } while a.frameLength != 0
        // FFmpeg writes 100 complete bursts. A 101st carries the remaining units.
        #expect(compared == 101 * 30_720)
        #expect(right.length == right.position)
    }

    @Test("Cancellation is polled while rebuilding a timeline", .disabled(if: objectsOff))
    func midSeek() throws {
        let decoder = try SourceOpener.pcmDecoder(for: TrueHDScene.url!)
        var count = 0
        #expect(throws: CancellationError.self) {
            try NetworkPlaybackCache.cancellingReads(when: { count += 1; return count >= 40 }) { try decoder.seek(to: 82_333) }
        }
        #expect(count >= 40 && decoder.position < 82_333)
        try decoder.seek(to: 23_555)
        #expect(decoder.position == 23_555)
    }
}

extension SceneRegressionTests {
    @Test("A cancelled raw stream duration scan never installs a partial decoder")
    func interruptDurationScan() throws {
        let reader = FFmpegDecoder(url: Self.plainTrueHD)
        var count = 0
        #expect(throws: CancellationError.self) {
            try NetworkPlaybackCache.cancellingReads(when: { count += 1; return count == 32 }) {
                try reader.open()
            }
        }
        #expect(count >= 32 && !reader.isOpen)
        try reader.open()
        #expect(reader.length == 47_120)
    }
}
