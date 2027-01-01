// SPDX-License-Identifier: GPL-3.0-or-later

import CoreAudio
import Foundation
import Testing
@testable import VespertineAudio

/// Synthetic USB reports. Carrier families follow docs/DEVICES.md and Resources/dop-dacs.json.
/// The widths, delays and failure combinations are independent test inputs.
enum SweepDAC: String, CaseIterable, Sendable {
    case uac1, fixed48, missingFamily, integer768, packed24, high24, low24
    case dop64, dop128, dop256, missingCarrier
    case split, duplex, wide, balanced, mono
    case fixedVolume, master, perChannel, muteOnly, stepped, badDecibels
    case slow50, slow3000, early, newFormats, refused, lostAccess, wrongRate, unplugRate
    case unplugPlaying, unplugPaused, unplugSeek, newUID, twins, sleepWake

    var changesDuringPlayback: Bool {
        switch self {
        case .slow50, .slow3000, .early, .newFormats, .refused, .lostAccess, .wrongRate, .unplugRate,
             .unplugPlaying, .unplugPaused, .unplugSeek, .newUID, .twins, .sleepWake: true
        default: false
        }
    }

    var rates: [Double] {
        switch self {
        case .fixed48: [48_000]
        case .uac1: [44_100, 48_000, 96_000]
        case .missingFamily, .missingCarrier: [44_100, 48_000, 96_000, 192_000]
        case .dop128: DoPUnplayedCarrierTests.rates
        case .integer768, .dop256: DoPUnplayedCarrierTests.rates + [705_600, 768_000]
        default: [44_100, 48_000, 88_200, 96_000, 176_400, 192_000]
        }
    }

    var streams: [Int] {
        switch self {
        case .split: [1, 1]
        case .wide: [3]
        case .balanced: [4]
        case .mono: [1]
        default: [2]
        }
    }

    var depths: [Int] {
        switch self {
        case .uac1: [16, 24]
        case .integer768, .dop128: [32]
        case .dop256, .newFormats: [24, 32]
        default: [24]
        }
    }

    var supportsDoP: Bool { [.dop64, .dop128, .dop256, .missingCarrier, .split].contains(self) }

    // A stepped scalar can round a key press back to its previous value. A bogus dB
    // range must never participate in discovering or moving the scalar control.
    func readScalar(after request: Double) -> Double {
        self == .stepped ? (request * 4).rounded() / 4 : request
    }

    var elements: [UInt32] {
        DeviceQuery.volumeElements { address in
            guard address.mScope == kAudioObjectPropertyScopeOutput else { return false }
            switch self {
            case .muteOnly: return address.mSelector == kAudioDevicePropertyMute
            case .master, .stepped, .badDecibels:
                if self == .badDecibels && address.mSelector == kAudioDevicePropertyVolumeDecibels {
                    Issue.record("Scalar discovery queried the dB control")
                    return false
                }
                return address.mSelector == kAudioDevicePropertyVolumeScalar && address.mElement == 0
            case .perChannel:
                return address.mSelector == kAudioDevicePropertyVolumeScalar && (1...2).contains(address.mElement)
            default: return false
            }
        }
    }

    func device(id: UInt32 = 991, uid: String = "sim-usb") -> OutputDevice {
        let formats = streams.map { count in
            rates.flatMap { rate in
                depths.map { bits in
                    PhysicalFormat(minRate: rate, maxRate: rate, bitDepth: bits, isInteger: true,
                                   isMixable: self != .integer768, channels: count)
                }
            }
        }
        let count = DeviceQuery.channelCapacity(streams: streams.map { ($0, $0) }, configured: 0)
        var caps = DeviceCapabilities(sampleRates: rates, physicalFormats: formats.flatMap { $0 }, outputChannels: count,
                                      supportsDoP: supportsDoP, speakerLayoutChannels: count > 2 ? 2 : nil,
                                      streamFormats: streams.count > 1 ? formats : nil)
        if count > 2 { caps.speakerLabels = [kAudioChannelLabel_Left, kAudioChannelLabel_Right] }
        if self == .dop128 {
            let identity = DoPDeviceIdentity(uid: "AppleUSBAudioEngine:FIIO:FiiO K11:0000000:2")
            caps.dopUnplayedCarriers = DoPDACList.bundled.knownDAC(for: identity)?.noDoPCarriers
        }
        return OutputDevice(id: id, uid: uid, name: "USB DAC", manufacturer: "", modelUID: nil, transport: .usb,
                            nominalSampleRate: 48_000, capabilities: caps, hasHardwareVolume: !elements.isEmpty, isDefault: true)
    }

    func format(rate: Double, bits: Int, channels: Int) -> AudioStreamRangedDescription {
        var f = AudioStreamBasicDescription()
        f.mFormatID = kAudioFormatLinearPCM
        f.mSampleRate = rate
        f.mFormatFlags = kAudioFormatFlagIsSignedInteger
        if self == .integer768 { f.mFormatFlags |= kAudioFormatFlagIsNonMixable }
        let padded = bits == 24 && (self == .high24 || self == .low24)
        if !padded { f.mFormatFlags |= kAudioFormatFlagIsPacked }
        if self == .high24 { f.mFormatFlags |= kAudioFormatFlagIsAlignedHigh }
        f.mChannelsPerFrame = UInt32(channels)
        f.mBitsPerChannel = UInt32(bits)
        f.mFramesPerPacket = 1
        f.mBytesPerFrame = UInt32((padded ? 4 : bits / 8) * channels)
        f.mBytesPerPacket = f.mBytesPerFrame
        return AudioStreamRangedDescription(mFormat: f, mSampleRateRange: AudioValueRange(mMinimum: rate, mMaximum: rate))
    }

    func open(_ device: OutputDevice, _ plan: OutputPlan, exclusive: Bool) throws -> OutputSession {
        let rate = plan.deviceSampleRate
        let held = PlaybackEngine.takesDevice(device, plan: plan, exclusiveSetting: exclusive)
        guard rates.contains(rate), plan.deviceChannels <= streams.reduce(0, +) else {
            throw CoreAudioError(-1, "unsupported simulated format")
        }
        if let delay = [Self.slow50: 50_000, .slow3000: 3_000_000, .early: 160_000][self] {
            var elapsed = 0
            let previous = rate == 48_000 ? 44_100.0 : 48_000.0
            try DeviceControl.waitForRate(rate, now: { Double(elapsed) / 1e6 }, sleep: { elapsed += Int($0) }) {
                elapsed >= delay || self == .early && elapsed == 0 ? rate : previous
            }
            guard elapsed >= delay else { throw CoreAudioError(-1, "clock still moving") }
        }
        let physical = try streams.map { count in
            let available = self == .newFormats && rate != device.nominalSampleRate ? [24] : depths
            let choices = available.map { format(rate: rate, bits: $0, channels: count) }
            return try #require(DeviceControl.bestPhysicalFormat(choices, rate: rate, channels: count,
                                                                  bitDepth: plan.physicalBitDepth, current: nil))
        }
        let bits = Int(physical.map(\.mBitsPerChannel).min()!)
        let applied = AppliedFormat(sampleRate: rate, physicalBitDepth: bits, physicalIsInteger: true,
                                    virtualChannels: streams.reduce(0, +), exclusive: held, bufferFrames: 192,
                                    streamCount: streams.count, integerMode: held && plan.integerSamples && self == .integer768)
        let session = try OutputSession(simulating: plan, rate: rate, bufferFrames: applied.bufferFrames, readback: applied)
        session.simulated!.held = true
        session.simulated!.captures = true
        return session
    }
}

enum SweepTrack: String, CaseIterable, Sendable {
    case cd, hi96, hi192, float, dsd64, dsd128, surround, dsd256, dsd512, dsd48Family, int32
    var rate: Int {
        switch self {
        case .cd: 44_100
        case .hi96: 96_000
        case .hi192: 192_000
        case .float, .surround: 48_000
        case .dsd64: 2_822_400
        case .dsd48Family: 3_072_000
        case .dsd128: 5_644_800
        case .dsd256: 11_289_600
        case .dsd512: 22_579_200
        case .int32: 768_000
        }
    }
    var dsd: Bool { rate > 768_000 }
    var bits: Int { self == .cd ? 16 : (self == .int32 || self == .float ? 32 : 24) }
    var channels: Int { self == .surround ? 6 : 2 }
    var frames: Int { dsd ? 32_768 : rate / 10 }
    var samples: [[Int32]] {
        let source = GoldenFixtures.samples(frames: frames, channels: channels, bits: bits)
        guard self == .surround else { return source }
        // The first six windows isolate L, R, C, LFE, Ls and Rs.
        return source.enumerated().map { lane, values in
            values.indices.map { ($0 / 80) % 6 == lane ? values[$0] / 4 : 0 }
        }
    }

    func make(in directory: URL) throws -> PlayableItem {
        let url = directory.appendingPathComponent(rawValue + (dsd ? ".dsf" : ".wav"))
        if dsd {
            try DoPEngineStreamTests.writeCountingDSF(url, dsdRate: Double(rate), frames: frames)
        } else if self == .float {
            let floats = samples.map { $0.map { Float($0) / 2_147_483_648 } }
            try GoldenFixtures.writeWAV(floats: floats, bits: bits, rate: rate, to: url)
        } else {
            try GoldenFixtures.writeWAV(ints: samples, bits: bits, rate: rate, to: url)
        }
        return PlayableItem(url: url)
    }
}

final class SweepRig {
    let engine: PlaybackEngine
    let devices: Locked<[OutputDevice]>
    let outputs = Locked<[SimulatedOutput]>([])
    let available = Locked(true)
    let failNextChange = Locked(false)
    let dac: SweepDAC
    let exclusive: Bool

    init(_ dac: SweepDAC, exclusive: Bool, directory: URL) {
        self.dac = dac
        self.exclusive = exclusive
        let device = dac.device()
        let devices = Locked([device])
        self.devices = devices
        engine = PlaybackEngine(deviceWait: 2, outputListing: { devices.withLock { $0 } })
        engine.cacheOverride = NetworkPlaybackCache(directory: directory.appendingPathComponent("cache"), gate: ShareIOGate())
        available.withLock { $0 = dac != .refused }
        engine.sessionFactory = { [outputs, available, devices, failNextChange] device, plan in
            if failNextChange.withLock({ flag in defer { flag = false }; return flag }) {
                if dac == .wrongRate {
                    devices.withLock { $0 = [SweepDAC.fixed48.device()] }
                    var elapsed = 0
                    try DeviceControl.waitForRate(plan.deviceSampleRate, now: { Double(elapsed) / 1e6 },
                                                  sleep: { elapsed += Int($0) }) { 48_000 }
                } else {
                    devices.withLock { $0 = [] }
                    throw CoreAudioError(kAudioHardwareBadDeviceError, "disconnected during a rate change")
                }
            }
            let allowed = available.withLock { $0 }
            if plan.mode == .dop && !allowed { throw CoreAudioError(kAudioHardwareIllegalOperationError, "DoP hold busy") }
            let session = try dac.open(device, plan, exclusive: exclusive && allowed)
            outputs.withLock { $0.append(session.simulated!) }
            return session
        }
        var settings = EngineSettings()
        settings.deviceUID = device.uid
        settings.exclusive = exclusive
        settings.integerMode = dac == .integer768
        settings.matchSixteenBit = dac == .uac1
        settings.dopDeviceUIDs = dac.supportsDoP ? [device.uid] : []
        engine.update(settings: settings)
    }

    func wait(_ condition: (EngineSnapshot) -> Bool) throws {
        let deadline = Date().addingTimeInterval(2)
        while !condition(engine.snapshot), Date() < deadline { Thread.sleep(forTimeInterval: 0.001) }
        let snapshot = engine.snapshot
        try #require(condition(snapshot), "\(dac.rawValue) exclusive=\(exclusive) \(snapshot.state) \(snapshot.lastError ?? "")")
    }

    func playing(_ item: PlayableItem) throws -> (SignalPath, SimulatedOutput) {
        try wait { $0.state == .playing && $0.item?.id == item.id && $0.signalPath != nil }
        let output = try #require(outputs.withLock { $0.last })
        let path = try #require(engine.snapshot.signalPath)
        // Unmute posts a zero-length fade. Let the renderer take it before judging the badge.
        // Count this first frame in every comparison.
        if path.faderRamping {
            try #require(output.advance(seconds: 1 / path.applied.sampleRate))
            try #require(engine.waitForCommandsForTesting(timeout: 1))
            try wait { $0.signalPath?.faderRamping == false }
        }
        return (try #require(engine.snapshot.signalPath), output)
    }

    var interrupted: Bool {
        [.unplugPlaying, .unplugPaused, .unplugSeek, .newUID, .twins, .sleepWake].contains(dac)
            || dac == .lostAccess && exclusive
    }

    func recoverChange() throws {
        try wait { $0.state == .paused && $0.waitingForDevice != nil }
        #expect(outputs.withLock { $0.allSatisfy(\.isShutDown) })
        if dac == .unplugRate { devices.withLock { $0 = [dac.device(id: 992)] } }
        engine.devicesChanged()
    }

    func stop() throws {
        engine.stopAndWait()
        try wait { $0.state == .stopped }
        #expect(outputs.withLock { $0.allSatisfy(\.isShutDown) })
        #expect(engine.snapshot.lastError == nil)
        #expect(engine.snapshot.underruns == 0)
        outputs.withLock { $0.removeAll() }
        devices.withLock { $0 = [dac.device()] }
        available.withLock { $0 = dac != .refused }
    }
}

@Suite("USB DAC sweep", .enabled(if: ProcessInfo.processInfo.environment["VT_SIM"] == "1"))
struct DACSweepTests {
    // Two independent sequences bound the number of live engines and their rings.
    @Test("Rendered samples and signal path", .serialized, arguments: SweepDAC.allCases.filter { !$0.changesDuringPlayback })
    func reports(_ dac: SweepDAC) throws { try matrix(dac) }

    @Test("Device changes during playback", .serialized, arguments: SweepDAC.allCases.filter(\.changesDuringPlayback))
    func changes(_ dac: SweepDAC) throws { try matrix(dac) }

    private func matrix(_ dac: SweepDAC) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dac-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var tracks: [SweepTrack] = [.cd, .hi96, .hi192, .float, .dsd64, .dsd128, .surround]
        if dac == .dop128 { tracks += [.dsd256, .dsd48Family] }
        if dac == .dop256 { tracks += [.dsd256, .dsd512] }
        if dac == .integer768 { tracks.append(.int32) }
        let items = try tracks.map { try $0.make(in: directory) }
        for exclusive in [false, true] {
            let rig = SweepRig(dac, exclusive: exclusive, directory: directory)
            defer { rig.engine.stopAndWait() }
            for (track, item) in zip(tracks, items) {
                // Each loss is independent. Three changes on one engine activate its rate override.
                let current = dac == .lostAccess ? SweepRig(dac, exclusive: exclusive, directory: directory) : rig
                defer { if current !== rig { current.engine.stopAndWait() } }
                try check(track, item, current)
                try current.stop()
            }
            try pair(items[0], items[1], rig)
            try rig.stop()
        }
    }

    func check(_ track: SweepTrack, _ item: PlayableItem, _ rig: SweepRig) throws {
        let dac = rig.dac
        let changing = dac == .unplugRate || dac == .wrongRate && track.rate != 48_000
        rig.failNextChange.withLock { $0 = changing }
        rig.engine.play(item)
        if changing { try rig.recoverChange() }
        let (path, output) = try rig.playing(item)
        let label = "\(dac.rawValue) \(track.rawValue) exclusive=\(rig.exclusive)"
        let carrier = Double(track.rate) / 16
        let dop = track.dsd && dac.supportsDoP && dac.rates.contains(carrier) && track != .dsd48Family
        let rate = path.applied.sampleRate
        let width = output.channelCount
        let exact = !track.dsd && track != .float && track.channels == path.plan.channels && rate == Double(track.rate)
            && (track.bits <= 24 || track == .int32 && rig.exclusive)
        #expect(path.deviceUID == "sim-usb")
        #expect(path.applied.exclusive == (rig.exclusive && dac != .refused || dop))
        #expect(path.applied.streamCount == dac.streams.count)
        #expect(path.applied.virtualChannels == dac.streams.reduce(0, +))
        let depth = dac == .newFormats && rate != 48_000 ? 24 : dac.depths.max()!
        #expect(path.applied.physicalBitDepth == (dac == .uac1 && rig.exclusive && track == .cd ? 16 : depth))
        let hardware = [SweepDAC.master, .perChannel, .stepped, .badDecibels].contains(dac)
        #expect(path.volume == (hardware ? .hardware : .fixed))
        #expect(path.plan.deviceSampleRate == rate)
        if track == .int32 { #expect(path.applied.integerMode == rig.exclusive) }
        if dac == .newFormats && rate != 48_000 { #expect(path.plan.physicalBitDepth == 32) }
        #expect(path.plan.mode == (dop ? .dop : .pcm))
        #expect(path.plan.dsdConvertedToPCM == (track.dsd && !dop))
        #expect(path.isBitPerfect == (exact || dop), "\(label) \(path.statusLine)")
        #expect((path.statusLine == "BIT-PERFECT") == exact, "\(label)")
        if !track.dsd {
            let rates = dac == .wrongRate ? [48_000.0] : dac.rates
            let expected = rates.contains(Double(track.rate)) ? Double(track.rate) : rates.last!
            #expect(rate == expected, "\(label)")
        }
        if dop {
            #expect(rate == carrier)
            #expect(path.statusLine == "NATIVE DSD · DoP")
            #expect(path.plan.reason.contains("DoP at \(SampleRate.format(carrier)) kHz"))
        } else if track.dsd {
            #expect(path.conversion?.dsdToPCM == true)
            #expect(path.plan.reason.contains("converted to PCM"))
            if track == .dsd48Family { #expect(path.plan.reason.contains("doesn't play DSD natively at 192 kHz")) }
            if dac == .missingCarrier || track == .dsd512 {
                #expect(path.plan.reason.contains("DoP needs \(SampleRate.format(carrier)) kHz"))
            }
            if width > 1 { #expect(path.statusLine == "Converted from DSD") }
        } else if track.channels > width {
            let target = min(width, 2)
            #expect(path.channelHandling == .downmix(channels: target))
            #expect(path.conversion?.downmix != nil)
            if target == 2 { #expect(path.statusLine == "Downmixed to stereo") }
        } else if rate != Double(track.rate) {
            #expect(path.statusLine == "RESAMPLED")
            #expect(path.plan.reason.contains("converted to \(SampleRate.format(rate)) kHz"))
        }
        let frames = dop || exact ? track.frames : 512
        let captured: [Float]
        if rig.interrupted {
            let resumed = try interrupt(item, rig, output)
            if !exact { return }
            try #require(resumed.advance(seconds: dac == .unplugSeek ? 0.07 : 0.08))
            captured = output.captured + resumed.captured
        } else {
            try #require(output.advance(seconds: Double(frames - output.rendered) / rate))
            captured = output.captured
        }
        let skipped = dac == .unplugSeek ? Int(rate / 100) : 0
        try #require(captured.count == (frames - skipped) * width)
        if dop {
            let read = DoPEngineStreamTests.read(captured)
            #expect(read.badMarkers + read.repeatedMarkers + read.channelsDisagree == 0)
            #expect(read.runs.count == 1 && read.runs.first?.first == 0 && read.runs.first?.count == frames, "\(label)")
        } else if exact {
            comparePCM(track, path, captured, width: width, skipped: skipped)
        } else {
            #expect(captured.allSatisfy { $0.isFinite })
            #expect(captured.contains { $0 != 0 }, "\(label)")
            if track == .surround && width >= 2 {
                for (input, output) in [(0, 0), (1, 1), (2, 0), (2, 1), (4, 0), (5, 1)] {
                    let heard = (0..<80).contains { captured[(80 * input + $0) * width + output] != 0 }
                    #expect(heard, "5.1 input \(input) missing on output \(output)")
                }
                let unused = captured.indices.filter { $0 % width > 1 }
                #expect(unused.allSatisfy { captured[$0] == 0 })
            }
        }
    }

    func interrupt(_ item: PlayableItem, _ rig: SweepRig, _ output: SimulatedOutput) throws -> SimulatedOutput {
        let engine = rig.engine, dac = rig.dac
        let rate = try #require(engine.snapshot.signalPath?.applied.sampleRate)
        try #require(output.advance(seconds: 0.01 - Double(output.rendered) / rate))
        if dac == .lostAccess {
            rig.available.withLock { $0 = false }
            output.lostExclusive.withLock { $0 = true }
            try rig.wait { $0.state == .playing && $0.signalPath?.applied.exclusive == false }
        } else {
            let paused = dac == .unplugPaused
            if paused {
                engine.pause()
                try rig.wait { $0.state == .paused }
            }
            let other = dac.device(id: dac == .newUID ? 991 : 993, uid: "other-usb")
            let twins = dac == .twins || dac == .newUID
            if dac == .twins {
                rig.devices.withLock { $0.insert(other, at: 0) }
                engine.devicesChanged()
                try #require(engine.waitForCommandsForTesting(timeout: 1))
                #expect(!output.isShutDown)
            }
            // Sleep freezes the held clock. On wake the USB endpoint has disappeared.
            if dac == .sleepWake {
                let count = output.rendered
                engine.devicesChanged()
                try #require(engine.waitForCommandsForTesting(timeout: 1))
                #expect(output.rendered == count)
            }
            rig.devices.withLock { $0 = twins ? [other] : [] }
            if dac == .unplugSeek { engine.seek(to: 0.02) }
            engine.devicesChanged()
            try rig.wait { $0.state == .paused && output.isShutDown && ($0.waitingForDevice != nil) != paused }
            #expect(rig.outputs.withLock { $0.count } == 1)
            rig.devices.withLock { $0.append(dac.device(id: 992)) }
            engine.devicesChanged()
            if paused {
                try #require(engine.waitForCommandsForTesting(timeout: 1))
                #expect(engine.snapshot.state == .paused)
                engine.resume()
            }
        }
        let (path, resumed) = try rig.playing(item)
        #expect(path.deviceUID == "sim-usb")
        #expect(output.isShutDown)
        #expect(rig.outputs.withLock { $0.count } == 2)
        #expect(!path.applied.integerMode)
        let target = dac == .unplugSeek ? 0.02 : 0.01
        #expect(abs(rig.engine.snapshot.position - target) < 0.001)
        try #require(resumed.advance(seconds: 0.01 - Double(resumed.rendered) / path.applied.sampleRate))
        #expect(resumed.audible > 0)
        return resumed
    }

    func comparePCM(_ track: SweepTrack, _ path: SignalPath, _ captured: [Float], width: Int, skipped: Int = 0) {
        let samples = track.samples
        let scale = Float(1 << (track.bits - 1))
        guard captured.count == (track.frames - skipped) * width else {
            Issue.record("Expected \(track.frames - skipped) frames for \(track.rawValue), captured \(captured.count / width)")
            return
        }
        let mismatch = captured.indices.first { i in
            let lane = i % width
            let frame = i / width
            let source = frame < skipped ? frame : frame + skipped
            let word: Int32 = lane < 2 ? samples[lane][source] : 0
            if path.applied.integerMode { return captured[i].bitPattern != UInt32(bitPattern: word << (32 - track.bits)) }
            return captured[i] != Float(word) / scale
        }
        #expect(mismatch == nil, "\(track.rawValue) first mismatch at sample \(mismatch ?? -1)")
    }

    func pair(_ first: PlayableItem, _ second: PlayableItem, _ rig: SweepRig) throws {
        rig.engine.nextItemProvider = { $0.id == first.id ? second : nil }
        rig.engine.play(first)
        let (a, start) = try rig.playing(first)
        let changing = rig.dac == .unplugRate || rig.dac == .wrongRate
        rig.failNextChange.withLock { $0 = changing }
        let samplesA: [Float]
        if rig.interrupted {
            let reopened = try interrupt(first, rig, start)
            try #require(reopened.advance(seconds: rig.dac == .unplugSeek ? 0.07 : 0.08))
            samplesA = start.captured + reopened.captured
        } else {
            try #require(start.advance(seconds: 0.1 - Double(start.rendered) / a.applied.sampleRate))
            samplesA = start.captured
        }
        #expect(a.isBitPerfect == (rig.dac != .fixed48 && rig.dac != .mono))
        if a.isBitPerfect {
            comparePCM(.cd, a, samplesA, width: start.channelCount, skipped: rig.dac == .unplugSeek ? 441 : 0)
        }
        if rig.dac == .unplugRate { try rig.recoverChange() }
        let (b, end) = try rig.playing(second)
        #expect((start === end) == (rig.dac == .fixed48))
        #expect(b.applied.sampleRate == (rig.dac == .fixed48 || rig.dac == .wrongRate ? 48_000 : 96_000))
        let offset = start === end ? samplesA.count : 0
        let already = end.rendered - offset / end.channelCount
        try #require(end.advance(seconds: 0.1 - Double(already) / b.applied.sampleRate))
        let samples = Array(end.captured.dropFirst(offset))
        #expect(b.isBitPerfect == (rig.dac != .fixed48 && rig.dac != .wrongRate && rig.dac != .mono))
        if b.isBitPerfect { comparePCM(.hi96, b, samples, width: end.channelCount) }
        else { #expect(samples.contains { $0 != 0 }) }
        #expect(rig.engine.snapshot.underruns == 0)
    }
}

extension DACSweepTests {
    @Test("A refused or lost DoP hold waits for exclusive access before sending another word", arguments: [false, true])
    func dopHold(exclusive: Bool) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dop-hold-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let rig = SweepRig(.dop64, exclusive: exclusive, directory: directory)
        defer { rig.engine.stopAndWait() }
        let item = try SweepTrack.dsd64.make(in: directory)
        rig.available.withLock { $0 = false }
        rig.engine.play(item)
        try rig.wait { $0.state == .paused && $0.waitingForDevice != nil }
        #expect(rig.outputs.withLock { $0.isEmpty })
        #expect(rig.engine.snapshot.signalPath == nil)
        rig.available.withLock { $0 = true }
        rig.engine.devicesChanged()
        let (before, first) = try rig.playing(item)
        #expect(before.isBitPerfect && before.applied.exclusive)
        try #require(first.advance(seconds: 0.01))
        rig.available.withLock { $0 = false }
        first.lostExclusive.withLock { $0 = true }
        try rig.wait { $0.state == .paused && $0.waitingForDevice != nil }
        #expect(first.isShutDown)
        #expect(rig.engine.snapshot.signalPath == nil)
        rig.available.withLock { $0 = true }
        rig.engine.devicesChanged()
        let (after, next) = try rig.playing(item)
        #expect(after.isBitPerfect && after.applied.exclusive)
        try #require(next.advance(seconds: 0.01))
        for (output, index) in [(first, 0), (next, 1764)] {
            let seen = DoPEngineStreamTests.read(output.captured)
            #expect(seen.badMarkers + seen.repeatedMarkers + seen.channelsDisagree == 0)
            #expect(seen.runs.count == 1 && seen.runs.first?.first == index && seen.runs.first?.count == 1764)
        }
        try rig.stop()
    }

    @Test("The physical selector preserves the driver's 24-bit container", arguments: [SweepDAC.packed24, .low24, .high24])
    func container(_ dac: SweepDAC) throws {
        let physical = dac.format(rate: 96_000, bits: 24, channels: 2)
        let picked = try #require(DeviceControl.bestPhysicalFormat([physical], rate: 96_000, channels: 2, bitDepth: 24,
                                                                  current: nil))
        #expect(picked.mBitsPerChannel == 24)
        #expect(picked.mBytesPerFrame == (dac == .packed24 ? 6 : 8))
        #expect((picked.mFormatFlags & kAudioFormatFlagIsAlignedHigh != 0) == (dac == .high24))
        #expect((picked.mFormatFlags & kAudioFormatFlagIsPacked != 0) == (dac == .packed24))
        #expect(!OutputSession.renders(into: picked, rate: 96_000, integer: false))
        #expect(!OutputSession.renders(into: picked, rate: 96_000, integer: true))
    }

    @Test("An extra input side is disabled before playback")
    func inputSide() throws {
        let device = SweepDAC.duplex.device()
        let token = try #require(UnsafeMutableRawPointer(bitPattern: 1))
        var writes = 0
        let status = IOProcStreamUsage.turnInputOff(device: device.id, ioProc: token, inputStreams: 2) { id, address, size, data in
            writes += 1
            #expect(id == device.id)
            #expect(address.mScope == kAudioObjectPropertyScopeInput)
            #expect(address.mSelector == kAudioDevicePropertyIOProcStreamUsage)
            let words = data.advanced(by: MemoryLayout<UInt>.size)
            #expect(Int(size) == MemoryLayout<UInt>.size + 12)
            #expect(words.load(as: UInt32.self) == 2)
            #expect(words.load(fromByteOffset: 4, as: UInt32.self) == 0)
            #expect(words.load(fromByteOffset: 8, as: UInt32.self) == 0)
            return noErr
        }
        #expect(writes == 1 && status == noErr)
    }

    @Test("Only readable scalar controls can move the hardware volume")
    func controls() {
        #expect(SweepDAC.fixedVolume.elements.isEmpty)
        #expect(SweepDAC.muteOnly.elements.isEmpty)
        #expect(SweepDAC.master.elements == [0])
        #expect(SweepDAC.perChannel.elements == [1, 2])
        for dac in [SweepDAC.fixedVolume, .muteOnly, .master, .perChannel, .stepped, .badDecibels] {
            let device = dac.device()
            let level = VolumeControls.apply(.down, to: .init(level: 0.75)).level
            let reported = dac.readScalar(after: level)
            let muted = VolumeControls.apply(.mute, to: .init(level: reported))
            let restored = VolumeControls.apply(.mute, to: muted)
            #expect(restored.level == (dac == .stepped ? 0.75 : 0.6875))
            let route = VolumeControls.route(for: device, usesAppVolume: false, hardwareLevelKnown: reported.isFinite)
            #expect(route == (dac == .muteOnly || dac == .fixedVolume ? .fixed : .hardware))
            let pending = VolumeControls.route(for: device, usesAppVolume: true, hardwareLevelKnown: false)
            #expect(pending == (dac.elements.isEmpty ? .software : .fixed))
            #expect(VolumeControls.route(for: device, usesAppVolume: true, hardwareLevelKnown: false, softwareMuted: true) == .software)
        }
    }
}
