//
// Vespertine: the signal path's Downmix step names what is folded, and where: the heights of a 7.1.4 render on a 7.1 output,
// the back surrounds of a 7.1 on 5.1, the centre and surrounds on stereo.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("The downmix step says what is folded")
struct DownmixWordingTests {
    static let (L, R, C, LFE, Ls, Rs, Lrs, Rrs) = (kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center,
                                                 kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LeftSurround,
                                                 kAudioChannelLabel_RightSurround, kAudioChannelLabel_RearSurroundLeft,
                                                 kAudioChannelLabel_RearSurroundRight)
    static let (Lsd, Rsd) = (kAudioChannelLabel_LeftSurroundDirect, kAudioChannelLabel_RightSurroundDirect)
    static let (Vhl, Vhr, Ltm, Rtm) = (kAudioChannelLabel_VerticalHeightLeft, kAudioChannelLabel_VerticalHeightRight,
                                       kAudioChannelLabel_LeftTopMiddle, kAudioChannelLabel_RightTopMiddle)

    struct Case: Sendable, CustomTestStringConvertible {
        let name: String
        let codec: String
        let labels: [AudioChannelLabel]
        let outputs: Int
        let detail: String
        let value: String
        var testDescription: String { name }
    }

    static let heights = "Height channels folded into the ear-level speakers"
    static let cases: [Case] = [
        Case(name: "A 7.1.4 object render on a 7.1 output", codec: "Dolby Atmos (TrueHD)",
             labels: ImmersiveLayout.surround714.roles.map(\.channelLabel), outputs: 8, detail: heights, value: "7.1.4 → 7.1"),
        Case(name: "5.1.2 on a 5.1 output", codec: "FLAC", labels: [L, R, C, LFE, Ls, Rs, Vhl, Vhr], outputs: 6,
             detail: heights, value: "5.1.2 → 5.1"),
        Case(name: "7.1 (WAV order) on a 5.1 output", codec: "FLAC", labels: [L, R, C, LFE, Ls, Rs, Lsd, Rsd], outputs: 6,
             detail: "Back surrounds folded into the surrounds", value: "7.1 → 5.1"),
        Case(name: "7.1.4 on a 5.1 output", codec: "Dolby Atmos (TrueHD)",
             labels: ImmersiveLayout.surround714.roles.map(\.channelLabel), outputs: 6,
             detail: "Height channels and back surrounds folded into the ear-level speakers", value: "7.1.4 → 5.1"),
        Case(name: "5.1 on stereo", codec: "FLAC", labels: [L, R, C, LFE, Ls, Rs], outputs: 2,
             detail: "Center and surrounds folded into left and right", value: "5.1 → Stereo"),
        Case(name: "7.1 on stereo", codec: "FLAC", labels: [L, R, C, LFE, Ls, Rs, Lrs, Rrs], outputs: 2,
             detail: "Center and surrounds folded into left and right", value: "7.1 → Stereo"),
        Case(name: "7.1.4 on stereo", codec: "Dolby Atmos (TrueHD)",
             labels: ImmersiveLayout.surround714.roles.map(\.channelLabel), outputs: 2,
             detail: "Center, surrounds and height channels folded into left and right", value: "7.1.4 → Stereo"),
        Case(name: "5.1 on mono", codec: "FLAC", labels: [L, R, C, LFE, Ls, Rs], outputs: 1,
             detail: "Every channel mixed into one", value: "5.1 → Mono"),
        Case(name: "Quad on stereo: no rule of its own, the general words", codec: "FLAC", labels: [L, R, Ls, Rs], outputs: 2,
             detail: "Channels without a speaker of their own folded into the nearest ones", value: "Quad → Stereo"),
        Case(name: "Middle heights on a 7.1 output", codec: "FLAC", labels: [L, R, C, LFE, Ls, Rs, Lrs, Rrs, Ltm, Rtm], outputs: 8,
             detail: heights, value: "7.1.2 → 7.1"),
    ]

    @Test("Each fold says what it folds", arguments: cases)
    func detail(_ c: Case) {
        let source = SourceFormat(encoding: .pcm, codec: c.codec, sampleRate: 48_000, bitDepth: 24, channels: c.labels.count,
                                  channelLabels: c.labels)
        let plan = OutputPlan(mode: .pcm, deviceSampleRate: 48_000, decodedSampleRate: 48_000, physicalBitDepth: 24,
                              channels: c.outputs, dsdConvertedToPCM: false, reason: "")
        var path = SignalPath(source: source, decoderName: "test", plan: plan,
                              applied: AppliedFormat(sampleRate: 48_000, physicalBitDepth: 24, physicalIsInteger: true,
                                                     virtualChannels: c.outputs, exclusive: true, bufferFrames: 512),
                              deviceName: "Receiver", deviceUID: "test",
                              deviceProfile: DeviceProfile(kind: .usbDAC, tag: "", canBeBitPerfect: true, symbol: "x"), volume: .fixed)
        #expect(path.channelHandling == .downmix(channels: c.outputs))
        #expect(path.downmixDetail == c.detail, "\(c.name)")
        #expect(path.downmixValue == c.value, "\(c.name)")
        if c.labels.count == 12 && c.outputs == 8 {
            path.source.bedChannels = 8
            path.channelMixHeard = true
            #expect(path.channelHandling == .discrete)
            #expect(path.downmixValue == nil)
            #expect(path.conversion?.downmix == nil)
            path.foldedOnto = "7.1"
            #expect(path.downmixValue == nil)
            #expect(path.conversion?.downmix == nil)
            path.concealedFrames = 1536
            #expect(path.concealedDuration == 0.032)
        }
    }

    @Test("No downmix, no words")
    func none() {
        let source = SourceFormat(encoding: .pcm, codec: "FLAC", sampleRate: 48_000, bitDepth: 24, channels: 6,
                                  channelLabels: [Self.L, Self.R, Self.C, Self.LFE, Self.Ls, Self.Rs])
        let plan = OutputPlan(mode: .pcm, deviceSampleRate: 48_000, decodedSampleRate: 48_000, physicalBitDepth: 24,
                              channels: 6, dsdConvertedToPCM: false, reason: "")
        let path = SignalPath(source: source, decoderName: "test", plan: plan,
                              applied: AppliedFormat(sampleRate: 48_000, physicalBitDepth: 24, physicalIsInteger: true,
                                                     virtualChannels: 6, exclusive: true, bufferFrames: 512),
                              deviceName: "Receiver", deviceUID: "test",
                              deviceProfile: DeviceProfile(kind: .usbDAC, tag: "", canBeBitPerfect: true, symbol: "x"), volume: .fixed)
        #expect(path.downmixDetail == nil)
    }
}
