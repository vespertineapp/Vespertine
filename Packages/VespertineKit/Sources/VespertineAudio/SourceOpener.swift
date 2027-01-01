//
// Vespertine: opens any supported file as a PCM decoder suited to an output plan.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import Foundation
import SFBAudioEngine

/// A playable file (or a region of one, for CUE sheets).
public struct PlayableItem: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let url: URL
    public let trackID: Int64?
    /// Explicit IAMF mix presentation from SourceInspector.iamfPresentations.
    public let iamfMixID: Int?
    /// Region in source frames (CUE tracks). nil = whole file.
    public let regionStartFrame: Int64?
    public let regionFrameLength: Int64?
    /// ReplayGain adjustment the app decided on (dB), nil = none. Kept within `replayGainRange`.
    public let replayGainDB: Double?
    /// A damaged tag can claim +60 dB with a peak small enough to allow it, which plays as full-scale noise. No real
    /// album needs more than about +15 dB, and a cut past −30 dB is a bad tag too.
    public static let replayGainRange: ClosedRange<Double> = -30...15
    /// Identifies a local copy of a network file (see the engine's urlResolver); nil = always open `url`.
    public let cacheKey: String?
    /// SACD images: the area to play (stereo when nil). The region is then in DSD samples of that area's time code.
    public let sacdArea: SACDArea?
    /// DVD-Video discs: the LPCM run (a VOB's audio) to play. The region is then in sample frames of that run.
    public let dvd: DVDStreamRef?
    /// Album, track number and genre, for deciding how it joins its neighbours while transitions are on; nil = unknown.
    public let context: TransitionContext?
    /// Matroska, WebM and other containers with several audio streams: the stream (its index in the file) to play; nil = the best one.
    public let audioStream: Int?

    public init(id: UUID = UUID(), url: URL, trackID: Int64? = nil, regionStartFrame: Int64? = nil,
                regionFrameLength: Int64? = nil, replayGainDB: Double? = nil, cacheKey: String? = nil, sacdArea: SACDArea? = nil,
                dvd: DVDStreamRef? = nil, context: TransitionContext? = nil, audioStream: Int? = nil, iamfMixID: Int? = nil) {
        self.iamfMixID = iamfMixID
        self.audioStream = audioStream
        self.cacheKey = cacheKey
        self.context = context
        self.sacdArea = sacdArea
        self.dvd = dvd
        self.id = id
        self.url = url
        self.trackID = trackID
        self.regionStartFrame = regionStartFrame
        self.regionFrameLength = regionFrameLength
        self.replayGainDB = replayGainDB.flatMap { $0.isFinite ? min(max($0, Self.replayGainRange.lowerBound), Self.replayGainRange.upperBound) : nil }
    }
}

public enum SourceOpenerError: Error, LocalizedError {
    case unsupported(URL)
    /// A format Vespertine has no decoder for, named.
    case undecodable(UndecodedFormat, URL)
    case invalidRegion(URL, start: Int64, length: Int64?, available: Int64)
    public var errorDescription: String? {
        switch self {
        case .unsupported(let url): String(localized: "Unsupported file: \(url.lastPathComponent)")
        case .undecodable(let format, let url): format.failure(at: url)
        case .invalidRegion(let url, let start, let length?, let available):
            String(localized: "CUE track is outside \(url.lastPathComponent): start \(start), length \(length), file length \(available) frames",
                   comment: "Positions and lengths in audio frames.")
        case .invalidRegion(let url, let start, nil, let available):
            String(localized: "CUE track is outside \(url.lastPathComponent): start \(start), length unknown, file length \(available) frames",
                   comment: "Positions and lengths in audio frames.")
        }
    }
}

/// Opened source before a plan is known.
final class ProbedSource: @unchecked Sendable {
    let url: URL
    /// Native decoders hold file descriptors too: retain the disk reservation until they release them,
    /// including a fully decoded source still alive while the engine opens the next track.
    private let cacheLease: NetworkPlaybackCache.Entry?
    let format: SourceFormat
    let decoderName: String
    fileprivate let pcm: PCMDecoding?
    fileprivate let dsd: DSDDecoding?
    /// An SACD image's area, opened per track by `SourceOpener.decoder`.
    let sacd: SACDImage.Area?
    let dstDSDIFF: DSTDSDIFFInfo?
    /// A WavPack file's DSD, opened again per decoder by `SourceOpener.decoder`.
    let wavPackDSD: Bool
    let ac4Carrier: AC4CarrierDecoder?
    private let trueHDRequested: Bool
    private let carrierRates: Set<Double>
    func matchesScene(_ layout: ImmersiveLayout, estimateIMS: Bool, ac4Rates: [Double] = [], renderTrueHDObjects: Bool = true,
                      iamfOutput: IAMFOutput? = nil, iamfMixID: Int? = nil, decodeDolbyE: Bool = false) -> Bool {
        if let fallback = format.ambisonicDefaultChannels {
            return format.channels == (HorizontalAmbisonics(iamfOutput)?.roles.count ?? fallback)
        }
        if let iamf = pcm as? IAMFDecoder { return iamf.output == iamfOutput && iamf.matches(mixID: iamfMixID) }
        if format.codec == "Dolby E", !decodeDolbyE { return false }
        if format.codec == "Dolby Atmos (TrueHD)", trueHDRequested != renderTrueHDObjects { return false }
        // Keep failed preflights and carrier-only probes tied to the original link choices too.
        if pcm is AC4Decoder || ac4Carrier != nil, carrierRates != Set(ac4Rates) { return false }
        if let joc = pcm as? JOCDecoder { return joc.sceneLayout == layout }
        guard let decoder = pcm as? AC4Decoder else { return true }
        if decoder.ims != 0 && decoder.estimateIMS != estimateIMS { return false }
        return (!decoder.rendersObjects && decoder.ims != 3) || decoder.sceneLayout == layout
    }
    /// Reopen a cached copy with the same speaker render as the streaming copy.
    var iamfOutput: IAMFOutput? {
        if format.ambisonicDefaultChannels != nil {
            return [.surround51, .surround71].first { (output: IAMFOutput) in output.roles.count == format.channels }
        }
        return (pcm as? IAMFDecoder)?.output
    }
    var systemAtmos: Bool { format.canUseSystemAtmos }
    /// The TrueHD object render this source plays through, if it is one.
    var trueHDObjects: TrueHDObjectDecoder? { pcm as? TrueHDObjectDecoder }
    fileprivate var selectedStream: Int? { (pcm as? FFmpegDecoder)?.stream ?? (pcm as? JOCDecoder)?.stream ?? (pcm as? TrueHDObjectDecoder)?.stream }

    // Owned by the engine's decoder thread. Preflight only on a requested receiver route,
    // before opening the device. The original PCM decoder is still at the start on failure.
    fileprivate var dtsCore: DTSCoreCarrierDecoder?
    func canBitstream(_ item: PlayableItem) -> Bool {
        guard SourceInspector.canBitstream(url, codec: format.codec), !item.hasExplicitAC4Presentation else { return false }
        guard format.codec == "DTS", !(pcm is DTSDecoder) else { return true }
        guard pcm is FFmpegDecoder, item.regionStartFrame == nil, item.regionFrameLength == nil else { return false }
        if dtsCore == nil {
            dtsCore = try? DTSCoreCarrierDecoder(url: url, stream: selectedStream, rate: format.sampleRate)
        }
        return dtsCore != nil
    }

    fileprivate init(url: URL, format: SourceFormat, decoderName: String, pcm: PCMDecoding?, dsd: DSDDecoding?, sacd: SACDImage.Area? = nil, dstDSDIFF: DSTDSDIFFInfo? = nil,
                     wavPackDSD: Bool = false, ac4Carrier: AC4CarrierDecoder? = nil, ac4Rates: [Double] = [], trueHDRequested: Bool = true) {
        self.trueHDRequested = trueHDRequested
        carrierRates = Set(ac4Rates)
        self.ac4Carrier = ac4Carrier
        self.url = url
        cacheLease = NetworkPlaybackCache.lookup(url)
        var format = format
        if format.channelLabels == nil {
            let layout = pcm?.processingFormat.channelLayout ?? dsd?.processingFormat.channelLayout
                ?? sacd.flatMap { $0.channels > 2 ? ChannelLayouts.layout(channels: $0.channels) : nil }
                ?? dstDSDIFF.flatMap { $0.channels > 2 ? ChannelLayouts.layout(channels: $0.channels) : nil }
            format.channelLabels = ChannelLayouts.speakerLabels(layout)
        }
        if pcm is JOCDecoder {
            format.systemAtmosAllowed = !FFmpegDecoder.extensions.contains(url.pathExtension.lowercased()) && DolbyAtmos.hasObjects(url)
        }
        if let ac4 = pcm as? AC4Decoder, ac4.ims == 3 { format.estimatedIMS = true }
        self.format = format
        self.decoderName = decoderName
        self.pcm = pcm
        self.dsd = dsd
        self.sacd = sacd
        self.dstDSDIFF = dstDSDIFF
        self.wavPackDSD = wavPackDSD
    }

    /// The decoder hands over the file's integer samples exactly, so an integer output can take them unchanged:
    /// not a float file, and no wider than a Float32 decoder carries (24 bits).
    var exactAsIntegers: Bool {
        guard let pcm, !(pcm is IAMFDecoder) else { return false }
        if let source = (pcm as? GuardedDecoder)?.sourceFormat.streamDescription.pointee,
           source.mFormatID == kAudioFormatLinearPCM, source.mFormatFlags & kAudioFormatFlagIsFloat != 0 { return false }
        let decoded = pcm.processingFormat.streamDescription.pointee
        return decoded.mFormatFlags & kAudioFormatFlagIsFloat == 0 || decoded.mBitsPerChannel > 32 || (format.bitDepth ?? 32) <= 24
    }
}

private let mpegOpenLock = NSLock()

enum SourceOpener {
    /// DSDIFF's CHNL order is authoritative, including discrete/unknown channel IDs.
    private static func dsdiffLabels(_ ids: [String]) -> [AudioChannelLabel] {
        let known: [String: AudioChannelLabel] = ["SLFT": kAudioChannelLabel_Left, "MLFT": kAudioChannelLabel_Left,
            "SRGT": kAudioChannelLabel_Right, "MRGT": kAudioChannelLabel_Right, "C   ": kAudioChannelLabel_Center,
            "LFE ": kAudioChannelLabel_LFEScreen, "LS  ": kAudioChannelLabel_LeftSurround, "RS  ": kAudioChannelLabel_RightSurround]
        return ids.enumerated().map { known[$0.element] ?? (kAudioChannelLabel_Discrete_0 + UInt32($0.offset)) }
    }

    /// The speakers of a DSF file's channel type (DSF specification 1.01, format chunk): nil for mono and stereo.
    static func dsfLabels(_ url: URL) -> [AudioChannelLabel]? {
        guard let file = try? PlaybackFile(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 52), head.count == 52,
              String(decoding: head[0..<4], as: UTF8.self) == "DSD ", String(decoding: head[28..<32], as: UTF8.self) == "fmt " else { return nil }
        let type = head[48..<52].reversed().reduce(0) { $0 << 8 | Int($1) }
        let (L, R, C, LFE, Ls, Rs) = (kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center,
                                      kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround)
        switch type {
        case 3: return [L, R, C]
        case 4: return [L, R, Ls, Rs]
        case 5: return [L, R, C, LFE]
        case 6: return [L, R, C, Ls, Rs]
        case 7: return [L, R, C, LFE, Ls, Rs]
        default: return nil
        }
    }

    /// The layout a WavPack DSD file's speaker mask names (WAVE order); the standard layout for its channel count otherwise.
    private static func wavPackLayout(_ source: WavPackDSDSource) -> AVAudioChannelLayout? {
        guard source.channelCount > 2 else { return nil }
        if source.channelMask != 0, source.channelMask.nonzeroBitCount == source.channelCount {
            var bitmap = AudioChannelLayout()
            bitmap.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelBitmap
            bitmap.mChannelBitmap = AudioChannelBitmap(rawValue: source.channelMask)
            let labels = AVAudioChannelLayout(layout: &bitmap).channelLabels
            if labels.count == source.channelCount, let named = ChannelLayouts.layout(labels: labels) { return named }
        }
        return ChannelLayouts.layout(channels: source.channelCount)
    }

    static var supportedExtensions: Set<String> {
        AudioDecoder.supportedPathExtensions.union(DSDDecoder.supportedPathExtensions).union(dolbyExtensions)
            .union(FFmpegDecoder.extensions).union(FFmpegDecoder.fallbackExtensions).union(sacdExtensions).union(dvdFolderExtensions).union(undecodableExtensions).union(["amb", "bw64", "bwf", "rf64"])
    }

    /// Disc images: SACD, or DVD-Video (read in place).
    static let sacdExtensions: Set<String> = ["iso"]
    /// A VIDEO_TS folder is listed by its VIDEO_TS.IFO.
    static let dvdFolderExtensions: Set<String> = ["ifo"]

    /// Dolby Digital / Dolby Digital Plus elementary streams. macOS decodes them (licensed); the MP3
    /// decoder would otherwise claim `.ac3` by its extension.
    static let dolbyExtensions: Set<String> = ["ac3", "ec3", "eac3"]

    /// Streams identified by a sync word, including unsupported presentations listed by name.
    static let undecodableExtensions: Set<String> = ["ac4", "mhas", "iamf"]

    /// `area` picks an SACD image's area (stereo when nil), `dvd` a DVD-Video's LPCM run (its first track's when
    /// nil), `audioStream` a Matroska or WebM file's audio stream (the best one when nil); other files ignore them.
    static func probe(_ url: URL, area: SACDArea? = nil, dvd: DVDStreamRef? = nil, audioStream: Int? = nil, ac4Rates: [Double] = [],
                      estimateIMS: Bool = false, renderDolbyObjects: Bool = true, renderTrueHDObjects: Bool = true, sceneLayout: ImmersiveLayout = .surround714,
                      iamfOutput: IAMFOutput? = nil, iamfMixID: Int? = nil, decodeDolbyE: Bool = false) throws -> ProbedSource {
        let ext = url.pathExtension.lowercased()
        if SourceInspector.isIAMF(url) {
            let decoder = try IAMFDecoder(url, output: iamfOutput, mixID: iamfMixID)
            return ProbedSource(url: url, format: decoder.format, decoderName: decoder.name, pcm: decoder, dsd: nil)
        }
        let waveFile = ["wav", "wave", "bwf", "amb", "bw64", "rf64"].contains(ext)
        if waveFile {
            if let decoder = try SpatialWaveDecoder.probe(url, ring: HorizontalAmbisonics(iamfOutput)) {
                let pcm = decoder.processingFormat
                let codec = decoder.directSpeakers ? "ADM DirectSpeakers" : "Ambisonics B-Format"
                let name = decoder.directSpeakers ? "PCM · ADM DirectSpeakers (CHNA)" : "FuMa · first-order speaker render"
                var format = SourceFormat(encoding: .pcm, codec: codec, sampleRate: pcm.sampleRate,
                                          bitDepth: decoder.bitDepth, channels: Int(pcm.channelCount))
                if !decoder.directSpeakers {
                    format.ambisonicDefaultChannels = decoder.defaultChannels
                    format.channelLabels = pcm.channelLayout?.channelLabels
                }
                return ProbedSource(url: url, format: format, decoderName: name, pcm: decoder, dsd: nil)
            }
            if ext == "amb" { throw SourceOpenerError.unsupported(url) }
        }
        if dvd != nil || dvdFolderExtensions.contains(ext) || (sacdExtensions.contains(ext) && !SACDImage.isSACD(url) && DVDVideoDisc.isDVDVideo(url)) {
            if let dvd, dvd.isAudioTitle {
                return try dvdAudio(try DVDVideoVolume.open(url), ref: dvd)
            }
            // An image opened outside the library may have only DVD-Audio titles.
            if dvd == nil, ext == "iso" || DVDVideoVolume.audioSet(url) != nil, let volume = try? DVDVideoVolume.open(url), volume.hasDVDAudio {
                for ref in volume.audioTitles() {
                    if let title = try? dvdAudio(volume, ref: ref) { return title }
                }
            }
            // DVD-Video LPCM: a run of one VOB's audio, decoded here (tracks are regions of it).
            guard dvd != nil || ext != "ifo" || DVDVideoVolume.isFolderEntry(url) else { throw SourceOpenerError.unsupported(url) }
            let ref = try dvd ?? (DVDVideoDisc.read(url).tracks.first?.ref).orThrow(SourceOpenerError.unsupported(url))
            let decoder = try DVDLPCMDecoder(url: url, ref: ref)
            let f = decoder.run.format
            let format = SourceFormat(encoding: .pcm, codec: "LPCM", sampleRate: Double(f.sampleRate), bitDepth: f.bits, channels: f.channels)
            return ProbedSource(url: url, format: format, decoderName: String(localized: "DVD-Video LPCM", comment: "The decoder, in the signal path."),
                                pcm: decoder, dsd: nil)
        }
        if sacdExtensions.contains(ext) {
            // An SACD image: one area's DSD (plain or DST-compressed), as DoP or converted to PCM like DSDIFF.
            let image = try SACDImage.read(url)
            guard let chosen = area.map(image.area) ?? image.area(.stereo) ?? image.areas.first else { throw SACDError.noArea }
            let format = SourceFormat(encoding: .dsd, codec: "SACD", sampleRate: chosen.sampleRate, bitDepth: 1, channels: chosen.channels)
            let name = chosen.isDST ? String(localized: "SACD image · DST (lossless) decoded to DSD", comment: "The decoder, in the signal path.")
                                    : String(localized: "SACD image", comment: "The decoder, in the signal path.")
            return ProbedSource(url: url, format: format, decoderName: name, pcm: nil, dsd: nil, sacd: chosen)
        }
        if ["dff", "dsdiff"].contains(ext), let info = try DSTDSDIFFInfo.read(url) {
            let format = SourceFormat(encoding: .dsd, codec: "DSDIFF", sampleRate: Double(info.rate), bitDepth: 1, channels: info.channels, channelLabels: dsdiffLabels(info.channelIDs))
            return ProbedSource(url: url, format: format, decoderName: "DSDIFF · DST", pcm: nil, dsd: nil, dstDSDIFF: info)
        }
        if !waveFile, let special = UndecodedFormat.undecodable(at: url) {
            guard special == .ac4 else { throw SourceOpenerError.undecodable(special, url) }
            // A presentation picked as a version (`AC4Presentations`); none plays the first that decodes.
            let picked = AC4Presentations.presentation(forStream: audioStream)
            let decoder = AC4Decoder(url: url, estimateIMS: estimateIMS, sceneLayout: sceneLayout, presentation: picked)
            // A receiver gets the whole stream and plays the presentation it prefers, so a picked one is decoded here.
            let carrier = picked == nil ? AC4CarrierDecoder(url: url, rates: ac4Rates) : nil
            do { try decoder.open() } catch is CancellationError { throw CancellationError() } catch {
                guard let carrier else { throw error }
                var format = DolbyAC4.format(of: url) ?? SourceFormat(encoding: .lossy, codec: DolbyAC4.codecName,
                    sampleRate: carrier.baseRate, bitDepth: nil, channels: 0)
                format.sampleRate = carrier.baseRate
                format.ac4CarrierRate = carrier.processingFormat.sampleRate
                return ProbedSource(url: url, format: format, decoderName: DolbyAC4.codecName, pcm: nil, dsd: nil, ac4Carrier: carrier, ac4Rates: ac4Rates)
            }
            let f = decoder.processingFormat
            let codec = decoder.codec
            var format = SourceFormat(encoding: .lossy, codec: codec,
                                      sampleRate: f.sampleRate, bitDepth: nil, channels: Int(f.channelCount))
            format.ac4CodecParameter = DolbyAC4.codecParameter(at: url)
            format.ac4CarrierRate = carrier?.processingFormat.sampleRate
            return ProbedSource(url: url, format: format,
                                decoderName: decoder.decoderName,
                                pcm: decoder, dsd: nil, ac4Carrier: carrier, ac4Rates: ac4Rates)
        }
        if ext == "wv", let source = try WavPackDSDSource(url: url) {
            // DSD stored in WavPack: libwavpack hands over the bitstream, which goes out as DoP or converts like DSDIFF.
            let layout = wavPackLayout(source)
            let format = SourceFormat(encoding: .dsd, codec: "WavPack", sampleRate: source.dsdRate, bitDepth: 1, channels: source.channelCount,
                                      channelLabels: ChannelLayouts.speakerLabels(layout))
            return ProbedSource(url: url, format: format, decoderName: "WavPack · DSD", pcm: nil, dsd: nil, wavPackDSD: true)
        }
        if FFmpegDecoder.dsdExtensions.contains(ext) {
            // DSD at any rate (DSF and DSDIFF): converted to PCM by FFmpeg, or sent as DoP from the raw stream.
            let decoder = FFmpegDecoder(url: url)
            try decoder.open()
            guard decoder.isDSD else { throw SourceOpenerError.unsupported(url) }
            // The speakers as the file's header names them. FFmpeg's readers call DSF channel type 5 (L R C LFE)
            // 4.0 (L R C Cs) and know DSDIFF's CHNL only for stereo, 5.0 and 5.1 (a 3.1 became quad).
            let labels = ext == "dsf" ? dsfLabels(url) : DSDIFFChannels.ids(url).map(dsdiffLabels)
            if let labels, labels.count == Int(decoder.processingFormat.channelCount), labels.count > 2,
               let layout = ChannelLayouts.layout(labels: labels) {
                decoder.relabel(layout)
            }
            let format = SourceFormat(encoding: .dsd, codec: ext == "dsf" ? "DSF" : "DSDIFF", sampleRate: decoder.dsdRate,
                                      bitDepth: 1, channels: Int(decoder.processingFormat.channelCount))
            return ProbedSource(url: url, format: format, decoderName: "DSD (FFmpeg)", pcm: decoder, dsd: nil)
        }
        if DSDDecoder.handlesPaths(withExtension: ext) {
            let decoder = try DSDDecoder(url: url)
            try decoder.open()
            let asbd = decoder.processingFormat.streamDescription.pointee
            let format = SourceFormat(encoding: .dsd, codec: ext == "dff" ? "DSDIFF" : "DSF",
                                      sampleRate: asbd.mSampleRate, bitDepth: 1,
                                      channels: Int(asbd.mChannelsPerFrame))
            return ProbedSource(url: url, format: format, decoderName: String(localized: "Native DSD reader", comment: "The decoder, in the signal path."), pcm: nil, dsd: decoder)
        }
        // An object renderer that fails to open leaves the song to the channel decoder, unless the reads were given up (a seek
        // or skip replaced this one): then nothing opens, as the engine keeps what it opened for the next seek.
        func renderer<Decoder>(_ open: () throws -> Decoder) throws -> Decoder? {
            do {
                return try open()
            } catch {
                if error is CancellationError || NetworkPlaybackCache.readsCancelled { throw CancellationError() }
                return nil
            }
        }
        func objectRender() throws -> ProbedSource? {
            guard renderDolbyObjects, NetworkPlaybackCache.lookup(url)?.isComplete != false,
                  let decoder = try renderer({ () throws -> JOCDecoder in
                      let source = try BitstreamDecoder.frameSource(url: url, stream: audioStream)
                      let decoder = JOCDecoder(url: url, source: source, stream: audioStream, sceneLayout: sceneLayout)
                      try decoder.open()
                      return decoder
                  }) else { return nil }
            var format = SourceFormat(encoding: .lossy, codec: DolbyAtmos.codecName, sampleRate: 48_000, bitDepth: nil, channels: sceneLayout.roles.count)
            format.bedChannels = decoder.bedChannels
            return ProbedSource(url: url, format: format, decoderName: "OpenJOC · E-AC-3 JOC · \(sceneLayout.rawValue) object render", pcm: decoder, dsd: nil)
        }
        if ["ec3", "eac3"].contains(ext) || (DolbyAC4.containerExtensions.contains(ext)
            && MP4.audioDescription(url, configuration: false)?.entry == "ec-3"),
           let objects = try objectRender() { return objects }
        // Ambisonics only where the CAF declares ACN order and normalization, never by channel count.
        let ambisonics = ext == "caf" ? AmbisonicCAF.declared(url) : nil
        func soundField(_ decoder: PCMDecoding, _ declared: AmbisonicCAF.Declared) throws -> ProbedSource {
            guard declared.order <= AmbisonicDecoder.maxOrder else { throw SourceOpenerError.unsupported(url) }
            let field = try AmbisonicDecoder(decoder, declared: declared, ring: HorizontalAmbisonics(iamfOutput))
            var format = SourceFormat(encoding: .pcm, codec: "Ambisonics (ACN/\(declared.n3d ? "N3D" : "SN3D"))",
                                      sampleRate: field.processingFormat.sampleRate, bitDepth: nil,
                                      channels: Int(field.processingFormat.channelCount))
            format.ambisonicDefaultChannels = 12
            format.channelLabels = field.processingFormat.channelLayout?.channelLabels
            return ProbedSource(url: url, format: format, decoderName: "Ambisonics order \(declared.order)",
                                pcm: field, dsd: nil)
        }
        func openFFmpeg() throws -> ProbedSource {
            let decoder = FFmpegDecoder(url: url, stream: audioStream)
            try decoder.open()
            let d = decoder.describe
            // The fallback decoder can open lossless streams in CAF, MP4, Ogg and other containers.
            // Its float samples can reveal a carrier but cannot feed the integer DTS-CD reader.
            if d.lossless, (2...32).contains(d.channels), !d.codec.hasPrefix("DTS"),
               !d.codec.contains("TrueHD"), !d.codec.hasPrefix("MLP") {
                try PCMCarrier.requirePCM(url, stream: audioStream, decoder: GuardedDecoder(decoder))
                if decoder.position != 0 {
                    try decoder.close()
                    try decoder.open()
                }
            }
            // Short CAF files can reach this fallback. Their axes must never become speaker feeds.
            if let ambisonics { return try soundField(decoder, ambisonics) }
            let format = SourceFormat(encoding: d.lossless ? .pcm : .lossy, codec: d.codec, sampleRate: d.sampleRate,
                                      bitDepth: d.bits, channels: d.channels)
            if d.codec == "Dolby Digital Plus", !["ec3", "eac3"].contains(ext),
               let objects = try objectRender() { return objects }
            if renderDolbyObjects, renderTrueHDObjects, d.codec == "Dolby Atmos (TrueHD)", d.sampleRate == 48_000,
               NetworkPlaybackCache.lookup(url)?.isComplete != false,
               let objects = try renderer({ () throws -> TrueHDObjectDecoder in
                   let objects = try TrueHDObjectDecoder(url: url, stream: audioStream)
                   try objects.open()
                   return objects
               }) {
                var rendered = SourceFormat(encoding: .pcm, codec: d.codec, sampleRate: d.sampleRate, bitDepth: nil,
                                            channels: Int(objects.processingFormat.channelCount))
                rendered.bedChannels = d.channels
                return ProbedSource(url: url, format: rendered, decoderName: "oadec · TrueHD · 7.1.4 object render", pcm: objects, dsd: nil)
            }
            // FFmpeg decodes the channel bed of Atmos-in-TrueHD and DTS:X; say so rather than imply the objects.
            let name: String = switch d.codec {
            case "Dolby Atmos (TrueHD)":
                String(localized: "FFmpeg TrueHD · \(ChannelLayouts.name(channels: d.channels)) bed, objects not rendered",
                       comment: "The decoder, in the signal path: it plays the channel bed (e.g. 7.1) of a Dolby Atmos stream, not its objects.")
            case "DTS:X":
                String(localized: "FFmpeg DTS-HD · \(ChannelLayouts.name(channels: d.channels)) bed, objects not rendered",
                       comment: "The decoder, in the signal path: it plays the channel bed (e.g. 7.1) of a DTS:X stream, not its objects.")
            default: "FFmpeg \(d.codec)"
            }
            return ProbedSource(url: url, format: format, decoderName: name, pcm: decoder, dsd: nil, trueHDRequested: renderTrueHDObjects)
        }
        if AC4TransportStream.extensions.contains(ext) {
            // AC-4 in a transport stream, which FFmpeg can't decode: the stream picked, or, with none picked, the first one when
            // FFmpeg finds nothing else to play.
            let picked = AC4TransportStream.pid(forStream: audioStream)
            if picked == nil, audioStream != nil || NetworkPlaybackCache.lookup(url)?.isComplete == false { return try openFFmpeg() }
            if picked == nil {
                do { return try openFFmpeg() } catch {
                    guard let first = AC4TransportStream.tracks(at: url).first else { throw error }
                    return try transportAC4(url, pid: first.pid, estimateIMS: estimateIMS, sceneLayout: sceneLayout)
                }
            }
            // Only a stream the programme's PMT marks as AC-4.
            guard AC4TransportStream.tracks(at: url).contains(where: { $0.pid == picked }) else { throw SourceOpenerError.unsupported(url) }
            return try transportAC4(url, pid: picked!, estimateIMS: estimateIMS, sceneLayout: sceneLayout,
                                    presentation: AC4Presentations.presentation(forStream: audioStream))
        }
        if FFmpegDecoder.extensions.contains(ext) { return try openFFmpeg() }
        if dolbyExtensions.contains(ext), let mode = DolbyModes.mode(of: url), DolbyModes.needsFFmpeg(mode) {
            // A Dolby Digital mode macOS's decoder scrambles (2/1, 3/0+LFE, 3/1+LFE): FFmpeg decodes it.
            let decoder = FFmpegDecoder(url: url)
            try decoder.open()
            let d = decoder.describe
            let format = SourceFormat(encoding: .lossy, codec: d.codec, sampleRate: d.sampleRate, bitDepth: nil, channels: d.channels)
            return ProbedSource(url: url, format: format, decoderName: String(localized: "FFmpeg \(d.codec) · \(DolbyModes.name(mode)), which macOS decodes wrongly",
                                                              comment: "The decoder, in the signal path: a codec, then a channel mode such as 3/0+LFE."),
                                pcm: decoder, dsd: nil)
        }
        guard AudioDecoder.handlesPaths(withExtension: ext) || !ext.isEmpty else { throw SourceOpenerError.unsupported(url) }
        // RF64 and Wave64: Core Audio, else libsndfile. The decoder is otherwise picked by a look at the header that
        // only knows "RIFF…WAVE", and the MP3 decoder's look finds a frame header in RF64's 0xFFFFFFFF size or in the
        // first 2 KB of 24-bit samples: it then claims the file and fails, or plays 0 s of it.
        let names: [AudioDecoder.Name?] = dolbyExtensions.contains(ext) ? [.coreAudio] : isLargeWAV(url) ? [.coreAudio, .libsndfile] : [nil]
        func openDecoder() throws -> (raw: AudioDecoder, decoder: GuardedDecoder) {
            var failure: Error?
            for name in names {
                do {
                    // A song still being copied from a share is decoded through the cache's guarded reads, not from the half-written file.
                    let raw: AudioDecoder
                    var recovery: GuardedDecoder.Recovery?
                    if let entry = NetworkPlaybackCache.lookup(url), !entry.isComplete {
                        raw = try name.map { try AudioDecoder(inputSource: entry.inputSource(), decoderName: $0) } ?? AudioDecoder(inputSource: entry.inputSource())
                        recovery = GuardedDecoder.Recovery(entry: entry, name: name)
                    } else {
                        raw = try name.map { try AudioDecoder(url: url, decoderName: $0) } ?? AudioDecoder(url: url)
                    }
                    // Every call into the codec libraries goes through a guard: a damaged file is an error, not a crash.
                    let decoder = GuardedDecoder(raw, recovery: recovery)
                    if String(describing: type(of: raw)).contains("MPEG") {
                        // mpg123's CPU-feature detection in mpg123_parnew isn't thread-safe: concurrent opens
                        // crash in wrap_getcpuflags (seen with parallel library scans). Serialize opening only.
                        try mpegOpenLock.withLock { try decoder.open() }
                    } else {
                        try decoder.open()
                    }
                    return (raw, decoder)
                } catch { failure = error }
            }
            throw failure ?? SourceOpenerError.unsupported(url)
        }
        var raw: AudioDecoder, decoder: GuardedDecoder
        do { (raw, decoder) = try openDecoder() }
        catch {
            // Some systems expose the container but cannot open a raw AC-3 or E-AC-3
            // decoder. Keep the original native error for unrelated or malformed input.
            if dolbyExtensions.contains(ext), !NetworkPlaybackCache.readsCancelled,
               let source = try? openFFmpeg(),
               ["Dolby Digital", "Dolby Digital Plus", DolbyAtmos.codecName].contains(source.format.codec) {
                return source
            }
            if FFmpegDecoder.fallbackExtensions.contains(ext), let source = try? openFFmpeg() { return source }
            throw error
        }
        let processing = decoder.processingFormat.streamDescription.pointee
        let source = decoder.sourceFormat.streamDescription.pointee
        let lossless = decoder.decodingIsLossless
        var bits: Int? = nil
        if lossless {
            if source.mBitsPerChannel > 0 { bits = Int(source.mBitsPerChannel) }
            else if processing.mFormatFlags & kAudioFormatFlagIsFloat == 0 { bits = Int(processing.mBitsPerChannel) }
            else if processing.mFormatFlags & kAudioFormatFlagIsFloat != 0 { bits = Int(processing.mBitsPerChannel) }
            // ALAC reports its bit depth in the format flags.
            if source.mFormatID == kAudioFormatAppleLossless {
                switch source.mFormatFlags {
                case kAppleLosslessFormatFlag_16BitSourceData: bits = 16
                case kAppleLosslessFormatFlag_20BitSourceData: bits = 20
                case kAppleLosslessFormatFlag_24BitSourceData: bits = 24
                case kAppleLosslessFormatFlag_32BitSourceData: bits = 32
                default: break
                }
            }
        }
        var codec = codecName(ext: ext, formatID: source.mFormatID)
        if source.mFormatID == kAudioFormatEnhancedAC3, DolbyAtmos.hasObjects(url) { codec = DolbyAtmos.codecName }
        let format = SourceFormat(encoding: lossless ? .pcm : .lossy,
                                  codec: codec,
                                  sampleRate: processing.mSampleRate, bitDepth: bits,
                                  channels: Int(processing.mChannelsPerFrame))
        var name = decoderName(for: raw)
        // libsndfile also marks floating-point WAV and AIFF as lossy.
        let floatPCM = processing.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && ["wav", "wave", "bwf", "w64", "rf64", "bw64", "aif", "aiff", "aifc", "caf"].contains(ext)
        if (2...32).contains(format.channels), floatPCM || source.mFormatID == kAudioFormatLinearPCM || lossless && (bits ?? 16) >= 16 {
            var scanned = false
            let start = try PCMCarrier.checked(url, stream: audioStream) {
                scanned = true
                return try PCMCarrier.start(decoder)
            }
            if let carrier = start.dolbyE {
                guard decodeDolbyE else { throw SourceOpenerError.undecodable(.dolbyE, url) }
                let player = try DolbyEDecoder(reader: decoder, carrier: carrier, programme: audioStream ?? 0)
                let output = player.processingFormat
                let programme = SourceFormat(encoding: .lossy, codec: "Dolby E", sampleRate: output.sampleRate,
                                             bitDepth: nil, channels: Int(output.channelCount))
                return ProbedSource(url: url, format: programme, decoderName: "FFmpeg Dolby E · Programme \(player.programme + 1)",
                                    pcm: player, dsd: nil)
            }
            if let offset = start.dts {
                guard bits == 16, processing.mFormatFlags & kAudioFormatFlagIsFloat == 0,
                      [44_100, 48_000].contains(format.sampleRate) else { throw DTSError.unsupported("DTS") }
                let dts = DTSDecoder(carrier: decoder, start: offset)
                try dts.open()
                let f = dts.processingFormat
                let stream = SourceFormat(encoding: .lossy, codec: "DTS", sampleRate: f.sampleRate, bitDepth: nil,
                                          channels: Int(f.channelCount))
                return ProbedSource(url: url, format: stream, decoderName: "FFmpeg DTS (DCA)", pcm: dts, dsd: nil)
            }
            // Reopen a decoder without a seek table. Never start after the probe.
            if scanned, !decoder.supportsSeeking || (try? decoder.seek(to: 0)) == nil || decoder.position != 0 {
                (raw, decoder) = try openDecoder()
            }
        }
        if let ambisonics { return try soundField(decoder, ambisonics) }
        // MQA and Auro-3D are ordinary PCM to everything here: it plays as that, and the signal path says so.
        if lossless, let carried = pcmCarriedFormat(url: url, ext: ext, open: { try openDecoder().decoder }, bits: bits, channels: format.channels) {
            name = carried.decoderName(name)
        }
        return ProbedSource(url: url, format: format, decoderName: name, pcm: decoder, dsd: nil)
    }

    /// The AC-4 stream on `pid` of a transport stream, decoded here. A stream the decoder can't take fails as any AC-4 does.
    /// `scanLimit`: only to see what the stream is (see `AC4Decoder.scanLimit`).
    static func transportAC4(_ url: URL, pid: Int, estimateIMS: Bool, sceneLayout: ImmersiveLayout,
                             presentation: Int? = nil, scanLimit: Int64? = nil) throws -> ProbedSource {
        let decoder = AC4Decoder(url: url, estimateIMS: estimateIMS, sceneLayout: sceneLayout, transportPID: pid, presentation: presentation,
                                 scanLimit: scanLimit)
        do { try decoder.open() } catch is CancellationError { throw CancellationError() } catch { throw SourceOpenerError.undecodable(.ac4, url) }
        let f = decoder.processingFormat
        var format = SourceFormat(encoding: .lossy, codec: decoder.codec,
                                  sampleRate: f.sampleRate, bitDepth: nil, channels: Int(f.channelCount))
        format.ac4CodecParameter = nil
        return ProbedSource(url: url, format: format, decoderName: decoder.decoderName, pcm: decoder, dsd: nil)
    }

    static func dvdAudio(_ volume: DVDVideoVolume, ref: DVDStreamRef) throws -> ProbedSource {
        let objects = volume.objects(for: ref)
        guard !objects.isEmpty else { throw DVDVideoError.dvdAudioOnly }
        let decoder = FFmpegDecoder(image: volume.url, objects: objects)
        try decoder.open()
        let d = decoder.describe
        guard d.codec == "MLP Lossless" else { throw DVDVideoError.dvdAudioOnly }
        let format = SourceFormat(encoding: .pcm, codec: d.codec, sampleRate: d.sampleRate,
                                  bitDepth: d.bits, channels: d.channels)
        return ProbedSource(url: volume.url, format: format, decoderName: "DVD-Audio · FFmpeg MLP", pcm: decoder, dsd: nil)
    }

    /// Wraps the probed decoder for the plan (DoP / DSD→PCM) and applies a CUE region.
    static func decoder(for probed: ProbedSource, plan: OutputPlan, item: PlayableItem) throws -> PCMDecoding {
        var decoder: PCMDecoding
        if let area = probed.sacd {
            // An SACD track: its stretch of the area (in DSD samples), whole frames of 1/75 s. Gapless into the next
            // track, which starts at the frame this one ends on.
            let perFrame = area.samplesPerFrame
            let all = area.frameRange
            let start = item.regionStartFrame.map { Int($0 / perFrame) } ?? all.lowerBound
            let end = item.regionFrameLength.map { start + Int(($0 + perFrame - 1) / perFrame) } ?? all.upperBound
            let frames = max(0, start)..<max(max(0, start), end)
            return plan.mode == .dop ? try RawDoPDecoder(source: SACDSource(url: probed.url, area: area, frames: frames))
                                     : try SACDPCMDecoder(url: probed.url, area: area, frames: frames)
        }
        if probed.wavPackDSD {
            guard let source = try WavPackDSDSource(url: probed.url) else { throw SourceOpenerError.unsupported(probed.url) }
            let layout = wavPackLayout(source)
            decoder = plan.mode == .dop ? try RawDoPDecoder(source: source, channelLayout: layout) : try SACDPCMDecoder(source: source, channelLayout: layout)
        } else if let info = probed.dstDSDIFF {
            let source = try DSTDSDIFFSource(url: probed.url, info: info)
            let layout = probed.format.channelLabels.flatMap { ChannelLayouts.layout(labels: $0) }
            decoder = plan.mode == .dop ? try RawDoPDecoder(source: source, channelLayout: layout) : try SACDPCMDecoder(source: source, channelLayout: layout)
        } else if plan.mode == .bitstream {
            // A receiver decodes: DTS CDs go out as stored; Dolby frames are wrapped in IEC 61937 bursts.
            if plan.encodedFormatID == DolbyAC4.formatID {
                guard let carrier = probed.ac4Carrier, carrier.processingFormat.sampleRate == plan.deviceSampleRate,
                      item.regionStartFrame == nil, item.regionFrameLength == nil else { throw SourceOpenerError.unsupported(probed.url) }
                try carrier.seek(to: 0)
                return carrier
            } else if let dts = probed.pcm as? DTSDecoder {
                decoder = dts.carrier
                try decoder.seek(to: 0)
            } else if probed.format.codec == "DTS" {
                guard probed.canBitstream(item), let core = probed.dtsCore,
                      core.processingFormat.sampleRate == plan.deviceSampleRate, plan.channels == 2
                else { throw SourceOpenerError.unsupported(probed.url) }
                try core.seek(to: 0)
                return core
            } else if BitstreamFormat(codec: probed.format.codec) == .truehd {
                // Dolby TrueHD: its access units in MAT frames, on the stream of the file that was picked.
                decoder = try TrueHDBitstreamDecoder.open(url: probed.url, stream: probed.selectedStream, channels: plan.channels)
            } else {
                decoder = try BitstreamDecoder.open(url: probed.url, stream: probed.selectedStream)
            }
        } else if probed.format.encoding == .dsd, probed.pcm is FFmpegDecoder {
            // DSD at any rate: DoP from the raw stream, or FFmpeg's DSD→PCM conversion (at the DSD rate / 8).
            decoder = plan.mode == .dop ? try RawDoPDecoder(url: probed.url, channelLayout: probed.pcm?.processingFormat.channelLayout) : probed.pcm!
        } else if let dsd = probed.dsd {
            if plan.mode == .dop {
                decoder = try DoPDecoder(decoder: dsd)
            } else {
                decoder = try DSDPCMDecoder(decoder: dsd)
            }
            try decoder.open()
        } else if let pcm = probed.pcm {
            decoder = pcm
        } else {
            throw SourceOpenerError.unsupported(probed.url)
        }
        decoder = try applyingRegion(of: item, to: decoder, probed: probed)
        if PeakGuardDecoder.guards(codec: probed.format.codec, encoding: probed.format.encoding,
                                   mode: plan.mode, rendersTrueHD: probed.trueHDObjects != nil) {
            // ReplayGain as the engine applies it (EngineDecoding): only to PCM, after this.
            let gain = item.replayGainDB.map { Float(pow(10, $0 / 20)) } ?? 1
            decoder = PeakGuardDecoder.wrap(decoder, gain: gain)
        }
        return decoder
    }

    /// `decoder` limited to the item's region (a CUE track's stretch of the file), or as it is for a whole file.
    static func applyingRegion(of item: PlayableItem, to decoder: PCMDecoding, probed: ProbedSource) throws -> PCMDecoding {
        var decoder = decoder
        if let sourceStart = item.regionStartFrame {
            // Library CUE offsets are in the file's native sample frames. DSD is decoded at 1/8
            // its bit rate for PCM, or packed into DoP at 1/16. Convert before seeking the wrapped
            // decoder; using native DSD offsets here puts every later track past its end.
            let sourceRate = probed.format.sampleRate
            let decoderRate = decoder.processingFormat.sampleRate
            func decoderFrame(_ sourceFrame: Int64) -> Int64 {
                guard sourceFrame >= 0, sourceRate > 0, decoderRate > 0 else { return -1 }
                let frame = (Double(sourceFrame) * decoderRate / sourceRate).rounded()
                return frame.isFinite && frame < Double(Int64.max) ? Int64(frame) : -1
            }
            let start = decoderFrame(sourceStart)
            let requestedLength = item.regionFrameLength.map(decoderFrame)
            // A CUE track can't run past the audio actually there: the last track's length comes from
            // rounded durations and may overshoot the file by a few frames. SFBAudioRegionDecoder
            // asserts (and aborts the whole app) on a zero or negative length, so reject a stale or
            // malformed region before constructing it.
            let total = decoder.length
            guard start >= 0, total > 0, start < total else {
                throw SourceOpenerError.invalidRegion(item.url, start: sourceStart, length: item.regionFrameLength, available: total)
            }
            let available = total - start
            let length = min(requestedLength ?? available, available)
            guard length > 0 else {
                throw SourceOpenerError.invalidRegion(item.url, start: sourceStart, length: item.regionFrameLength, available: total)
            }
            // A decoder that ends a few frames before its stated length ends the region there (RegionEndDecoder).
            let region = try AudioRegionDecoder(decoder: RegionEndDecoder(decoder, end: start + length), startFrame: start, frameLength: length)
            try region.open()
            decoder = region
        }
        return decoder
    }

    /// MQA or Auro-3D inside a lossless PCM file: MQA by the FLAC's own tags, or by its synchronisation word in the first
    /// samples of a 24-bit stereo file (read through a decoder of its own, so the one that plays stays at the start);
    /// Auro-3D by the release's name.
    static func pcmCarriedFormat(url: URL, ext: String, open: () throws -> GuardedDecoder, bits: Int?, channels: Int) -> UndecodedFormat? {
        guard ["flac", "wav", "w64", "rf64", "bwf"].contains(ext) else { return nil }
        let tags = ext == "flac" ? UndecodedFormat.flacComments(url) : [:]
        if ext == "flac", UndecodedFormat.isMQA(tags: tags) { return .mqa }
        if channels >= 6 {
            let words = [url.deletingLastPathComponent().lastPathComponent, url.lastPathComponent] + Array(tags.values)
            return UndecodedFormat.isAuro3DByName(words, channels: channels) ? .auro3D : nil
        }
        guard ext == "flac", bits == 24, channels == 2, let scan = try? open() else { return nil }
        defer { try? scan.close() }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: scan.processingFormat, frameCapacity: 8_192) else { return nil }
        var left: [Int32] = [], right: [Int32] = []
        // The first 32,768 frames, whatever size the decoder hands them over in, as 24-bit integers (libFLAC's come as
        // 32-bit integers with the 24 bits at the top; Float32 ones are exact).
        while left.count < 32_768, (try? scan.decode(into: buffer, length: 8_192)) != nil, buffer.frameLength > 0 {
            let n = Int(buffer.frameLength)
            if let ints = buffer.int32ChannelData {
                for i in 0..<n { left.append(ints[0][i] >> 8); right.append(ints[1][i] >> 8) }
            } else if let floats = buffer.floatChannelData {
                for i in 0..<n { left.append(Int32((floats[0][i] * 8_388_608).rounded())); right.append(Int32((floats[1][i] * 8_388_608).rounded())) }
            } else { return nil }
        }
        return UndecodedFormat.hasMQASync(left: left, right: right) ? .mqa : nil
    }

    /// RF64 / BW64 (EBU Tech 3306, ITU-R BS.2088) or Sony Wave64, by the file's first bytes.
    static func isLargeWAV(_ url: URL) -> Bool {
        guard let file = try? PlaybackFile(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 12), head.count == 12 else { return false }
        let bytes = [UInt8](head)
        let w64: [UInt8] = [0x72, 0x69, 0x66, 0x66, 0x2E, 0x91, 0xCF, 0x11, 0xA5, 0xD6, 0x28, 0xDB]   // "riff" GUID
        let id = String(decoding: bytes[0..<4], as: UTF8.self), form = String(decoding: bytes[8..<12], as: UTF8.self)
        return bytes == w64 || (["RF64", "BW64"].contains(id) && form == "WAVE")
    }

    static func codecName(ext: String, formatID: AudioFormatID) -> String {
        switch formatID {
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEG4AAC_LD: return "AAC"
        // xHE-AAC (MPEG-D USAC) is a codec of its own to a player: one that takes AAC needn't take it (a Sonos doesn't). The
        // same name FFmpeg's profile gives it (FFmpegDecoder).
        case kAudioFormatMPEGD_USAC: return "xHE-AAC"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatOpus: return "Opus"
        case kAudioFormatAC3: return "Dolby Digital"
        case kAudioFormatEnhancedAC3: return "Dolby Digital Plus"
        case DolbyAC4.formatID: return DolbyAC4.codecName
        default: break
        }
        switch ext {
        case "flac", "oga": return "FLAC"
        case "wav", "wave", "w64", "rf64", "bw64", "bwf": return "WAV"
        case "aif", "aiff", "aifc": return "AIFF"
        case "caf": return "CAF"
        case "ape": return "APE"
        case "wv": return "WavPack"
        case "mp3": return "MP3"
        case "m4a", "mp4", "m4b": return "AAC"
        case "ogg": return "Vorbis"
        case "opus": return "Opus"
        case "mpc": return "Musepack"
        case "tta": return "TTA"
        case "shn": return "Shorten"
        case "spx": return "Speex"
        default: return ext.uppercased()
        }
    }

    static func decoderName(for decoder: AnyObject) -> String {
        let name = String(describing: type(of: decoder))
        let table: [(String, String)] = [
            ("FLAC", "libFLAC"), ("CoreAudio", "Apple Core Audio"), ("WavPack", "WavPack"),
            ("MonkeysAudio", "Monkey's Audio SDK"), ("MPEG", "mpg123"), ("OggVorbis", "libvorbis"),
            ("OggOpus", "libopus"), ("OggSpeex", "libspeex"), ("Musepack", "libmpcdec"), ("TrueAudio", "TTA"),
            ("Libsndfile", "libsndfile"), ("Shorten", "Shorten"), ("Module", "DUMB"),
        ]
        return table.first { name.contains($0.0) }?.1 ?? name.replacingOccurrences(of: "SFB", with: "")
    }
}

extension SourceOpener {
    /// A new decoder on the file for reading it as PCM, as the engine would when not sending it untouched (the meters'
    /// own decode of a bitstream); throws for sources that aren't PCM.
    /// With an `item` that plays a region of the file (a CUE track), the decoder is limited to it, as the engine's is.
    static func pcmDecoder(for url: URL, item: PlayableItem? = nil, renderDolbyObjects: Bool = true) throws -> PCMDecoding {
        let probed = try probe(url, dvd: item?.dvd, audioStream: item?.audioStream, renderDolbyObjects: renderDolbyObjects, iamfMixID: item?.iamfMixID)
        guard let pcm = probed.pcm else { throw SourceOpenerError.unsupported(url) }
        guard let item else { return pcm }
        return try applyingRegion(of: item, to: pcm, probed: probed)
    }
}

/// Public, read-only inspection used by the library scanner.
public enum SourceInspector {
    public static var supportedExtensions: Set<String> { SourceOpener.supportedExtensions }
    public static var containerExtensions: Set<String> { FFmpegDecoder.containers }
    /// Formats with no tag container of their own (read from the decoder and the file name).
    public static var untaggedExtensions: Set<String> { SourceOpener.dolbyExtensions.union(FFmpegDecoder.extensions).union(FFmpegDecoder.fallbackExtensions).union(SourceOpener.undecodableExtensions).union(["amb", "bw64", "bwf", "rf64"]) }

    /// A recognized format to report if a decoder could not open the file.
    public static func undecodable(_ url: URL) -> UndecodedFormat? {
        UndecodedFormat.undecodable(at: url)
    }
    /// Disc images that hold several tracks (SACD), which the library splits by their own table of contents.
    public static var discImageExtensions: Set<String> { SourceOpener.sacdExtensions }
    /// A DVD-Video VIDEO_TS folder's entry file (VIDEO_TS.IFO), which the library splits by the disc's navigation.
    public static var dvdFolderExtensions: Set<String> { SourceOpener.dvdFolderExtensions }

    /// Whether this file can go to a receiver untouched: Dolby streams (Dolby TrueHD only where the output has a format
    /// for it, which the planner checks), DTS CDs and candidate DTS cores subject to packet validation.
    public static func canBitstream(_ url: URL, codec: String) -> Bool {
        if DolbyAC4.decoded(codec) || codec == DolbyAC4.codecName { return true }
        guard let kind = BitstreamFormat(codec: codec) else { return false }
        let ext = url.pathExtension.lowercased()
        return kind != .dts || !FFmpegDecoder.extensions.contains(ext) || DTSCoreCarrierDecoder.extensions.contains(ext)
    }

    package static func dvdAudioTitles(_ url: URL) -> [(ref: DVDStreamRef, format: SourceFormat, duration: Double)] {
        guard url.pathExtension.lowercased() == "iso" || DVDVideoVolume.audioSet(url) != nil, let volume = try? DVDVideoVolume.open(url),
              volume.hasDVDAudio else { return [] }
        return volume.audioTitles().compactMap { ref in
            guard let source = try? SourceOpener.dvdAudio(volume, ref: ref), let pcm = source.pcm else { return nil }
            return (ref, source.format, Double(pcm.length) / source.format.sampleRate)
        }
    }

    /// The scanner needs all three in one open. Probing a transport stream repeatedly
    /// reads megabytes of the same interleaved video on a network share.
    package struct ContainerInspection {
        package let format: SourceFormat
        package let duration: Double
        package let streams: [ContainerAudioStream]
        package let tags: [String: String]
        /// The stream that plays when none is picked, when its track keeps the file's own location: the file was listed as
        /// that one track before its AC-4 streams were (see `ContainerStreamTracks`). nil: every stream is told by its index.
        package var plainStream: Int? = nil
    }

    /// A transport stream's AC-4 streams that the decoder here can open, as a stream picker lists them.
    static func transportStreams(_ url: URL) -> [ContainerAudioStream] {
        guard AC4TransportStream.extensions.contains(url.pathExtension.lowercased()) else { return [] }
        return AC4TransportStream.tracks(at: url).flatMap { track -> [ContainerAudioStream] in
            // A stream with several presentations the decoder plays: each one, as its own version.
            let versions = presentationStreams(url, pid: track.pid, language: track.language)
            if !versions.isEmpty { return versions.map { var v = $0; v.isDefault = false; return v } }
            guard let probed = try? SourceOpener.transportAC4(url, pid: track.pid, estimateIMS: false, sceneLayout: .surround714,
                                                              scanLimit: AC4TransportStream.tableSearchBytes) else { return [] }
            try? probed.pcm?.close()
            return [ContainerAudioStream(index: track.streamIndex, codec: probed.format.codec, channels: probed.format.channels,
                                         sampleRate: probed.format.sampleRate, bits: nil, title: nil, language: track.language,
                                         isDefault: false, lossless: false)]
        }
    }

    package static func inspectContainer(_ url: URL) throws -> ContainerInspection {
        let source = try SourceOpener.probe(url, renderTrueHDObjects: false)
        if let ac4 = source.pcm as? AC4Decoder, ac4.transportPID != nil {
            // AC-4 in a transport stream: its AC-4 streams, and any FFmpeg can decode beside them.
            let others = FFmpegDecoder(url: url)
            let opened = (try? others.open()) != nil
            let ac4Streams = transportStreams(url)
            // With none picked, the first AC-4 stream plays (its first presentation that decodes): the first listed.
            return ContainerInspection(format: source.format, duration: Double(ac4.length) / source.format.sampleRate,
                                       streams: (opened ? others.streams() : []) + ac4Streams, tags: opened ? tags(others) : [:],
                                       plainStream: ac4Streams.first?.index)
        }
        // A local object render still needs the original demuxer for track tags and stream selection.
        let decoder: FFmpegDecoder
        if let ff = source.pcm as? FFmpegDecoder { decoder = ff }
        else if source.pcm is JOCDecoder {
            decoder = FFmpegDecoder(url: url, stream: source.selectedStream)
            try decoder.open()
        } else { throw SourceOpenerError.unsupported(url) }
        let streams = decoder.streams(), ac4Streams = transportStreams(url)
        // A file FFmpeg lists one stream of was that one track before its AC-4 streams were listed: it keeps the file's location.
        return ContainerInspection(format: source.format, duration: Double(decoder.length) / source.format.sampleRate,
                                   streams: streams + ac4Streams, tags: tags(decoder),
                                   plainStream: streams.count == 1 && !ac4Streams.isEmpty ? streams[0].index : nil)
    }

    /// Container tags for files the tag reader doesn't know (Matroska …): title, artist, album, date, track.
    public static func containerTags(_ url: URL) -> [String: String] {
        guard FFmpegDecoder.extensions.contains(url.pathExtension.lowercased()) || FFmpegDecoder.fallbackExtensions.contains(url.pathExtension.lowercased()) else { return [:] }
        let d = FFmpegDecoder(url: url)
        guard (try? d.open()) != nil else { return [:] }
        return tags(d)
    }

    private static func tags(_ d: FFmpegDecoder) -> [String: String] {
        var out: [String: String] = [:]
        for key in ["title", "artist", "album_artist", "album", "date", "track", "disc", "genre", "composer"] {
            if let v = d.tag(key), !v.isEmpty { out[key] = v }
        }
        return out
    }

    /// Opens the file just far enough to learn its true format and decoder.
    public static func inspect(_ url: URL) throws -> (format: SourceFormat, decoderName: String) {
        let probed = try SourceOpener.probe(url)
        return (probed.format, probed.decoderName)
    }

    /// The format of a file no decoder opens but whose container names its codec (Dolby AC-4): nil for any other file.
    public static func undecodableFormat(_ url: URL) -> SourceFormat? { DolbyAC4.format(of: url) }

    /// Format plus duration in seconds (from the decoder's frame/packet count).
    public static func inspectWithDuration(_ url: URL) throws -> (format: SourceFormat, duration: Double) {
        let probed = try SourceOpener.probe(url, renderTrueHDObjects: false)
        var seconds = 0.0
        if let area = probed.sacd {
            seconds = Double(area.frameRange.count) / Double(SACDImage.framesPerSecond)
        } else if let info = probed.dstDSDIFF {
            seconds = Double(info.frameCount) / 75
        } else if probed.wavPackDSD, let source = try? WavPackDSDSource(url: url) {
            seconds = Double(source.dsdLength) * 8 / source.dsdRate
        } else if let pcm = probed.pcm {
            let rate = pcm.processingFormat.sampleRate
            if rate > 0, pcm.length > 0 { seconds = Double(pcm.length) / rate }
        } else if let dsd = probed.dsd {
            // One DSD packet carries 8 one-bit frames per channel.
            let rate = dsd.processingFormat.sampleRate
            if rate > 0 { seconds = Double(dsd.count) * 8 / rate }
        }
        return (probed.format, seconds)
    }
}

extension SourceInspector {
    /// Describes the decoder's channel layout (diagnostics).
    public static func probeLayout(_ url: URL) throws -> String {
        let probed = try SourceOpener.probe(url)
        guard let pcm = probed.pcm else { return "n/a (not PCM)" }
        guard let layout = pcm.processingFormat.channelLayout else { return "none (count only)" }
        let tag = layout.layoutTag
        if tag == kAudioChannelLayoutTag_UseChannelDescriptions {
            return "descriptions \(layout.shortNames)"
        }
        return String(format: "tag 0x%08X (%d ch)", tag, Int(tag & 0xFFFF))
    }
}

extension Optional {
    func orThrow(_ error: @autoclosure () -> Error) throws -> Wrapped {
        guard let self else { throw error() }
        return self
    }
}

/// What a file is, for outputs that don't decode it themselves (a network renderer passed the file).
public enum SourceDescription {
    public static func describe(_ item: PlayableItem, url: URL) throws -> (format: SourceFormat, decoderName: String) {
        let probed = try SourceOpener.probe(url, area: item.sacdArea, dvd: item.dvd, audioStream: item.audioStream, iamfMixID: item.iamfMixID)
        return (probed.format, probed.decoderName)
    }
}
