//
// Vespertine: value types describing sources, devices and the chosen output plan.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation

/// What a decoded file natively is.
public struct SourceFormat: Sendable, Hashable, Codable {
    public enum Encoding: String, Sendable, Codable {
        case pcm       // integer or float PCM, lossless
        case lossy     // MP3, AAC, Vorbis, Opus …
        case dsd       // DSF / DSDIFF
    }

    public var encoding: Encoding
    public var codec: String            // "FLAC", "ALAC", "WAV" …
    /// PCM sample rate; for DSD the 1-bit rate (e.g. 2_822_400).
    public var sampleRate: Double
    /// Bits per sample for integer PCM; nil for lossy / float / DSD.
    public var bitDepth: Int?
    public var channels: Int
    /// The speaker of each channel (Core Audio channel labels), when the file says and it is multichannel.
    public var channelLabels: [UInt32]?
    /// The first AC-4 presentation's MP4 codecs parameter, when explicitly signalled.
    public internal(set) var ac4CodecParameter: String?
    /// Only filled by the engine after a complete IEC 61937-14 preflight on this file.
    var ac4CarrierRate: Double?
    /// The container or the selected stream can rule out the system renderer.
    var systemAtmosAllowed: Bool?
    public var canUseSystemAtmos: Bool { codec == DolbyAtmos.codecName && systemAtmosAllowed != false }
    /// Count before a supported object presentation was rendered locally.
    public internal(set) var bedChannels: Int?
    var estimatedIMS: Bool?
    /// Speaker count before choosing a horizontal Ambisonic decoder for a named layout.
    var ambisonicDefaultChannels: Int?

    /// Re-evaluate scene width for the destination without opening a decoder
    /// or querying HAL from an output picker.
    public func forecastSource(on device: OutputDevice, settings: EngineSettings) -> SourceFormat {
        var copy = self
        let group = settings.group(forOutputUID: device.uid)
        let scene = ImmersiveLayout.resolve(on: device, group: group)
        if let ambisonicDefaultChannels {
            let ring = HorizontalAmbisonics(IAMFOutput.resolve(device, group: group))
            copy.channels = ring?.roles.count ?? ambisonicDefaultChannels
            copy.channelLabels = ring?.roles.map(\.channelLabel)
        } else if codec.hasPrefix("Eclipsa Audio (IAMF)") {
            let output = IAMFOutput.resolve(device, group: group)
            copy.channels = output.roles.count
            copy.channelLabels = output.roles.map(\.channelLabel)
        } else if codec == "Dolby Atmos (TrueHD)", !settings.trueHDObjects, let bedChannels {
            copy.channels = bedChannels
            copy.channelLabels = nil
        } else if estimatedIMS == true && !settings.spatializesStereo(for: device) {
            copy.channels = 2
            copy.channelLabels = nil
            copy.estimatedIMS = false
        } else if codec == DolbyAC4.objectCodec || codec == DolbyAC4.directCodec || estimatedIMS == true ||
                  (codec == DolbyAtmos.codecName && (channels == 12 || channels == 16)) {
            copy.channels = scene.roles.count
            copy.channelLabels = scene.roles.map(\.channelLabel)
        }
        return copy
    }

    public init(encoding: Encoding, codec: String, sampleRate: Double, bitDepth: Int?, channels: Int, channelLabels: [UInt32]? = nil) {
        self.encoding = encoding
        self.codec = codec
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.channels = channels
        self.channelLabels = channelLabels
    }

    /// "DSD64", "DSD128" … for DSD sources.
    public var dsdName: String? {
        guard encoding == .dsd else { return nil }
        return "DSD\(Int((sampleRate / 44_100).rounded()))"
    }

    public var shortDescription: String {
        if let dsdName { return dsdName }
        let rate = SampleRate.format(sampleRate)
        if let bitDepth { return "\(bitDepth)/\(rate)" }
        return rate + " kHz"
    }
}

/// One physical format a device stream can be switched to.
public struct PhysicalFormat: Sendable, Hashable, Codable {
    public var minRate: Double
    public var maxRate: Double
    public var bitDepth: Int
    public var isInteger: Bool
    public var isMixable: Bool
    public var channels: Int

    public init(minRate: Double, maxRate: Double, bitDepth: Int, isInteger: Bool, isMixable: Bool, channels: Int) {
        self.minRate = minRate
        self.maxRate = maxRate
        self.bitDepth = bitDepth
        self.isInteger = isInteger
        self.isMixable = isMixable
        self.channels = channels
    }

    public func supports(rate: Double) -> Bool {
        rate >= minRate - 0.5 && rate <= maxRate + 0.5
    }
}

/// A format other than linear PCM that an output stream can be set to (an HDMI output's formats for compressed streams).
public struct EncodedFormat: Sendable, Hashable, Codable {
    /// Core Audio's format ID (a four-character code).
    public var formatID: UInt32
    public var minRate: Double
    public var maxRate: Double
    public var channels: Int

    public init(formatID: UInt32, minRate: Double, maxRate: Double, channels: Int) {
        self.formatID = formatID
        self.minRate = minRate
        self.maxRate = maxRate
        self.channels = channels
    }

    public func supports(rate: Double) -> Bool { rate >= minRate - 0.5 && rate <= maxRate + 0.5 }
}

/// What the planner needs to know about an output device.
public struct DeviceCapabilities: Sendable, Hashable, Codable {
    /// Discrete nominal rates the device can be set to, ascending.
    public var sampleRates: [Double]
    public var physicalFormats: [PhysicalFormat]
    public var outputChannels: Int
    /// User opted in: the DAC decodes DSD-over-PCM markers.
    public var supportsDoP: Bool
    /// Channels in the device's configured speaker layout (Audio MIDI Setup → Configure Speakers),
    /// when those channels carry real speaker positions. nil when unconfigured or just numbered.
    public var speakerLayoutChannels: Int?
    /// Ordered positions from the same preferred-layout read as the count.
    public var speakerLabels: [UInt32]?
    /// Each output stream's own formats, in stream order, when the device has more than one stream (an 8-channel DAC as
    /// four stereo streams). `physicalFormats` merges them. nil for a single stream, or when not known.
    public var streamFormats: [[PhysicalFormat]]?
    /// DoP carrier rates this DAC offers as PCM rates but doesn't play DSD at (`DoPKnownDAC.noDoPCarriers`). nil: none known.
    public var dopUnplayedCarriers: [Double]?
    /// The formats other than linear PCM its streams offer (a single-stream device's). nil: none, or not known.
    public var encodedFormats: [EncodedFormat]?
    /// Whether it lists a format for Dolby TrueHD, under any of the IDs macOS uses for one (`BitstreamFormat.trueHDFormatIDs`):
    /// what the planner sends TrueHD on, so what is said about the output's formats has to ask this too.
    public var offersTrueHD: Bool { encodedFormats?.contains { BitstreamFormat.trueHDFormatIDs.contains($0.formatID) } == true }
    /// HDMI or DisplayPort transport, retained in capability reports. Older snapshots omit this field.
    public var isDisplayLink: Bool?

    public init(sampleRates: [Double], physicalFormats: [PhysicalFormat], outputChannels: Int, supportsDoP: Bool,
                speakerLayoutChannels: Int? = nil, streamFormats: [[PhysicalFormat]]? = nil, dopUnplayedCarriers: [Double]? = nil) {
        self.sampleRates = sampleRates.sorted()
        self.physicalFormats = physicalFormats
        self.outputChannels = outputChannels
        self.supportsDoP = supportsDoP
        self.speakerLayoutChannels = speakerLayoutChannels
        self.streamFormats = streamFormats
        self.dopUnplayedCarriers = dopUnplayedCarriers
    }

    /// Whether DSD carried at `carrier` goes to this DAC natively: DoP is on for it, and the carrier isn't one it is
    /// known not to play.
    public func playsDoP(at carrier: Double) -> Bool {
        supportsDoP && !(dopUnplayedCarriers ?? []).contains { abs($0 - carrier) < 0.5 }
    }

    public func supports(rate: Double) -> Bool {
        sampleRates.contains { abs($0 - rate) < 0.5 }
    }

    /// Whether a real integer `bits`-bit format exists at `rate` for `channels` channels.
    public func offersInteger(bits: Int, at rate: Double, channels: Int) -> Bool {
        routeDepth(at: rate, channels: channels, requiredInteger: bits) != nil
    }

    /// Depth available at this clock for the channels actually written. On a multi-stream interface
    /// the first channels always go to the first stream, even if a later stream could hold them all.
    /// A missing result means the listed formats don't cover the route.
    func routeDepth(at rate: Double, channels: Int, dop: Bool = false, requiredInteger: Int? = nil) -> Int? {
        let streams = streamFormats ?? [physicalFormats]
        var remaining = channels, depth = Int.max
        for stream in streams where remaining > 0 {
            let available = stream.filter { $0.supports(rate: rate) && $0.channels > 0 }
            guard let width = available.map(\.channels).max() else { return nil }
            let used = min(remaining, width)
            let formats = available.filter { $0.channels >= used }
            if let requiredInteger {
                guard formats.contains(where: { $0.isInteger && $0.bitDepth == requiredInteger }) else { return nil }
                depth = requiredInteger
                remaining -= used
                continue
            }
            let integer = formats.filter(\.isInteger).map(\.bitDepth).max()
            guard let bits = integer ?? (dop ? nil : formats.map(\.bitDepth).max()), !dop || bits >= 24 else { return nil }
            depth = min(depth, bits)
            remaining -= used
        }
        return remaining == 0 && channels > 0 ? depth : nil
    }

    /// Highest integer bit depth available at `rate` (falls back to 24).
    public func bestIntegerBitDepth(at rate: Double) -> Int {
        let depths = physicalFormats.filter { $0.isInteger && $0.supports(rate: rate) }.map(\.bitDepth)
        return depths.max() ?? physicalFormats.filter { $0.supports(rate: rate) }.map(\.bitDepth).max() ?? 24
    }
}

/// How the user wants the device rate chosen.
public enum RatePolicy: Sendable, Hashable, Codable {
    /// Switch to the source rate; convert only when the device cannot.
    case matchSource
    /// Always run at one rate (e.g. 96 kHz).
    case fixed(Double)
    /// Always run at the device maximum.
    case maximum
}

/// A single carrier an output can refuse. The same hardware may accept another clock,
/// width or format ID. A packed TrueHD song uses the link's two channels, even for 5.1.
public enum OutputCarrier: Hashable, Sendable {
    case encoded(UInt32, rate: Double, channels: Int)
    case iecOverPCM(rate: Double)
    case dop(rate: Double, channels: Int)
}

/// Everything the engine will do between file and DAC.
public struct OutputPlan: Sendable, Hashable {
    /// `pcm`: decoded audio. `dop`: DSD in DoP frames. `bitstream`: Dolby/DTS frames in IEC 61937 bursts
    /// for a receiver to decode. The last two must reach the device untouched.
    public enum Mode: String, Sendable { case pcm, dop, bitstream }
    /// Passed through untouched (no gain, dither or resampling), with the device held exclusively.
    public var isPassthrough: Bool { mode != .pcm }

    public var mode: Mode
    public var deviceSampleRate: Double
    /// Rate of the PCM stream fed to the converter (DSD→PCM output rate, or the PCM source rate).
    public var decodedSampleRate: Double
    public var physicalBitDepth: Int
    public var channels: Int
    public var resamples: Bool { abs(decodedSampleRate - deviceSampleRate) > 0.5 }
    public var dsdConvertedToPCM: Bool
    public var reason: String
    /// DSD converted to PCM only because DoP is off for this device, which offers the DoP carrier rate at 24-bit
    /// integer: switching DoP on would play it natively (if the DAC understands DoP). The signal path offers that switch.
    public var dopAvailable = false
    /// Channels the device receives when they differ from `channels` (Spatial Audio renders to 2).
    public var deviceChannelCount: Int? = nil
    /// Multichannel rendered for headphones with Spatial Audio.
    public var spatial: SpatialMode = .off
    /// The layout (a Core Audio layout tag) Spatial Audio places the channels on: one holding every speaker of
    /// the source, so a 3.1 keeps its LFE, an LCRS its centres, a 7.1.4 its heights. nil: the standard layout of
    /// `channels`. The decoded stream is converted to it, so `channels` is its channel count.
    public var spatialBed: UInt32? = nil
    /// A discrete multichannel output with no speaker setup: the speaker each output carries (see
    /// `ChannelLayouts.discreteLabels`); the converter sends each source channel to one output, unmixed. nil otherwise.
    public var routeLabels: [UInt32]? = nil
    /// Configured speakers, distinct from the source-driven order used for unnamed outputs.
    public var destinationLabels: [UInt32]? = nil
    /// Spatialize stereo: a stereo or mono source upmixed to 5.1 (`StereoUpmixer`) before the rest of the path (Spatial
    /// Audio's 5.1 bed, the outputs in standard order, or the speaker setup). `channels` is then the upmixed stream's.
    public var upmix = false
    /// Integer mode requested: decoded straight to 32-bit integers and sent to a non-mixable Int32 device
    /// format untouched (32-bit sources exact). Only for plain PCM with nothing to change the samples.
    public var integerSamples = false
    /// "Match 16-bit sources": what became of a 16-bit source the setting applied to. nil: it didn't apply.
    public var sixteenBit: SixteenBitMatch? = nil
    /// Bitstream on a device format of its own rather than as 16-bit PCM: the Core Audio format ID the stream is set to
    /// (Dolby TrueHD in MAT frames, `BitstreamFormat.trueHDFormatID`). The words are written to it as they are. nil: PCM.
    public var encodedFormatID: UInt32? = nil
    /// The sample rate of the TrueHD stream sent in `encodedFormatID` (the carrier's own rate is `deviceSampleRate`).
    public var trueHDRate: Double? = nil
    /// "Keep speakers in place": the PCM (at `deviceSampleRate`, `channels`, after every step Vespertine applies) is packed
    /// losslessly into Dolby TrueHD and sent on the output's TrueHD format (`TrueHDPacking`). nil: sent as it is.
    public var packed: TrueHDPack? = nil
    /// Why an enabled receiver option fell back to local playback.
    public enum ReceiverFallback: Sendable, Hashable { case unlisted, refused, unavailable, packing }
    public var receiverFallback: ReceiverFallback? = nil

    /// Channels the decoded stream (and ring) carries: `channels`. Channels written to the device:
    public var deviceChannels: Int { deviceChannelCount ?? channels }

    var carrier: OutputCarrier? {
        if let packed { return .encoded(packed.formatID, rate: packed.carrierRate, channels: 2) }
        if let encodedFormatID { return .encoded(encodedFormatID, rate: deviceSampleRate, channels: deviceChannels) }
        switch mode {
        case .dop: return .dop(rate: deviceSampleRate, channels: deviceChannels)
        case .bitstream: return .iecOverPCM(rate: deviceSampleRate)
        case .pcm: return nil
        }
    }

    /// Two plans can be joined gaplessly when the device does not need to be touched.
    public func isDeviceCompatible(with other: OutputPlan) -> Bool {
        // A matched word bypasses the fader even when ordinary PCM also uses 16 bits.
        mode == other.mode && integerSamples == other.integerSamples && abs(deviceSampleRate - other.deviceSampleRate) < 0.5
            && (sixteenBit == .requested) == (other.sixteenBit == .requested)
            && physicalBitDepth == other.physicalBitDepth && channels == other.channels
            && deviceChannels == other.deviceChannels && spatial == other.spatial && spatialBed == other.spatialBed && upmix == other.upmix
            && encodedFormatID == other.encodedFormatID && packed == other.packed
            && trueHDRate.map(TrueHDUnits.isQuadRate) == other.trueHDRate.map(TrueHDUnits.isQuadRate)
            && destinationLabels == other.destinationLabels
    }
}

/// "Match 16-bit sources" for one plan. The samples are the same either way; only the word the DAC receives differs.
public enum SixteenBitMatch: Sendable, Hashable {
    /// The device was asked for its own 16-bit mode at the source rate (`physicalBitDepth` is 16).
    case requested
    /// The device has no 16-bit mode at this rate: sent zero-padded to `physicalBitDepth` as before.
    case noMode
}

public enum SampleRate {
    public static let family441: [Double] = [44_100, 88_200, 176_400, 352_800, 705_600]
    public static let family48: [Double] = [48_000, 96_000, 192_000, 384_000, 768_000]

    /// "44.1", "48", "192", "352.8"
    public static func format(_ rate: Double) -> String {
        let k = rate / 1000
        if abs(k.rounded() - k) < 0.01 { return String(Int(k.rounded())) }
        return String(format: "%.1f", k)
    }

    public static func isFamily441(_ rate: Double) -> Bool {
        let ratio = rate / 44_100
        return abs(ratio.rounded() - ratio) < 0.0001 && ratio >= 1
    }

    /// `a` is `b` times a whole number, to within the same 0.5 Hz as `DeviceCapabilities.supports`. A relative
    /// tolerance would let a rate a few hertz off the source count as "one times" it.
    static func isIntegerMultiple(_ a: Double, of b: Double) -> Bool {
        guard b > 0 else { return false }
        let n = (a / b).rounded()
        return n >= 1 && abs(a - n * b) < 0.5
    }
}
