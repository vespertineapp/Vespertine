//
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Testing
@testable import VespertineAudio

private func output(_ uid: String, _ name: String, _ transport: Transport, rates: [Double] = [44_100, 48_000], depths: [Int] = [24],
                    isDefault: Bool = false, dop: Bool = false, model: String? = nil, id: UInt32 = 0) -> OutputDevice {
    let formats = depths.map { PhysicalFormat(minRate: rates.min()!, maxRate: rates.max()!, bitDepth: $0, isInteger: true, isMixable: true, channels: 2) }
    var device = OutputDevice(id: id, uid: uid, name: name, manufacturer: "", modelUID: model, transport: transport, nominalSampleRate: rates[0],
                              capabilities: DeviceCapabilities(sampleRates: rates, physicalFormats: formats, outputChannels: 2, supportsDoP: dop),
                              hasHardwareVolume: true, isDefault: isDefault)
    device.airPodsMaxCableAttached = false   // said, or the profile asks the Mac running the test whether a pair is on its cable
    return device
}

private let speakers = output("BuiltInSpeakerDevice", "MacBook Pro Speakers", .builtIn, rates: [44_100, 48_000, 88_200, 96_000])
private let k11 = output("AppleUSBAudioEngine:FiiO:FiiO K11:1100000:1", "FiiO K11", .usb,
                         rates: [44_100, 48_000, 96_000, 192_000, 384_000], depths: [16, 24, 32], model: "K11")
private let zoom = output("ZoomAudioDevice", "ZoomAudioDevice", .virtual, rates: [48_000], isDefault: true)
private let airPods = output("AA-BB-CC:output", "Sam's AirPods Max", .bluetooth, rates: [48_000])

@Suite("Output choice")
struct OutputChoiceTests {
    @Test("The best connected output: an external DAC over the Mac's sound output and speakers")
    func externalFirst() {
        #expect(OutputChoice.best(among: [speakers, k11, airPods])?.uid == k11.uid)
        #expect(OutputChoice.best(among: [speakers, airPods])?.uid == speakers.uid)
        let airPodsDefault = output(airPods.uid, airPods.name, .bluetooth, rates: [48_000], isDefault: true)
        #expect(OutputChoice.best(among: [speakers, airPodsDefault])?.uid == airPods.uid)
    }

    @Test("Virtual outputs are a last resort, even as the Mac's sound output")
    func virtualLast() {
        #expect(OutputChoice.best(among: [zoom, speakers])?.uid == speakers.uid)
        #expect(OutputChoice.best(among: [zoom])?.uid == zoom.uid)
        #expect(OutputChoice.best(among: []) == nil)
    }

    @Test("Each setting picks its stand-in, or none")
    func fallbacks() {
        let defaultSpeakers = output(speakers.uid, speakers.name, .builtIn, isDefault: true)
        #expect(OutputChoice.substitute(among: [defaultSpeakers, k11], fallback: .bestAvailable)?.uid == k11.uid)
        #expect(OutputChoice.substitute(among: [defaultSpeakers, k11], fallback: .systemDefault)?.uid == speakers.uid)
        #expect(OutputChoice.substitute(among: [defaultSpeakers, k11], fallback: .waitForChosen) == nil)
    }

    @Test("A DAC under a new UID (another USB port) is recognized; two identical ones are not guessed between")
    func sameOutput() {
        let remembered = OutputIdentity(k11)
        let moved = output("AppleUSBAudioEngine:FiiO:FiiO K11:2200000:1", "FiiO K11", .usb, model: "K11")
        #expect(OutputChoice.sameOutput(as: remembered, among: [speakers, moved])?.uid == moved.uid)
        #expect(OutputChoice.sameOutput(as: remembered, among: [speakers, k11, moved]) == nil)   // still there as it was
        let twin = output("AppleUSBAudioEngine:FiiO:FiiO K11:3300000:1", "FiiO K11", .usb, model: "K11")
        #expect(OutputChoice.sameOutput(as: remembered, among: [moved, twin]) == nil)
        let bluetooth = output("K11-BT", "FiiO K11", .bluetooth)
        #expect(OutputChoice.sameOutput(as: remembered, among: [bluetooth]) == nil)
    }

    @Test func defaultReceiverOpensWithItsMute() {
        let old = "412F0000-0000-0000-0017-010380502178", new = "412F0000-0000-0000-0017-010380603678"
        var settings = EngineSettings()
        settings.receiverChoices = .init(bitstream: [old], packing: [old], reporting: [old])
        settings.deviceDigitalVolumes = [old: -120, new: -3]
        let next = output(new, "SC-81", .hdmi, isDefault: true)
        settings.resolveReceivers(among: [next])
        #expect(settings.bitstreamDeviceUIDs.contains(new) && settings.packTrueHDDeviceUIDs.contains(new))
        #expect(settings.playbackGain(next) == 0)
        settings.resolveReceivers(among: [next, output(old, "SC-81", .hdmi)])
        #expect(settings.bitstreamDeviceUIDs == [old] && settings.packTrueHDDeviceUIDs == [old])
        settings.deviceDigitalVolumes = [old: -6, new: -30]
        settings.resolveReceivers(among: [next])
        #expect(settings.digitalVolume(for: next) == -30)
        // The app had disabled volume here but still has a quieter stored level.
        settings.receiverChoices = .init(bitstream: [old], packing: [], reporting: [], storedLevelsDB: [new: -42])
        settings.deviceDigitalVolumes = [old: -6, new: nil]
        settings.resolveReceivers(among: [next])
        #expect(settings.digitalVolume(for: next) == -42)
    }

    @Test("A receiver whose TV gives it another UID keeps its switches; another receiver, and a USB port, do not")
    func sameReceiver() {
        // One Pioneer SC-81, as macOS named it with two different screens behind it.
        let a = "412F0000-0000-0000-0017-010380502178_00000030", b = "412F0000-0000-0000-0017-010380603678"
        let other = "3DCB0717-0000-0000-0017-010380502178", usb = "AppleUSBAudioEngine:FIIO:FIIO KA15:2100000:2"
        func moves(_ connected: [OutputIdentity]) -> [String: String] {
            ReceiverIdentity.continuations(from: [a, usb], among: connected)
        }
        let first = OutputIdentity(uid: a, name: "Pioneer", transport: .hdmi)
        let second = OutputIdentity(uid: b, name: "Pioneer", transport: .hdmi)
        #expect(moves([first, second]).isEmpty)
        #expect(moves([second, OutputIdentity(uid: b + "_2", name: "Twin", transport: .usb)]).isEmpty)
        #expect(moves([second, OutputIdentity(uid: other, name: "Other", transport: .hdmi)]) == [a: b])
        #expect(moves([OutputIdentity(uid: b, name: "", transport: .usb)]).isEmpty)
        #expect(moves([OutputIdentity(uid: b, name: "", transport: .displayPort)]) == [a: b])
        #expect(moves([]).isEmpty)
        // Off with one screen stays off with the other.
        #expect(ReceiverIdentity.set(false, for: b, in: [a, other]) == [other])
        #expect(ReceiverIdentity.set(true, for: b, in: [a]) == [a, b])
        // A device that gives no maker can't be told from another one.
        #expect(ReceiverIdentity.key("00000000-0000-0000-0000-010380603678") != ReceiverIdentity.key("00000000-0000-0000-0000-010380502178"))
    }
}
