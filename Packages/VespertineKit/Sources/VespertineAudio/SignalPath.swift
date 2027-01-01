//
// Vespertine: a truthful description of what happens between file and DAC.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreAudio
import Foundation

public struct SignalPath: Sendable, Hashable {
    public enum VolumeStage: Sendable, Hashable {
        case hardware          // DAC's own control; samples untouched
        case digital(dB: Double)
        case fixed             // no volume control; samples untouched
    }

    public var source: SourceFormat
    public var decoderName: String
    /// Requested comparison on an eligible local scene. Absent for a single presentation.
    public var sceneMix: SceneMix? = nil
    /// The requested comparison is not heard yet: what was queued before it is still playing.
    public var sceneMixPending = false
    /// A local object render plays its channel mix now, chosen or after damaged object data, not its objects.
    public var channelMixHeard = false
    public var plan: OutputPlan
    public var applied: AppliedFormat
    public var deviceName: String
    public var deviceUID: String
    public var deviceProfile: DeviceProfile
    public var volume: VolumeStage
    public var replayGainDB: Double?
    /// The equalizer preset applied (its name), nil = none.
    public var equalizer: String? = nil
    /// The preset chosen for this output that can't be applied to this stream (DoP, bitstream), by name; nil = none chosen.
    public var bypassedEqualizer: String? = nil
    /// Left/right balance applied to this stream: -1 (left) ... 1 (right), 0 = none.
    public var balance: Double = 0
    /// Why the balance chosen for this output is not applied to this stream; nil = none chosen, or it is applied.
    public var bypassedBalance: BalanceBypass? = nil
    /// Playback speed applied to this stream (varispeed): 1 = as recorded, and nothing is done to the samples.
    public var speed: Double = 1
    /// Why the speed chosen is not applied to this stream; nil = none chosen, or it is applied.
    public var bypassedSpeed: SpeedBypass? = nil
    /// The room correction profile applied (its name), nil = none.
    public var roomCorrection: String? = nil
    /// The room correction chosen for this output that doesn't apply to this stream (native DSD kept, bitstream,
    /// channels that don't match its speakers), by name; nil = none chosen.
    public var bypassedRoomCorrection: String? = nil
    /// A speaker's measured room correction filter is too long for this sample rate, so it's left out.
    public var roomFiltersSkipped = false
    /// For a speaker group: the DACs that carry some of the song and are resampled to follow the clock leader.
    public var resampledMembers: [String] = []
    /// A speaker group's own account of the song: which DACs carry it and what reaches each one. When set it decides the badge
    /// (`GroupSignalPath`), and a room correction that only delays in whole frames does not count as changing the samples.
    public var group: GroupSignalPath? = nil
    /// Shared mode only: another app is sending sound to the same device right now, so macOS mixes it in.
    public var otherAppsPlaying = false
    /// Decoder units affected by damage. Packet counts alone do not tell us a duration.
    public var concealedFrames = 0

    public var concealedDuration: TimeInterval? {
        guard concealedFrames > 0 else { return nil }
        if source.encoding == .dsd { return Double(concealedFrames) / 75 }
        if plan.mode == .pcm, source.sampleRate > 0, source.bedChannels != nil || decoderName.hasPrefix("OpenJOC") {
            return Double(concealedFrames) / source.sampleRate
        }
        return nil
    }

    private var damageBadge: String {
        source.encoding == .dsd ? String(localized: "DAMAGED FRAMES SILENCED", comment: "Status badge (short, uppercase).")
            : String(localized: "Damaged audio").localizedUppercase
    }
    /// Frames of this track in which a decoded Dolby peak that would have passed full scale was turned down (`PeakGuardDecoder`).
    /// Every other sample is as decoded.
    public var limitedFrames = 0
    /// Song transitions, while their master switch is on; nil while it's off.
    public var transition: TransitionStage? = nil
    /// The fader for play, pause, stop, skip and seek is ramping the samples right now (never for words it doesn't scale:
    /// DSD, bitstream, integer, matched 16-bit). While it does, the samples are no longer the file's.
    public var faderRamping = false
    /// A network renderer (UPnP AV / OpenHome) plays the song: what Vespertine sent it. When set it decides the badge, and the
    /// path is never `isBitPerfect` (that is a claim about what the DAC receives, which can't be read back from a renderer).
    public var renderer: RendererStage? = nil
    /// The song came from a music server that sent something other than the file it lists (it converted it on the way). What
    /// Vespertine was handed is then not the original, so the path is never `isBitPerfect`, however cleanly it plays from here.
    public var convertedByServer = false

    /// What Vespertine sends a network renderer.
    public struct RendererStage: Sendable, Hashable {
        /// What changed the samples before they were encoded (none: the original file's bytes were sent).
        public enum Processing: String, Sendable, Hashable, CaseIterable {
            // In the order the badge names them. The last four are what a fixed-format output (AirPlay's ALAC 16/44.1) does
            // to a song that isn't already in its format.
            case roomCorrection, equalizer, volume, replayGain, format, resampled, dithered, downmix, dsdToPCM
        }

        /// How the music gets there: a renderer pulls a file from Vespertine's server, or Vespertine pushes the frames
        /// (AirPlay, always ALAC 16-bit / 44.1 kHz stereo, on this Mac's clock).
        public enum Transport: String, Sendable, Hashable {
            case pull, airPlay
        }

        public var name: String
        /// "OpenHome" or "UPnP AV".
        public var protocolName: String
        public var processing: [Processing]
        /// The codec of the stream sent: the file's own when passed through, FLAC when processed.
        public var sentCodec: String
        public var sentSampleRate: Double
        public var sentBitDepth: Int?
        public var sentChannels: Int
        /// The renderer joins songs itself (OpenHome, AV with SetNextAVTransportURI).
        public var gapless: Bool
        /// What the renderer said it can play and this song goes beyond.
        public var warnings: [String]
        public var transport: Transport = .pull

        public init(name: String, protocolName: String, processing: [Processing], sentCodec: String, sentSampleRate: Double,
                    sentBitDepth: Int?, sentChannels: Int, gapless: Bool, warnings: [String] = [], transport: Transport = .pull) {
            self.transport = transport
            self.name = name
            self.protocolName = protocolName
            self.processing = processing
            self.sentCodec = sentCodec
            self.sentSampleRate = sentSampleRate
            self.sentBitDepth = sentBitDepth
            self.sentChannels = sentChannels
            self.gapless = gapless
            self.warnings = warnings
        }

        public var passesThrough: Bool { processing.isEmpty }

        /// The format sent, short: "16/44.1".
        public var sentFormatShort: String {
            sentBitDepth.map { "\($0)/\(SampleRate.format(sentSampleRate))" } ?? SampleRate.format(sentSampleRate)
        }

        /// What changed the samples, as small badges (an AirPlay song's conversion steps).
        public var stepBadges: [String] {
            Processing.allCases.filter(processing.contains).map { step in
                switch step {
                case .roomCorrection: String(localized: "ROOM CORRECTION", comment: "Small badge (short, uppercase): a step that changed the samples sent.")
                case .equalizer: String(localized: "EQ", comment: "Small badge (short, uppercase): a step that changed the samples sent.")
                case .volume: String(localized: "VOLUME", comment: "Small badge (short, uppercase): Vespertine's digital volume changed the samples sent.")
                case .replayGain: String(localized: "REPLAYGAIN", comment: "Small badge (short, uppercase): a step that changed the samples sent.")
                case .format: String(localized: "DECODED", comment: "Small badge (short, uppercase): the file was decoded to be sent.")
                case .resampled: String(localized: "RESAMPLED", comment: "Small badge (short, uppercase): the song was resampled to the rate sent.")
                case .dithered: String(localized: "DITHERED", comment: "Small badge (short, uppercase): the samples were reduced to 16 bits with TPDF dither.")
                case .downmix: String(localized: "DOWNMIX", comment: "Small badge (short, uppercase): more channels were mixed down to stereo.")
                case .dsdToPCM: String(localized: "DSD→PCM", comment: "Small badge (short, uppercase): DSD was converted to PCM.")
                }
            }
        }

        /// The badge: what was sent, never a claim about the renderer's DAC.
        public func badge(source: SourceFormat) -> String {
            if transport == .airPlay {
                if source.encoding == .lossy {
                    return String(localized: "LOSSY SOURCE · \(sentFormatShort) SENT", comment: "Status badge (short, uppercase): a lossy file decoded and sent to an AirPlay receiver; %@ is e.g. 16/44.1.")
                }
                return processing.isEmpty
                    ? String(localized: "BIT-PERFECT · \(sentFormatShort) SENT", comment: "Status badge (short, uppercase): the file's own samples were sent to a network player unchanged; %@ is e.g. 16/44.1. It says what was sent, not what the player's DAC received.")
                    : String(localized: "CONVERTED · \(sentFormatShort) SENT", comment: "Status badge (short, uppercase): the song was converted (resampled, dithered, processed) to the format an AirPlay receiver takes; %@ is e.g. 16/44.1.")
            }
            if let first = Processing.allCases.first(where: processing.contains) {
                return switch first {
                case .roomCorrection: String(localized: "PROCESSED · ROOM CORRECTION", comment: "Status badge (short, uppercase): a network renderer gets Vespertine's room-corrected stream.")
                case .equalizer: String(localized: "PROCESSED · EQ", comment: "Status badge (short, uppercase): a network renderer gets Vespertine's equalized stream.")
                case .volume: String(localized: "PROCESSED · VOLUME", comment: "Status badge (short, uppercase): a network renderer gets a stream with Vespertine's digital volume.")
                case .replayGain: String(localized: "PROCESSED · REPLAYGAIN", comment: "Status badge (short, uppercase): a network renderer gets a stream with ReplayGain applied.")
                case .resampled: String(localized: "RESAMPLED · \(sentFormatShort) SENT", comment: "Status badge (short, uppercase): the song was resampled to a rate the network player takes; %@ is e.g. 24/48.")
                case .downmix: String(localized: "FOLDED TO STEREO · \(sentFormatShort) SENT", comment: "Status badge (short, uppercase): a surround song was folded down to the two channels the network player takes; %@ is e.g. 24/48.")
                case .dsdToPCM: String(localized: "DSD AS PCM · \(sentFormatShort) SENT", comment: "Status badge (short, uppercase): a DSD song was converted to PCM for a network player that doesn't play DSD; %@ is e.g. 24/44.1.")
                case .format, .dithered: String(localized: "PROCESSED · FLAC", comment: "Status badge (short, uppercase): the file was decoded and sent to a network renderer as FLAC (it doesn't take the file's own format).")
                }
            }
            switch source.encoding {
            case .lossy: return String(localized: "LOSSY SOURCE · SENT AS IS", comment: "Status badge (short, uppercase): a lossy file's own bytes were sent to a network renderer.")
            case .dsd: return String(localized: "NATIVE DSD · \(source.dsdName ?? "DSD") SENT", comment: "Status badge (short, uppercase): a DSD file's own bytes were sent to a network renderer; %@ is DSD64 etc.")
            case .pcm:
                let format = sentBitDepth.map { "\($0)/\(SampleRate.format(sentSampleRate))" } ?? SampleRate.format(sentSampleRate)
                return String(localized: "BIT-PERFECT · \(format) SENT", comment: "Status badge (short, uppercase): the file's own bytes were sent to a network renderer unchanged; %@ is e.g. 24/192. It says what was sent, not what the renderer's DAC received.")
            }
        }
    }

    /// The path of a song sent to a network renderer. The plan and "applied" format describe the stream sent.
    public static func renderer(_ stage: RendererStage, source: SourceFormat, decoderName: String, volume: VolumeStage,
                                replayGainDB: Double? = nil, equalizer: String? = nil, roomCorrection: String? = nil) -> SignalPath {
        let plan = OutputPlan(mode: .pcm, deviceSampleRate: stage.sentSampleRate, decodedSampleRate: stage.sentSampleRate,
                              physicalBitDepth: stage.sentBitDepth ?? 0, channels: stage.sentChannels, dsdConvertedToPCM: false,
                              reason: "network renderer")
        let applied = AppliedFormat(sampleRate: stage.sentSampleRate, physicalBitDepth: stage.sentBitDepth ?? 0, physicalIsInteger: true,
                                    virtualChannels: stage.sentChannels, exclusive: false, bufferFrames: 0, physicalFormatKnown: false)
        var path = SignalPath(source: source, decoderName: decoderName, plan: plan, applied: applied, deviceName: stage.name,
                              deviceUID: "", deviceProfile: .networkRenderer(protocolName: stage.protocolName), volume: volume,
                              replayGainDB: replayGainDB, equalizer: equalizer, roomCorrection: roomCorrection)
        path.renderer = stage
        return path
    }

    /// The samples Vespertine produced are the file's: bit-perfect at the device, or the original bytes of a lossless or DSD file
    /// sent to a network renderer. The interface's brass styling follows this; the BIT-PERFECT claim itself is `isBitPerfect`.
    public var isUntouched: Bool {
        if convertedByServer { return false }
        if let renderer { return renderer.passesThrough && source.encoding != .lossy }
        return isBitPerfect
    }

    /// Song transitions in the signal path: what the next boundary does, and whether a crossfade is heard right now.
    public struct TransitionStage: Sendable, Hashable {
        public var style: TransitionStyle
        /// The boundary after this song, once known.
        public var next: TransitionDecision?
        /// A crossfade or a dip's fade is being heard (held a moment longer so the badge doesn't flicker). Only then are
        /// the samples changed; before and after, the song plays as it would with transitions off.
        public var audible = false
        /// "Transitions first": integer mode and Match 16-bit aren't used, DSD plays as PCM, and a song at another rate
        /// may be resampled to blend.
        public var transitionsFirst = false

        public init(style: TransitionStyle, next: TransitionDecision? = nil, audible: Bool = false, transitionsFirst: Bool = false) {
            self.style = style
            self.next = next
            self.audible = audible
            self.transitionsFirst = transitionsFirst
        }

        /// What "transitions first" changes, for the signal path; nil with bit-perfect first.
        public var policyNote: String? {
            transitionsFirst ? String(localized: "Transitions first: no integer or 16-bit output, DSD as PCM, the next song resampled if it must be to blend", comment: "Signal path, transitions row: what the “Transitions first” choice changes while transitions are on.") : nil
        }

        /// The badge while it's audible: CROSSFADE for a crossfade, MIXING for Smart Mix and Live Set.
        public var badge: String {
            style == .crossfade ? String(localized: "CROSSFADE", comment: "Status badge (short, uppercase): two songs are crossfading right now.")
                                : String(localized: "MIXING", comment: "Status badge (short, uppercase): Smart Mix or Live Set is blending two songs right now.")
        }
    }

    public var isResampling: Bool { plan.resamples }

    /// Why an equalizer wouldn't apply to this stream: it reaches the device untouched. nil: PCM Vespertine renders.
    public var equalizerBypass: EqualizerStatus.Bypass? {
        switch plan.mode {
        case .pcm: nil
        case .dop: .dopBypass
        case .bitstream: .bitstreamBypass
        }
    }

    /// Gain other than exactly unity is applied somewhere in software.
    public var modifiesSamples: Bool {
        if let rg = replayGainDB, rg != 0 { return true }
        if equalizer != nil { return true }
        if balance != 0 { return true }
        if speed != 1 { return true }
        if roomCorrection != nil, group?.stage != .integerDelay { return true }
        if case .digital(let db) = volume, db != 0 { return true }
        return false
    }

    /// Every channel of the source goes out unmixed: as many channels as it has, or a multichannel file placed channel for
    /// channel on a larger speaker setup (5.1 on an HDMI receiver's eight outputs, the two it has no channels for silent).
    /// A fold onto fewer speakers sets `foldedOnto`; an upmix makes channels the source doesn't have (BPV-007).
    var channelsUnmixed: Bool {
        if plan.channels == source.channels { return true }
        return source.channels > 2 && plan.channels > source.channels && !plan.upmix && foldedOnto == nil
    }

    // The carrier transports encoded words. Its width says nothing about the
    // number of speakers a local object renderer would have produced.
    private var verifiedCarrier: Bool {
        guard plan.mode == .bitstream, renderer == nil, group == nil, !convertedByServer,
              deviceProfile.canBeBitPerfect, foldedOnto == nil,
              applied.exclusive, applied.physicalFormatKnown, !modifiesSamples,
              !faderRamping, transition?.audible != true, concealedFrames == 0,
              plan.spatial == .off, !plan.upmix, applied.virtualChannels == plan.deviceChannels,
              abs(applied.sampleRate - plan.deviceSampleRate) < 0.5 else { return false }
        if let id = plan.encodedFormatID {
            // OutputSession.carries has checked the physical and virtual formats.
            guard applied.physicalBitDepth == 16 else { return false }
            if id == DolbyAC4.formatID {
                return plan.deviceChannels == 2 && source.ac4CarrierRate == plan.deviceSampleRate
                    && (source.sampleRate == plan.deviceSampleRate || source.sampleRate * 4 == plan.deviceSampleRate)
                    && (DolbyAC4.decoded(source.codec) || source.codec == DolbyAC4.codecName)
            }
            if BitstreamFormat.linkFormatIDs.contains(id) {
                guard let kind = BitstreamFormat(codec: source.codec) else { return false }
                return kind.linkFormatID == id && plan.deviceChannels == 2 && abs(kind.carrierRate(for: source.sampleRate) - plan.deviceSampleRate) < 0.5
            }
            let linkRate = BitstreamFormat.truehd.carrierRate(for: source.sampleRate)
            return BitstreamFormat.trueHDFormatIDs.contains(id) && BitstreamFormat(codec: source.codec) == .truehd
                && ((plan.deviceChannels == 2 && plan.deviceSampleRate == linkRate)
                    || (plan.deviceChannels == 8 && plan.deviceSampleRate == linkRate / 4))
        }
        guard let kind = BitstreamFormat(codec: source.codec), kind != .truehd else { return false }
        return plan.deviceChannels == 2 && applied.physicalIsInteger && applied.physicalBitDepth >= 16
            && abs(kind.carrierRate(for: source.sampleRate) - plan.deviceSampleRate) < 0.5
    }

    /// True only when every sample reaches the DAC unaltered.
    public var isBitPerfect: Bool {
        if renderer != nil || convertedByServer || source.codec.hasPrefix("Eclipsa Audio (IAMF)") { return false }
        if let group { return groupIsBitPerfect(group) }
        if plan.mode == .bitstream { return verifiedCarrier }
        guard transition?.audible != true, !faderRamping, foldedOnto == nil, deviceProfile.canBeBitPerfect, applied.physicalFormatKnown, applied.exclusive || !otherAppsPlaying, !modifiesSamples,
              plan.spatial == .off, concealedFrames == 0, channelsUnmixed, applied.virtualChannels >= source.channels
        else { return false }
        switch plan.mode {
        case .dop:
            return applied.exclusive && applied.physicalBitDepth >= 24 && abs(applied.sampleRate - plan.deviceSampleRate) < 0.5
        case .bitstream:
            return verifiedCarrier
        case .pcm:
            guard source.encoding == .pcm, !plan.dsdConvertedToPCM, !isResampling else { return false }
            guard abs(applied.sampleRate - source.sampleRate) < 0.5 else { return false }
            // The Float32 pipeline carries 24 significant bits exactly; wider sources are rounded, unless
            // integer mode sends 32-bit integers straight to the DAC.
            let bits = source.bitDepth ?? 32
            guard bits <= (applied.integerMode ? 32 : 24) else { return false }
            // Integer DACs need at least the source word length; float devices need full Float32.
            return applied.physicalIsInteger ? applied.physicalBitDepth >= bits : applied.physicalBitDepth >= 32
        }
    }

    /// A speaker group: bit-perfect only when the group says so (the DACs that play the song are untouched, nothing but timing
    /// is done to the samples) and nothing else changes them (a transition, the fader, damaged frames, Spatial Audio, another app).
    private func groupIsBitPerfect(_ group: GroupSignalPath) -> Bool {
        group.isBitPerfect && transition?.audible != true && !faderRamping && concealedFrames == 0 && plan.mode == .pcm
            && plan.spatial == .off && (applied.exclusive || !otherAppsPlaying) && !modifiesSamples
    }

    /// One-line state for badges and the menu bar (in the current language; English without a string table).
    public var statusLine: String {
        if convertedByServer, transition?.audible != true { return Self.convertedByServerBadge }
        if let renderer { return renderer.badge(source: source) }
        if let transition, transition.audible { return transition.badge }
        if let group {
            if isBitPerfect { return String(localized: "BIT-PERFECT", comment: "Status badge (short, uppercase).") }
            if concealedFrames > 0 { return damageBadge }
            if speed != 1 { return Self.speedBadge(speed) }
            if faderRamping || modifiesSamples, group.stage == .none { return String(localized: "DIGITAL GAIN", comment: "Status badge (short, uppercase).") }
            return group.badges.first { $0 != "BIT-PERFECT" && $0 != "SPEAKER GROUP" } ?? "SPEAKER GROUP"
        }
        if isBitPerfect {
            switch plan.mode {
            case .dop: return String(localized: "NATIVE DSD · DoP", comment: "Status badge (short, uppercase).")
            case .bitstream:
                let codec = (plan.encodedFormatID == DolbyAC4.formatID ? DolbyAC4.codecName : BitstreamFormat(codec: source.codec)?.name ?? source.codec).uppercased()
                return String(localized: "BITSTREAM · \(codec)", comment: "Status badge (short, uppercase), then the codec, e.g. DOLBY DIGITAL.")
            case .pcm: return String(localized: "BIT-PERFECT", comment: "Status badge (short, uppercase).")
            }
        }
        if concealedFrames > 0 { return damageBadge }
        if plan.spatial != .off {
            return plan.spatial == .headTracked ? String(localized: "SPATIAL · HEAD TRACKED", comment: "Status badge (short, uppercase).") : String(localized: "SPATIAL AUDIO", comment: "Status badge (short, uppercase).")
        }
        if let onto = heardFold { return foldNotice(onto: onto) }
        if isBluetoothCallMode { return String(localized: "BLUETOOTH · CALL MODE", comment: "Status badge (short, uppercase): a Bluetooth headset is in its hands-free call mode, so music plays at phone quality.") }
        // A bitstream's two channels are IEC 61937 frames that carry all of the source's: nothing is mixed down.
        if plan.mode == .pcm, plan.channels < heardChannels { return downmixNotice(from: heardLayoutName, channels: plan.channels) }
        if !deviceProfile.canBeBitPerfect && !isResampling && !plan.dsdConvertedToPCM {
            switch deviceProfile.kind {
            case .airPlay: return String(localized: "AIRPLAY", comment: "Status badge (short, uppercase).")
            case .speakers: return String(localized: "SPEAKER PROCESSING", comment: "Status badge (short, uppercase).")
            case .virtualDevice:
                return deviceProfile.tag == DeviceProfile.aggregateTag ? String(localized: "AGGREGATE DEVICE", comment: "Status badge (short, uppercase).")
                                                                       : String(localized: "VIRTUAL DEVICE", comment: "Status badge (short, uppercase).")
            case .speakerGroup: return resampledMembers.isEmpty ? "SPEAKER GROUP" : "SPEAKER GROUP · RESAMPLED"
            default: return String(localized: "BLUETOOTH · LOSSY", comment: "Status badge (short, uppercase).")
            }
        }
        if plan.dsdConvertedToPCM { return Self.convertedFromDSD }
        if isResampling { return String(localized: "RESAMPLED", comment: "Status badge (short, uppercase).") }
        if source.encoding == .lossy { return String(localized: "LOSSY SOURCE", comment: "Status badge (short, uppercase).") }
        if !applied.exclusive, otherAppsPlaying { return String(localized: "MIXED WITH OTHER APPS", comment: "Status badge (short, uppercase).") }
        if speed != 1 { return Self.speedBadge(speed) }
        if roomCorrection != nil { return String(localized: "ROOM CORRECTION", comment: "Status badge (short, uppercase).") }
        if equalizer != nil { return String(localized: "EQUALIZER", comment: "Status badge (short, uppercase).") }
        if modifiesSamples || faderRamping { return String(localized: "DIGITAL GAIN", comment: "Status badge (short, uppercase).") }
        if !applied.physicalFormatKnown { return String(localized: "FORMAT UNCONFIRMED", comment: "Status badge (short, uppercase).") }
        return String(localized: "CONVERTED", comment: "Status badge (short, uppercase).")
    }

    /// The badge while the playback speed is changed: "SPEED · 0.85×".
    static func speedBadge(_ speed: Double) -> String {
        let value = PlaybackSpeed.caption(speed)
        return String(localized: "SPEED · \(value)", comment: "Status badge (short, uppercase): the song plays faster or slower than recorded; %@ is e.g. 0.85×.")
    }

    /// The badge of a song its music server converted before sending.
    public static var convertedByServerBadge: String {
        String(localized: "CONVERTED BY THE SERVER", comment: "Status badge (short, uppercase): the music server sent a converted (transcoded) stream, not the file it lists, so the song is not called bit-perfect.")
    }

    /// The notice for DSD played as PCM. "DSD" stays untranslated.
    static var convertedFromDSD: String { String(localized: "Converted from DSD", comment: "Notice (badge, menu-bar line): the DSD music was converted to PCM for this output. DSD stays untranslated.") }

    /// The notice for channels mixed down: "Downmixed to stereo", or "5.1 → MONO" for the rare mono output.
    private func downmixNotice(from: String, channels: Int) -> String {
        channels == 2 ? String(localized: "Downmixed to stereo", comment: "Notice (badge, menu-bar line): a surround track's channels were mixed down to two.")
                      : "\(from) → \(ChannelLayouts.name(channels: channels).uppercased())"
    }

    /// The notice for a fold onto a speaker setup, as for a downmix: "5.1.2 → 7.1".
    private func foldNotice(onto: String) -> String {
        "\(heardLayoutName) → \(onto.uppercased())"
    }

    /// A source's channels mixed into fewer ("5.1" → "Stereo").
    public struct Downmix: Sendable, Hashable {
        public var from: String
        public var to: String
    }

    /// What was done to the music on the way that the listener is told about whatever the status badge shows
    /// (Spatial Audio, Bluetooth, a downmix): DSD converted to PCM, channels mixed down.
    public struct Conversion: Sendable, Hashable {
        public var dsdToPCM: Bool
        /// nil: every channel is heard on its own (Spatial Audio renders each one as a virtual speaker).
        public var downmix: Downmix?
    }

    /// What the signal path says about the source's channels on the way out.
    public enum ChannelHandling: Sendable, Equatable {
        /// Nothing to say: stereo or mono as it is, or a bitstream (its two channels are IEC 61937 bursts that carry every
        /// channel of the source for the receiver to decode; nothing is mixed down or routed).
        case none
        case spatial
        /// Mixed down to `channels`.
        case downmix(channels: Int)
        /// Every channel to its own output.
        case discrete
    }

    private var heardChannels: Int {
        channelMixHeard ? source.bedChannels ?? source.channels : source.channels
    }

    /// A fold set up for the renderer's height channels can have nothing to do while the bed plays.
    private var heardFold: String? {
        guard let foldedOnto, channelMixHeard, let labels = foldSourceLabels else { return foldedOnto }
        let outputs = ChannelLayouts.normalizedSurrounds(foldOutputLabels(plan.channels)).map(ChannelLayouts.canonical)
        let bed = Set(ChannelLayouts.normalizedSurrounds(labels).map(ChannelLayouts.canonical))
        return bed.isSubset(of: outputs) ? nil : foldedOnto
    }

    public var channelHandling: ChannelHandling {
        if plan.mode == .bitstream { return .none }
        if plan.spatial != .off { return .spatial }
        if plan.channels < heardChannels || (channelMixHeard && heardFold != nil) { return .downmix(channels: plan.channels) }
        return heardChannels > 2 ? .discrete : .none
    }

    /// What a downmix folds, and where, for its step in the signal path: the source's speakers that the output has none of
    /// (the LFE aside, which no sentence here claims either way). nil when the channels aren't mixed down.
    public var downmixDetail: String? {
        guard case .downmix(let channels) = channelHandling else { return nil }
        return Self.foldDetail(source: foldSourceLabels, outputs: foldOutputLabels(channels))
    }

    /// The downmix step's value: "7.1.4 → 7.1", by speakers where they're known.
    public var downmixValue: String? {
        guard case .downmix(let channels) = channelHandling else { return nil }
        let outputs = foldOutputLabels(channels)
        return "\(heardLayoutName) → \(ChannelLayouts.name(labels: outputs.count > 2 ? outputs : nil, channels: channels))"
    }

    /// The speakers of what is mixed down: the channel mix's own while it plays, else the file's (the standard order for
    /// its count when it names none).
    private var foldSourceLabels: [AudioChannelLabel]? {
        if channelMixHeard, let bed = source.bedChannels { return ChannelLayouts.standardLabels(channels: bed) }
        return ChannelLayouts.speakerLabels(source.channelLabels) ?? ChannelLayouts.standardLabels(channels: source.channels)
    }

    /// The speakers it is mixed down to: a speaker setup's, else the standard layout of the output's channel count.
    private func foldOutputLabels(_ channels: Int) -> [AudioChannelLabel] {
        if let set = plan.destinationLabels ?? plan.routeLabels, set.count == channels { return set }
        switch channels {
        case 1: return [kAudioChannelLabel_Mono]
        case 2: return [kAudioChannelLabel_Left, kAudioChannelLabel_Right]
        default: return ChannelLayouts.standardLabels(channels: channels) ?? []
        }
    }

    /// Whole sentences, so each language can order them its own way; one that is true of any fold where none of the others fits.
    static func foldDetail(source: [AudioChannelLabel]?, outputs: [AudioChannelLabel]) -> String {
        let general = String(localized: "Channels without a speaker of their own folded into the nearest ones",
                             comment: "Signal path, Downmix step: what the downmix does, when no more exact description fits.")
        if outputs.count == 1 {
            return String(localized: "Every channel mixed into one", comment: "Signal path, Downmix step: a multichannel track mixed down to mono.")
        }
        guard let source, !outputs.isEmpty else { return general }
        let have = Set(ChannelLayouts.normalizedSurrounds(outputs).map(ChannelLayouts.canonical))
        let missing = Set(ChannelLayouts.normalizedSurrounds(source).map(ChannelLayouts.canonical))
            .subtracting(have).subtracting(ChannelLayouts.lfeLabels)
        let surrounds: Set<AudioChannelLabel> = [kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround,
                                                 kAudioChannelLabel_LeftSurroundDirect, kAudioChannelLabel_RightSurroundDirect,
                                                 kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_RearSurroundRight,
                                                 kAudioChannelLabel_CenterSurround]
        let back: Set<AudioChannelLabel> = [kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_RearSurroundRight,
                                            kAudioChannelLabel_CenterSurround]
        let heights = missing.intersection(ChannelLayouts.heightLabels), folded = missing.intersection(surrounds)
        let center = missing.contains(kAudioChannelLabel_Center)
        guard missing.subtracting(heights).subtracting(folded).subtracting([kAudioChannelLabel_Center]).isEmpty, !missing.isEmpty
        else { return general }
        if have == [kAudioChannelLabel_Left, kAudioChannelLabel_Right] {
            guard center, !folded.isEmpty else { return general }
            return heights.isEmpty
                ? String(localized: "Center and surrounds folded into left and right", comment: "Signal path, Downmix step: 5.1 or 7.1 mixed down to stereo.")
                : String(localized: "Center, surrounds and height channels folded into left and right", comment: "Signal path, Downmix step: 7.1.4 or the like mixed down to stereo.")
        }
        // Onto surround speakers: the heights into the speakers at ear level, the back pair into the surround pair.
        let sides = have.isSuperset(of: [kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround])
        guard !center, folded.isSubset(of: back), folded.isEmpty || sides else { return general }
        switch (heights.isEmpty, folded.isEmpty) {
        case (false, true):
            return String(localized: "Height channels folded into the ear-level speakers", comment: "Signal path, Downmix step: 7.1.4 onto 7.1, 5.1.2 onto 5.1 and the like.")
        case (true, false):
            return String(localized: "Back surrounds folded into the surrounds", comment: "Signal path, Downmix step: 7.1 onto 5.1.")
        case (false, false):
            return String(localized: "Height channels and back surrounds folded into the ear-level speakers", comment: "Signal path, Downmix step: 7.1.4 onto 5.1.")
        case (true, true):
            return general
        }
    }

    /// The channels heard now, by layout ("7.1.4"): the channel mix's own while it plays (carried on the render's speakers).
    public var heardLayoutName: String {
        if channelMixHeard, let bed = source.bedChannels { return ChannelLayouts.name(channels: bed) }
        return ChannelLayouts.name(labels: source.channelLabels, channels: source.channels)
    }

    /// The decoder's line as shown: the decoders' and formats' own names as they are ("OpenJOC", "E-AC-3 JOC"), and what
    /// a local object render does in the listener's language ("7.1.4 object render"), as the channel mix's line says
    /// "Channel mix" in it.
    public var decoderLine: String { Self.decoderLine(decoderName) }

    static func decoderLine(_ name: String) -> String {
        let suffix = " object render"
        var parts = name.components(separatedBy: " · ")
        guard let last = parts.last, last.hasSuffix(suffix), last.count > suffix.count else { return name }
        let layout = String(last.dropLast(suffix.count))
        parts[parts.count - 1] = String(localized: "\(layout) object render",
                                        comment: "The decoder, in the signal path, after its name and format: the Dolby Atmos objects are rendered by Vespertine to this speaker layout (e.g. 7.1.4).")
        return parts.joined(separator: " · ")
    }

    /// The decoder's line while the channel mix of a local object render plays: what decodes it, its layout, and the
    /// control's name for it ("FFmpeg E-AC-3 · 5.1 · Channel mix").
    var channelMixDecoderName: String {
        let decoder = source.codec == "Dolby Atmos (TrueHD)" ? "FFmpeg TrueHD" : "FFmpeg E-AC-3"
        let layout = source.bedChannels.map { (channels: Int) -> [String] in [ChannelLayouts.name(channels: channels)] } ?? []
        return ([decoder] + layout + [String(localized: "Channel mix")]).joined(separator: " · ")
    }

    /// nil: neither happened.
    public var conversion: Conversion? {
        let from = heardLayoutName
        let downmix = heardFold.map { Downmix(from: from, to: $0) }
            ?? (plan.mode == .pcm && plan.spatial == .off && plan.channels < heardChannels
                ? Downmix(from: from, to: ChannelLayouts.name(channels: plan.channels)) : nil)
        guard plan.dsdConvertedToPCM || downmix != nil else { return nil }
        return Conversion(dsdToPCM: plan.dsdConvertedToPCM, downmix: downmix)
    }

    /// How long peaks above full scale were turned down so far ("12 ms"), for the decoder's step; nil when none were.
    public var limitedPeaks: String? {
        guard limitedFrames > 0, source.sampleRate > 0 else { return nil }
        let ms = max(1, Int((Double(limitedFrames) / source.sampleRate * 1000).rounded()))
        return Duration.milliseconds(ms).formatted(.units(allowed: [.milliseconds], width: .abbreviated))
    }

    /// The parts of `conversion` that `statusLine` doesn't already say, as short notices ("Converted from DSD", "Downmixed to stereo").
    public var conversionBadges: [String] {
        guard let conversion else { return [] }
        var badges: [String] = []
        if conversion.dsdToPCM, statusLine != Self.convertedFromDSD { badges.append(Self.convertedFromDSD) }
        // The status line says a downmix itself, unless damaged frames take its place.
        if let mix = conversion.downmix, concealedFrames > 0 {
            badges.append(heardFold.map(foldNotice(onto:)) ?? downmixNotice(from: mix.from, channels: plan.channels))
        }
        return badges
    }

    /// What "Match 16-bit sources" did, from the format the device reports, not the one asked for. nil: it didn't apply.
    public var sixteenBitNote: String? {
        guard let match = plan.sixteenBit else { return nil }
        let rate = SampleRate.format(applied.sampleRate)
        let depth = applied.physicalBitDepth
        switch match {
        case .requested where depth == 16 && applied.physicalIsInteger:
            return String(localized: "16-bit source sent as 16-bit at \(rate) kHz")
        case .requested:
            return String(localized: "Asked for 16-bit at \(rate) kHz; the device stayed at \(depth)-bit (same samples, zero-padded)")
        case .noMode:
            return String(localized: "No 16-bit mode at \(rate) kHz; sent as \(depth)-bit (same samples, zero-padded)")
        }
    }

    /// "24/192" as shown on the device chip (what the DAC receives).
    public var deviceFormatShort: String {
        "\(applied.physicalBitDepth)/\(SampleRate.format(applied.sampleRate))"
    }

    /// The speaker setup (its name, "7.1", "Quad") the file is folded onto: it has as many or fewer speakers than the file has
    /// channels, and some channels have no speaker of their own, so they are mixed into the nearest ones. nil: not folded.
    public var foldedOnto: String? = nil
}
