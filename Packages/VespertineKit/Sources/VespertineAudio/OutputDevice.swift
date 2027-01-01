//
// Vespertine: output devices as seen by the Core Audio HAL.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import CoreAudio
import Foundation

public enum Transport: String, Sendable, Codable {
    case builtIn, usb, bluetooth, bluetoothLE, hdmi, displayPort, airPlay, thunderbolt, pci, fireWire, aggregate, virtual, unknown

    init(_ raw: UInt32) {
        switch raw {
        case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
        case kAudioDeviceTransportTypeUSB: self = .usb
        case kAudioDeviceTransportTypeBluetooth: self = .bluetooth
        case kAudioDeviceTransportTypeBluetoothLE: self = .bluetoothLE
        case kAudioDeviceTransportTypeHDMI: self = .hdmi
        case kAudioDeviceTransportTypeDisplayPort: self = .displayPort
        case kAudioDeviceTransportTypeAirPlay: self = .airPlay
        case kAudioDeviceTransportTypeThunderbolt: self = .thunderbolt
        case kAudioDeviceTransportTypePCI: self = .pci
        case kAudioDeviceTransportTypeFireWire: self = .fireWire
        case kAudioDeviceTransportTypeAggregate: self = .aggregate
        case kAudioDeviceTransportTypeVirtual: self = .virtual
        default: self = .unknown
        }
    }

    public var label: String {
        switch self {
        case .builtIn: String(localized: "Built-in", comment: "How an audio device is connected.")
        case .usb: "USB"
        case .bluetooth, .bluetoothLE: "Bluetooth"
        case .hdmi: "HDMI"
        case .displayPort: "DisplayPort"
        case .airPlay: "AirPlay"
        case .thunderbolt: "Thunderbolt"
        case .pci: "PCI"
        case .fireWire: "FireWire"
        case .aggregate: String(localized: "Aggregate", comment: "How an audio device is connected: an aggregate device.")
        case .virtual: String(localized: "Virtual", comment: "How an audio device is connected: a virtual (software) device.")
        case .unknown: String(localized: "Other", comment: "How an audio device is connected: some other way.")
        }
    }
}

/// A snapshot of one output device.
public struct OutputDevice: Identifiable, Sendable, Hashable {
    public let id: AudioObjectID
    public let uid: String
    public let name: String
    public let manufacturer: String
    public let modelUID: String?
    public let transport: Transport
    public let nominalSampleRate: Double
    public let capabilities: DeviceCapabilities
    public let hasHardwareVolume: Bool
    public let isDefault: Bool
    /// A built-in output's current data source (`kAudioDevicePropertyDataSource`): 'ispk' for the Mac's speakers, 'hdpn'
    /// for the headphone jack. nil for other outputs, or when it couldn't be read.
    public var builtInDataSource: UInt32? = nil
    /// The output's latency in frames (`kAudioDevicePropertyLatency`), read for Bluetooth outputs. AirPods Max report Bluetooth's
    /// (7680 frames) while the audio goes over the radio and the cable's (480) while it goes over USB-C. nil when not read.
    public var outputLatencyFrames: Int? = nil
    /// AirPods Max: whether their USB-C audio interface is attached (the cable is in), read once per snapshot. nil: not read
    /// (the profile looks it up then).
    public var airPodsMaxCableAttached: Bool? = nil

    public var profile: DeviceProfile { DeviceProfile.detect(self) }

    /// Built-in outputs (the Mac's speakers and headphone jack) always play shared, whatever the Exclusive access
    /// setting: macOS won't make a device another app holds exclusively the sound output, so the volume keys would
    /// stop reaching them, and they take float formats only, so exclusive access gains nothing (no integer mode).
    /// So do Bluetooth links (`isBluetoothLink`): their rate, codec and call mode belong to macOS and the headset, and
    /// holding one only makes the next change to it fail.
    public var alwaysShared: Bool { transport == .builtIn || isBluetoothLink }

    /// The configured speaker layout ("L", "R", "C", "LFE"…), empty when not set up or unlabeled.
    public var speakerNames: [String] {
        guard let layout = DeviceQuery.speakerLayout(id), layout.hasSpeakerPositions else { return [] }
        return layout.shortNames
    }

    /// AirPods and Beats: headphones Apple's Spatial Audio (with head tracking) is made for.
    public var isAppleHeadphones: Bool {
        let n = name.lowercased()
        return profile.kind == .airPodsMaxUSB || profile.kind == .airPodsMaxBluetooth
            || n.contains("airpods") || n.contains("beats") || n.contains("powerbeats")
    }

    /// "44.1–384 kHz · 16/24/32-bit"
    public var rangeSummary: String {
        guard let lo = capabilities.sampleRates.first, let hi = capabilities.sampleRates.last else { return "—" }
        var depths = Set(capabilities.physicalFormats.filter(\.isInteger).map(\.bitDepth)).sorted()
        if depths.isEmpty { depths = Set(capabilities.physicalFormats.map(\.bitDepth)).sorted() }
        let rates = lo == hi ? "\(SampleRate.format(lo)) kHz" : "\(SampleRate.format(lo))–\(SampleRate.format(hi)) kHz"
        let bits = depths.map(String.init).joined(separator: "/")
        return depths.isEmpty ? rates : String(localized: "\(rates) · \(bits)-bit", comment: "Sample-rate range, then the word lengths, e.g. “44.1–384 kHz · 16/24/32-bit”.")
    }
}

enum DeviceQuery {
    /// The device's speaker arrangement (Audio MIDI Setup → Configure Speakers), any channel count. nil when there is none,
    /// or only a driver's placeholder (`ChannelLayouts.isPlaceholder`).
    public static func speakerLayout(_ device: AudioObjectID) -> AVAudioChannelLayout? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyPreferredChannelLayout,
                                                 mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioChannelLayout>.size) else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioChannelLayout>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return nil }
        let layout = hdmiCorrected(AVAudioChannelLayout(layout: raw.assumingMemoryBound(to: AudioChannelLayout.self)), device: device)
        return ChannelLayouts.isPlaceholder(layout) ? nil : layout
    }

    /// macOS reports an HDMI or DisplayPort output's speakers for the channel count the link is at now, so a receiver left at
    /// 2 or 6 channels (by another app, or by its own handshake) read as a stereo or 5.1 setup and multichannel music was
    /// folded down to it. Only expand a stereo or 5.1 report. A configured quad or other
    /// custom layout should keep its speaker positions even on a wider link.
    /// While the link carries Dolby or DTS, macOS names no speakers at all. Planned from that, a surround song after an
    /// encoded one left in file order (L R C LFE) on a link that takes L R LFE C: center and LFE changed places.
    static func hdmiCorrected(_ layout: AVAudioChannelLayout, device: AudioObjectID) -> AVAudioChannelLayout {
        guard layout.channelCount == 2 || layout.channelCount == 6 || unnamed(layout.channelLabels) else { return layout }
        // The transport first: only HDMI and DisplayPort outputs have their stream formats read here.
        let transport = Transport((try? HAL.get(device, .global(kAudioDevicePropertyTransportType), initial: UInt32(0))) ?? 0)
        guard transport == .hdmi || transport == .displayPort else { return layout }
        let maxChannels = widestPCM(outputStreams(device).flatMap(physicalFormats))
        let labels = speakers(reported: layout.channelLabels, transport: transport, maxChannels: maxChannels)
        return labels == layout.channelLabels ? layout : ChannelLayouts.layout(labels: labels) ?? layout
    }

    /// An eight-channel MAT carrier doesn't give a stereo TV eight PCM speakers.
    static func widestPCM(_ formats: [AudioStreamRangedDescription]) -> Int {
        formats.filter { $0.mFormat.mFormatID == kAudioFormatLinearPCM }.map { Int($0.mFormat.mChannelsPerFrame) }.max() ?? 0
    }

    /// The pure rule of `hdmiCorrected`.
    static func speakers(reported: [AudioChannelLabel], transport: Transport, maxChannels: Int) -> [AudioChannelLabel] {
        guard transport == .hdmi || transport == .displayPort, maxChannels == 6 || maxChannels == 8 else { return reported }
        if unnamed(reported) { return Array(ChannelLayouts.hdmiEightChannelLabels.prefix(maxChannels)) }
        guard reported.count < maxChannels, reported.count == 2 || reported.count == 6,
              Set(reported) == Set(ChannelLayouts.hdmiEightChannelLabels.prefix(reported.count)) else { return reported }
        return Array(ChannelLayouts.hdmiEightChannelLabels.prefix(maxChannels))
    }

    private static func unnamed(_ labels: [AudioChannelLabel]) -> Bool {
        !labels.isEmpty && labels.allSatisfy { $0 == kAudioChannelLabel_Unknown }
    }

    /// The device's speaker arrangement (Audio MIDI Setup → Configure Speakers) for `channels` channels.
    static func preferredLayout(_ device: AudioObjectID, channels: Int) -> AVAudioChannelLayout? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyPreferredChannelLayout,
                                                 mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioChannelLayout>.size) else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioChannelLayout>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return nil }
        let layout = AVAudioChannelLayout(layout: raw.assumingMemoryBound(to: AudioChannelLayout.self))
        return Int(layout.channelCount) == channels ? layout : nil
    }

    static let standardRates: [Double] = [
        8_000, 11_025, 16_000, 22_050, 32_000, 44_100, 48_000, 88_200, 96_000,
        176_400, 192_000, 352_800, 384_000, 705_600, 768_000,
    ]

    static func allDeviceIDs() -> [AudioObjectID] {
        (try? HAL.getArray(AudioObjectID(kAudioObjectSystemObject), .global(kAudioHardwarePropertyDevices), of: AudioObjectID.self)) ?? []
    }

    static func defaultOutputDeviceID() -> AudioObjectID? {
        let id = try? HAL.get(AudioObjectID(kAudioObjectSystemObject), .global(kAudioHardwarePropertyDefaultOutputDevice), initial: AudioObjectID(0))
        return id.flatMap { $0 == 0 ? nil : $0 }
    }

    static func outputStreams(_ device: AudioObjectID) -> [AudioStreamID] {
        (try? HAL.getArray(device, .output(kAudioDevicePropertyStreams), of: AudioStreamID.self)) ?? []
    }

    static func inputStreams(_ device: AudioObjectID) -> [AudioStreamID] {
        (try? HAL.getArray(device, .init(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain),
                           of: AudioStreamID.self)) ?? []
    }

    static func outputChannelCount(_ device: AudioObjectID) -> Int {
        var address = AudioObjectPropertyAddress.output(kAudioDevicePropertyStreamConfiguration)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func physicalFormats(_ stream: AudioStreamID) -> [AudioStreamRangedDescription] {
        (try? HAL.getArray(stream, .global(kAudioStreamPropertyAvailablePhysicalFormats), of: AudioStreamRangedDescription.self)) ?? []
    }

    static func nominalRates(_ device: AudioObjectID) -> [Double] {
        let ranges = (try? HAL.getArray(device, .global(kAudioDevicePropertyAvailableNominalSampleRates), of: AudioValueRange.self)) ?? []
        var rates = Set<Double>()
        for range in ranges {
            if abs(range.mMaximum - range.mMinimum) < 0.5 {
                rates.insert(range.mMinimum)
            } else {
                standardRates.filter { $0 >= range.mMinimum - 0.5 && $0 <= range.mMaximum + 0.5 }.forEach { rates.insert($0) }
            }
        }
        return rates.sorted()
    }

    static func capabilities(_ device: AudioObjectID, supportsDoP: Bool, dopUnplayedCarriers: [Double]? = nil) -> DeviceCapabilities {
        var formats: [PhysicalFormat] = []
        var perStream: [[PhysicalFormat]] = []
        let all = outputStreams(device)
        let available = all.map(physicalFormats)
        for stream in available {
            var own: [PhysicalFormat] = []
            for ranged in stream where ranged.mFormat.mFormatID == kAudioFormatLinearPCM {
                let f = ranged.mFormat
                own.append(PhysicalFormat(
                    minRate: ranged.mSampleRateRange.mMinimum,
                    maxRate: ranged.mSampleRateRange.mMaximum,
                    bitDepth: Int(f.mBitsPerChannel),
                    isInteger: f.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0,
                    isMixable: f.mFormatFlags & kAudioFormatFlagIsNonMixable == 0,
                    channels: Int(f.mChannelsPerFrame)))
            }
            formats += own
            perStream.append(own)
        }
        // Capacity, not the current setting: an HDMI receiver left in 2-channel mode still offers 8.
        let current = all.map { try? HAL.get($0, .global(kAudioStreamPropertyVirtualFormat), initial: AudioStreamBasicDescription()) }
        let streams = zip(available, current).map { listed, format in
            (widest: widestPCM(listed), current: format?.mFormatID == kAudioFormatLinearPCM ? Int(format?.mChannelsPerFrame ?? 0) : 0)
        }
        // A compressed format can also be the *current* stream configuration. In that case
        // use the PCM list alone, keeping the old fallback for drivers without a list.
        let encodedNow = current.count == 1 && current[0].map { $0.mFormatID != kAudioFormatLinearPCM } == true
        let configured = encodedNow && !formats.isEmpty ? 0 : outputChannelCount(device)
        let channels = channelCapacity(streams: streams, configured: configured)
        let labels = speakerLayout(device).flatMap { $0.hasSpeakerPositions ? $0.channelLabels : nil }
        var capabilities = DeviceCapabilities(sampleRates: nominalRates(device), physicalFormats: Array(Set(formats)),
                                  outputChannels: channels, supportsDoP: supportsDoP,
                                  speakerLayoutChannels: labels?.count,
                                  streamFormats: perStream.count > 1 ? perStream : nil, dopUnplayedCarriers: dopUnplayedCarriers)
        capabilities.speakerLabels = labels
        // Formats for compressed streams (an HDMI output's): only a single stream's, which is where they are set.
        if all.count == 1 {
            let transport = try? HAL.get(device, .global(kAudioDevicePropertyTransportType), initial: UInt32(0))
            let encoded = available[0].filter {
                if $0.mFormat.mFormatID == DolbyAC4.formatID {
                    return transport == kAudioDeviceTransportTypeHDMI && OutputSession.ac4Words($0.mFormat)
                }
                return $0.mFormat.mFormatID != kAudioFormatLinearPCM
            }.map {
                EncodedFormat(formatID: $0.mFormat.mFormatID, minRate: $0.mSampleRateRange.mMinimum, maxRate: $0.mSampleRateRange.mMaximum,
                              channels: Int($0.mFormat.mChannelsPerFrame))
            }
            if !encoded.isEmpty {
                capabilities.encodedFormats = Array(Set(encoded))
                capabilities.sampleRates = pcmRates(capabilities.sampleRates, formats: capabilities.physicalFormats, encoded: encoded)
            }
        }
        return capabilities
    }

    /// The device's rates without those only a compressed format has. An HDMI receiver that takes TrueHD lists 768 kHz, the
    /// rate TrueHD travels at, though its own PCM ends at 192: shown, or offered as a fixed rate, it would be wrong. A rate
    /// no format explains stays, as does everything for a device that lists no PCM format.
    static func pcmRates(_ rates: [Double], formats: [PhysicalFormat], encoded: [EncodedFormat]) -> [Double] {
        guard !formats.isEmpty else { return rates }
        return rates.filter { rate in formats.contains { $0.supports(rate: rate) } || !encoded.contains { $0.supports(rate: rate) } }
    }

    /// Channels the device can carry: per stream, the widest format it offers (or its current one,
    /// if wider), summed across streams; never less than what's configured right now.
    static func channelCapacity(streams: [(widest: Int, current: Int)], configured: Int) -> Int {
        max(configured, streams.reduce(0) { $0 + max($1.widest, $1.current) })
    }

    static func volumeElements(_ device: AudioObjectID) -> [UInt32] {
        volumeElements(channels: capabilities(device, supportsDoP: false).outputChannels) {
            HAL.has(device, $0) && HAL.isSettable(device, $0)
        }
    }

    static func volumeElements(channels: Int = 2, settable: (AudioObjectPropertyAddress) -> Bool) -> [UInt32] {
        func available(_ element: UInt32) -> Bool {
            settable(.output(kAudioDevicePropertyVolumeScalar, element: element))
        }
        if available(kAudioObjectPropertyElementMain) { return [kAudioObjectPropertyElementMain] }
        guard channels > 0, let last = UInt32(exactly: channels) else { return [] }
        let elements = UInt32(1)...last
        return elements.allSatisfy(available) ? Array(elements) : []
    }

    /// Names some USB DACs give their output, which say nothing about which device it is.
    static let genericNames: Set<String> = [
        "headphone", "headphones", "headset", "speaker", "speakers", "earphone", "earphones", "audio", "usb audio",
        "usb audio device", "usb-c audio", "usb advanced audio device", "usb audio dac", "dac", "output", "line out",
        "analog", "analog output", "digital output", "speaker/hp", "speaker/headphone",
    ]

    /// The name to show for a device. Cheap USB-C DACs often call their output just "Headphone" (the UGREEN CM450
    /// does), which is useless in a device list; for those, the USB product name from the model UID is used instead
    /// ("UGREEN CM450"), or the manufacturer is put in front of the name.
    static func displayName(_ name: String, manufacturer: String, modelUID: String?, transport: Transport) -> String {
        guard transport == .usb, genericNames.contains(name.trimmingCharacters(in: .whitespaces).lowercased()) else { return name }
        // Apple's USB audio driver builds the model UID as "<product>:<vendor ID>:<product ID>".
        var parts = (modelUID ?? "").split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count >= 3, parts.suffix(2).allSatisfy({ $0.count == 4 && $0.allSatisfy(\.isHexDigit) }) { parts.removeLast(2) }
        var product = parts.joined(separator: ":").trimmingCharacters(in: .whitespaces)
        for suffix in [" USB Audio", " USB-C Audio", " Audio"] where product.count > suffix.count
            && product.lowercased().hasSuffix(suffix.lowercased()) {
            product = String(product.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        let vendor = manufacturer.trimmingCharacters(in: .whitespaces)
        if !product.isEmpty, !genericNames.contains(product.lowercased()), product.lowercased() != vendor.lowercased() {
            return vendor.isEmpty || product.localizedCaseInsensitiveContains(vendor) ? product : "\(vendor) \(product)"
        }
        return vendor.isEmpty || name.localizedCaseInsensitiveContains(vendor) ? name : "\(vendor) \(name)"
    }

    static func snapshot(_ id: AudioObjectID, defaultID: AudioObjectID?, dopEnabledUIDs: Set<String>) -> OutputDevice? {
        guard outputChannelCount(id) > 0 else { return nil }
        let uid = HAL.getString(id, .global(kAudioDevicePropertyDeviceUID)) ?? "\(id)"
        let transport = Transport((try? HAL.get(id, .global(kAudioDevicePropertyTransportType), initial: UInt32(0))) ?? 0)
        let manufacturer = HAL.getString(id, .global(kAudioObjectPropertyManufacturer)) ?? ""
        let modelUID = HAL.getString(id, .global(kAudioDevicePropertyModelUID))
        let caps = capabilities(id, supportsDoP: dopEnabledUIDs.contains(uid),
                                dopUnplayedCarriers: DoPDACListStore.shared.list.knownDAC(for: USBIdentity.identity(forUID: uid))?.noDoPCarriers)
        let volume = volumeElements(channels: caps.outputChannels) { HAL.has(id, $0) && HAL.isSettable(id, $0) }
        var device = OutputDevice(
            id: id,
            uid: uid,
            name: displayName(HAL.getString(id, .global(kAudioObjectPropertyName)) ?? String(localized: "Unknown Device"),
                              manufacturer: manufacturer, modelUID: modelUID, transport: transport),
            manufacturer: manufacturer,
            modelUID: modelUID,
            transport: transport,
            nominalSampleRate: (try? HAL.get(id, .global(kAudioDevicePropertyNominalSampleRate), initial: Float64(0))) ?? 0,
            capabilities: caps,
            hasHardwareVolume: !volume.isEmpty,
            isDefault: id == defaultID,
            builtInDataSource: transport == .builtIn ? try? HAL.get(id, .output(kAudioDevicePropertyDataSource), initial: UInt32(0)) : nil)
        if transport == .bluetooth || transport == .bluetoothLE {
            // Whether AirPods Max are on the cable or the radio (`isAirPodsMaxAudioOnCable`), read once here rather than on every
            // look at the profile.
            device.outputLatencyFrames = (try? HAL.get(id, .output(kAudioDevicePropertyLatency), initial: UInt32(0))).map(Int.init)
            if device.name.lowercased().contains("airpods max") {
                device.airPodsMaxCableAttached = USBRegistry.isConnected(productContaining: DeviceProfile.airPodsMaxUSBProduct)
            }
        }
        return device
    }

    /// UIDs of the connected outputs: cheap, no formats read.
    static func outputUIDs() -> Set<String> {
        Set(allDeviceIDs().filter { outputChannelCount($0) > 0 }.compactMap { HAL.getString($0, .global(kAudioDevicePropertyDeviceUID)) }
            .filter { !GroupAggregate.isGroupAggregateUID($0) && !SystemOutput.isSystemOutputUID($0) })
    }

    static func outputDevices(dopEnabledUIDs: Set<String>) -> [OutputDevice] {
        let def = defaultOutputDeviceID()
        return allDeviceIDs().compactMap { snapshot($0, defaultID: def, dopEnabledUIDs: dopEnabledUIDs) }
            .filter { $0.transport != .aggregate || !$0.name.hasPrefix("CADefaultDeviceAggregate") }
            // The aggregate a speaker group plays through is how the group plays, not an output to choose.
            .filter { !GroupAggregate.isGroupAggregateUID($0.uid) }
            // Mac Sound Output's own outputs: playing to one from Vespertine would go round through the helper to the group it
            // stands for, so Vespertine plays the group itself.
            .filter { !SystemOutput.isSystemOutputUID($0.uid) }
    }
}
