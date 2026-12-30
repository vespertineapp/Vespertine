//
// Vespertine: a surround file with height speakers folded to stereo or mono keeps every speaker. A 7.1.4 WAV names its rear
// heights as WAVE's top back pair (labels 16 and 18); Apple's converter gives that pair nothing in the fold, while it mixes
// the same speakers named as Core Audio's rear height pair (52 and 54). Both sets of names are checked here, for every
// common layout with heights, the centre height and top middle speakers too.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Heights folded to stereo or mono")
struct HeightFoldTests {
    static let names: [String: AudioChannelLabel] = [
        "L": kAudioChannelLabel_Left, "R": kAudioChannelLabel_Right, "C": kAudioChannelLabel_Center, "LFE": kAudioChannelLabel_LFEScreen,
        "Ls": kAudioChannelLabel_LeftSurround, "Rs": kAudioChannelLabel_RightSurround,
        "Lsd": kAudioChannelLabel_LeftSurroundDirect, "Rsd": kAudioChannelLabel_RightSurroundDirect,
        "Lrs": kAudioChannelLabel_RearSurroundLeft, "Rrs": kAudioChannelLabel_RearSurroundRight,
        // Heights: WAVE's names (as Core Audio reads a WAVE_FORMAT_EXTENSIBLE mask)...
        "Tfl": kAudioChannelLabel_VerticalHeightLeft, "Tfc": kAudioChannelLabel_VerticalHeightCenter, "Tfr": kAudioChannelLabel_VerticalHeightRight,
        "Tbl": kAudioChannelLabel_TopBackLeft, "Tbc": kAudioChannelLabel_TopBackCenter, "Tbr": kAudioChannelLabel_TopBackRight,
        "Tc": kAudioChannelLabel_TopCenterSurround,
        // ... and Core Audio's own (its Atmos layouts, Vespertine's 7.1.4 renders).
        "Ltm": kAudioChannelLabel_LeftTopMiddle, "Rtm": kAudioChannelLabel_RightTopMiddle,
        "Ltr": kAudioChannelLabel_LeftTopRear, "Ctr": kAudioChannelLabel_CenterTopRear, "Rtr": kAudioChannelLabel_RightTopRear,
    ]

    struct Layout: Sendable, CustomTestStringConvertible {
        let name: String
        let speakers: [String]
        var testDescription: String { name }
        var labels: [AudioChannelLabel] { speakers.map { HeightFoldTests.names[$0]! } }
    }

    static let wave: [Layout] = [
        Layout(name: "5.1 (WAVE)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs"]),
        Layout(name: "7.1 (WAVE)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Lsd", "Rsd"]),
        Layout(name: "5.1.2 (WAVE)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Tfl", "Tfr"]),
        Layout(name: "5.1.4 (WAVE)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Tfl", "Tfr", "Tbl", "Tbr"]),
        Layout(name: "7.1.2 (WAVE)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Lsd", "Rsd", "Tfl", "Tfr"]),
        Layout(name: "7.1.4 (WAVE)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Lsd", "Rsd", "Tfl", "Tfr", "Tbl", "Tbr"]),
        Layout(name: "5.1 + top centre (WAVE)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Tc"]),
        Layout(name: "5.1 + centre height (WAVE)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Tfc"]),
        Layout(name: "5.1 + top back centre (WAVE)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Tbc"]),
        Layout(name: "5.1.4 + top back centre (WAVE)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Tfl", "Tfr", "Tbl", "Tbr", "Tbc"]),
    ]
    static let coreAudio: [Layout] = [
        Layout(name: "5.1 (Core Audio)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs"]),
        Layout(name: "7.1 (Core Audio)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs"]),
        Layout(name: "5.1.2 (Core Audio)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Ltm", "Rtm"]),
        Layout(name: "5.1.4 (Core Audio)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Tfl", "Tfr", "Ltr", "Rtr"]),
        Layout(name: "7.1.2 (Core Audio)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs", "Ltm", "Rtm"]),
        Layout(name: "7.1.4 (Core Audio)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs", "Tfl", "Tfr", "Ltr", "Rtr"]),
        Layout(name: "5.1 + top centre (Core Audio)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Tc"]),
        Layout(name: "5.1 + centre height (Core Audio)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Tfc"]),
        Layout(name: "5.1 + rear height centre (Core Audio)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Ctr"]),
        Layout(name: "5.1.4 + rear height centre (Core Audio)", speakers: ["L", "R", "C", "LFE", "Ls", "Rs", "Tfl", "Tfr", "Ltr", "Rtr", "Ctr"]),
    ]

    static func plan(channels: Int) -> OutputPlan {
        OutputPlan(mode: .pcm, deviceSampleRate: 48_000, decodedSampleRate: 48_000, physicalBitDepth: 32, channels: channels,
                   dsdConvertedToPCM: false, reason: "")
    }

    static func output(channels: Int) throws -> AVAudioFormat {
        let layout = AVAudioChannelLayout(layoutTag: channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo)
        return try #require(AudioFormats.float32(sampleRate: 48_000, channels: channels, interleaved: true, layout: layout))
    }

    static func input(_ labels: [AudioChannelLabel]) throws -> AVAudioFormat {
        let layout = try #require(ChannelLayouts.layout(labels: labels))
        return AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout)
    }

    /// The converter's output (interleaved) for `buffer`.
    static func convert(_ converter: AVAudioConverter, _ buffer: AVAudioPCMBuffer, to output: AVAudioFormat) throws -> [Float] {
        let out = try #require(AVAudioPCMBuffer(pcmFormat: output, frameCapacity: buffer.frameLength))
        try converter.convert(to: out, from: buffer)
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength) * Int(output.channelCount)))
    }

    /// Each source channel's coefficient on each output, through the engine's converter.
    static func coefficients(_ labels: [AudioChannelLabel], outputs: Int) throws -> [[Float]] {
        let input = try input(labels), output = try output(channels: outputs)
        return try labels.indices.map { voice in
            let converter = try #require(OutputSession.converter(from: input, to: output, plan: plan(channels: outputs)))
            // The engine hands the converter its samples under the converter's names for them (EngineDecoding's `named`).
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: 1024))
            buffer.frameLength = 1024
            for ch in labels.indices { for f in 0..<1024 { buffer.floatChannelData![ch][f] = ch == voice ? 0.5 : 0 } }
            let samples = try convert(converter, buffer, to: output)
            return (0..<outputs).map { o in samples[512 * outputs + o] / 0.5 }
        }
    }

    @Test("Every speaker but the LFE is heard in the fold", arguments: HeightFoldTests.wave + HeightFoldTests.coreAudio, [2, 1])
    func everySpeakerHeard(_ layout: Layout, outputs: Int) throws {
        let gains = try Self.coefficients(layout.labels, outputs: outputs)
        func check() {
            for (i, speaker) in layout.speakers.enumerated() where speaker != "LFE" {
                #expect(gains[i].contains { abs($0) > 0.05 }, "\(layout.name) to \(outputs): \(speaker) has \(gains[i])")
            }
        }
        if layout.speakers.contains(where: { $0 == "Tbc" || $0 == "Ctr" }) {
            // Apple's converter folds a layout with a top back centre, under either name, to silence: every speaker of it.
            withKnownIssue("a top back centre silences the whole fold (Core Audio)") { check() }
        } else {
            check()
        }
    }

    @Test("WAVE's top back speakers fold as Core Audio's rear heights do", arguments: HeightFoldTests.wave, [2, 1])
    func topBackAsRearHeight(_ layout: Layout, outputs: Int) throws {
        let rear: [String: String] = ["Tbl": "Ltr", "Tbr": "Rtr", "Tbc": "Ctr"]
        let renamed = layout.speakers.map { Self.names[rear[$0] ?? $0]! }
        let got = try Self.coefficients(layout.labels, outputs: outputs)
        let expected = try Self.coefficients(renamed, outputs: outputs)
        for (i, speaker) in layout.speakers.enumerated() {
            #expect(zip(got[i], expected[i]).allSatisfy { abs($0 - $1) < 1e-6 }, "\(layout.name) to \(outputs): \(speaker) \(got[i]), expected \(expected[i])")
        }
    }

    @Test("A layout with no top back speakers folds exactly as before", arguments: HeightFoldTests.coreAudio + HeightFoldTests.wave.filter {
        !$0.speakers.contains { ["Tbl", "Tbr", "Tbc"].contains($0) } }, [2, 1])
    func unchanged(_ layout: Layout, outputs: Int) throws {
        let input = try Self.input(layout.labels), output = try Self.output(channels: outputs)
        #expect(OutputSession.namedForFold(input) === input)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 4096))
        buffer.frameLength = 4096
        var state: UInt32 = 12_345
        for ch in layout.labels.indices { for f in 0..<4096 {
            state = state &* 1_664_525 &+ 1_013_904_223
            buffer.floatChannelData![ch][f] = Float(Int32(bitPattern: state) >> 8) / 8_388_608 * 0.25
        } }
        // The engine's converter against Apple's, given the file's own names with the same settings.
        let engine = try #require(OutputSession.converter(from: input, to: output, plan: Self.plan(channels: outputs)))
        let apple = try #require(AVAudioConverter(from: input, to: output))
        apple.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        apple.sampleRateConverterQuality = .max
        apple.downmix = true
        apple.dither = false
        let a = try Self.convert(engine, buffer, to: output), b = try Self.convert(apple, buffer, to: output)
        #expect(a.count == b.count && a.withUnsafeBytes { Data($0) } == b.withUnsafeBytes { Data($0) }, "\(layout.name) to \(outputs)")
    }

    @Test("Ambiguous names are left alone: a file with both top back and rear height speakers")
    func ambiguous() throws {
        let labels = ["L", "R", "C", "LFE", "Ls", "Rs", "Tbl", "Tbr", "Ltr", "Rtr"].map { Self.names[$0]! }
        let input = try Self.input(labels)
        #expect(OutputSession.namedForFold(input) === input)
    }

    @Test("The rear height names are given only for the fold: discrete and speaker-setup routing see the file's own")
    func onlyForTheFold() throws {
        let labels = HeightFoldTests.wave[5].labels
        let input = try Self.input(labels)
        let output = try #require(AudioFormats.float32(sampleRate: 48_000, channels: 12, interleaved: true,
                                                       layout: ChannelLayouts.layout(labels: labels)))
        var plan = Self.plan(channels: 12)
        plan.routeLabels = labels
        let converter = try #require(OutputSession.converter(from: input, to: output, plan: plan))
        // As before: WAVE's back pair on Ls/Rs and side pair on Lrs/Rrs of a 7.1.4 route, the heights each on its own output.
        #expect(converter.channelMap.map(\.intValue) == [0, 1, 2, 3, 6, 7, 4, 5, 8, 9, 10, 11])
    }

    /// A 7.1.4 WAV (WAVE_FORMAT_EXTENSIBLE, mask 0x2D63F) of 16-bit samples, silent but for 1430 Hz on its top back left and
    /// 1540 Hz on its top back right, at 0.1.
    static func writeRearHeightsOnly(_ url: URL, seconds: Int = 1) throws {
        let channels = 12, rate = 48_000, frames = rate * seconds, block = channels * 2
        var data = Data()
        func text(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { data.append(contentsOf: $0) } }
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { data.append(contentsOf: $0) } }
        text("RIFF"); u32(4 + 8 + 40 + 8 + frames * block); text("WAVE")
        text("fmt "); u32(40); u16(0xFFFE); u16(channels); u32(rate); u32(rate * block); u16(block); u16(16)
        u16(22); u16(16); u32(0x2D63F)
        data.append(contentsOf: [0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71])
        text("data"); u32(frames * block)
        for f in 0..<frames {
            for c in 0..<channels {
                let hz = c == 10 ? 1430.0 : c == 11 ? 1540.0 : 0
                u16(Int(Int16(hz == 0 ? 0 : (0.1 * sin(2 * .pi * hz * Double(f) / Double(rate)) * 32_767).rounded())) & 0xFFFF)
            }
        }
        try data.write(to: url)
    }

    @Test("A 7.1.4 WAV's rear heights are heard when it plays on a stereo output")
    func rearHeightsPlayOnStereo() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("heights-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("rear-heights-only.wav")
        try Self.writeRearHeightsOnly(url)
        // The decoder names them as WAVE does.
        let labels = try #require(ChannelLayouts.speakerLabels(SourceOpener.pcmDecoder(for: url).processingFormat.channelLayout))
        #expect(labels.suffix(2) == [kAudioChannelLabel_TopBackLeft, kAudioChannelLabel_TopBackRight])

        let device = OutputDevice(id: 4261, uid: "sim-stereo", name: "Simulated output", manufacturer: "", modelUID: nil, transport: .usb,
                                  nominalSampleRate: 48_000,
                                  capabilities: DeviceCapabilities(sampleRates: [48_000], physicalFormats: [], outputChannels: 2, supportsDoP: false),
                                  hasHardwareVolume: false, isDefault: false)
        let outputs = Locked<[SimulatedOutput]>([])
        let engine = PlaybackEngine()
        defer { engine.stopAndWait() }
        engine.sessionFactory = { _, plan in
            let session = try OutputSession(simulating: plan, rate: plan.deviceSampleRate)
            session.simulated!.captures = true
            outputs.withLock { $0.append(session.simulated!) }
            return session
        }
        engine.outputListing = { [device] }
        var settings = EngineSettings()
        settings.deviceUID = device.uid
        engine.update(settings: settings)
        engine.play(PlayableItem(url: url))
        let deadline = Date().addingTimeInterval(30)
        var played = false
        while Date() < deadline {
            let state = engine.snapshot.state
            if state == .playing { played = true }
            if played, state == .stopped { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        #expect(played && engine.snapshot.state == .stopped)
        let output = try #require(outputs.withLock { $0.last })
        let samples = output.captured
        #expect(output.channelCount == 2)
        let frames = samples.count / 2
        for channel in 0..<2 {
            let rms = (stride(from: channel, to: samples.count, by: 2).reduce(0.0) { $0 + Double(samples[$1] * samples[$1]) } / Double(max(1, frames))).squareRoot()
            #expect(rms > 0.005, "output \(channel + 1): RMS \(rms) over \(frames) frames, \(output.audible) of them audible")
        }
    }
}
