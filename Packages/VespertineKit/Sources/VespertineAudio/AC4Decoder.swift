// Vespertine: Dolby AC-4 channel PCM, including the compatible stereo mix in IMS files.
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFAudio
import CoreAudio
import Foundation
import SFBAudioEngine
import CVespertineDTS
#if canImport(Stageweft)
import Stageweft
#endif

// A synchronous decoder call may read on the decoder worker. Pass the active
// seek check across that boundary and release it before returning to the engine.
private final class AC4Input {
    let file: PlaybackFile
    /// A transport stream: the AC-4 frames of one PID, read as one raw stream.
    let transport: AC4TransportStream.Index?
    let cancellation = Locked<(() -> Bool)?>(nil)
    init(_ file: PlaybackFile, transport: AC4TransportStream.Index? = nil) { self.file = file; self.transport = transport }
}

private let readAC4: VAC4ReadAt = { opaque, offset, bytes, count in
    let input = Unmanaged<AC4Input>.fromOpaque(opaque).takeUnretainedValue()
    if let stop = input.cancellation.withLock({ $0 }) {
        if stop() { return -1 }
        return NetworkPlaybackCache.cancellingReads(when: stop) {
            readBytes(input, offset, bytes, count)
        }
    }
    return readBytes(input, offset, bytes, count)
}

private func readBytes(_ input: AC4Input, _ offset: UInt64, _ bytes: UnsafeMutablePointer<UInt8>, _ count: Int32) -> Int32 {
    guard let transport = input.transport else { return readBytes(input.file, offset, bytes, count) }
    guard offset <= UInt64(Int64.max), count >= 0,
          let data = transport.read(Int64(offset), Int(count), from: { readFile(input.file, $0, $1) }) else { return -1 }
    guard !data.isEmpty else { return 0 }
    data.withUnsafeBufferPointer { bytes.update(from: $0.baseAddress!, count: data.count) }
    return Int32(data.count)
}

/// `count` bytes of `file` at `offset` (fewer at the end), nil on an error.
func readFile(_ file: PlaybackFile, _ offset: Int64, _ count: Int) -> [UInt8]? {
    // FileHandle hands out autoreleased buffers: without a pool per read, indexing a long transport stream on one thread held
    // every byte read until the open returned.
    autoreleasepool {
        do {
            guard offset >= 0 else { return nil }
            if file.currentOffset() != UInt64(offset) { try file.seek(toOffset: UInt64(offset)) }
            return try file.read(upToCount: count).map { [UInt8]($0) } ?? []
        } catch { return nil }
    }
}

private func readBytes(_ file: PlaybackFile, _ offset: UInt64, _ bytes: UnsafeMutablePointer<UInt8>, _ count: Int32) -> Int32 {
    // A pool per read, as in `readFile`: opening a raw stream reads all of it.
    autoreleasepool {
        do {
            if file.currentOffset() != offset { try file.seek(toOffset: offset) }
            guard let data = try file.read(upToCount: Int(count)) else { return 0 }
            data.copyBytes(to: bytes, count: data.count)
            return Int32(data.count)
        } catch { return -1 }
    }
}

private struct AC4SceneUnavailable: LocalizedError {
    var errorDescription: String? {
        String(localized: "AC-4 object audio was interrupted. This presentation has no separate channel bed.")
    }
}

#if canImport(Stageweft)
private extension AC4Input {
    func source(size: UInt64, raw: Bool) throws -> StageweftPlayback.Source {
        try .init(size: size, container: raw ? .sync : .mp4, readAhead: 65_536, cancelled: {
            NetworkPlaybackCache.readsCancelled
        }) { offset, buffer in
            guard let pointer = buffer.baseAddress, let n = Int32(exactly: buffer.count) else { return -1 }
            return Int(readBytes(self, offset, pointer.assumingMemoryBound(to: UInt8.self), n))
        }
    }
}

private extension AC4Input {
    /// Where the last whole frame of a raw stream ends, when the file stops inside a frame. A recording or an HLS
    /// segment can be cut there. Stageweft refuses the partial frame, so it is given the whole ones only.
    /// Nil when the stream ends on a frame, or doesn't look like raw AC-4.
    func wholeFrames(of size: UInt64) -> UInt64? {
        var position: UInt64 = 0, end: UInt64 = 0
        var head = [UInt8](repeating: 0, count: 10)
        while position < size, !NetworkPlaybackCache.readsCancelled {
            let want = Int32(min(10, size - position))
            guard readBytes(self, position, &head, want) == want else { return nil }
            let length: UInt64
            if want == 10, head.starts(with: [0x49, 0x44, 0x33]) {
                // "ID3", version, flags, a 28-bit size in four 7-bit bytes, then a 10-byte footer when flagged.
                length = 10 + head[6..<10].reduce(0) { $0 << 7 | UInt64($1 & 0x7F) } + (head[5] & 0x10 != 0 ? 10 : 0)
            } else {
                guard head[0] == 0xAC, want == 1 || head[1] & 0xFE == 0x40 else { return nil }
                guard want >= 7 else { break }
                let long = head[2] == 0xFF && head[3] == 0xFF
                let bytes = long ? UInt64(head[4]) << 16 | UInt64(head[5]) << 8 | UInt64(head[6]) : UInt64(head[2]) << 8 | UInt64(head[3])
                length = (long ? 7 : 4) + bytes + (head[1] == 0x41 ? 2 : 0)
            }
            guard length <= size - position else { break }
            position += length
            end = position
        }
        return end > 0 && end < size && !NetworkPlaybackCache.readsCancelled ? end : nil
    }
}

private extension StageweftPlayback {
    var format: AVAudioFormat? {
        let labels = speakers.compactMap { speaker -> AudioChannelLabel? in
            let role: SpeakerRole
            switch speaker {
            case .left: role = .frontLeft
            case .right: role = .frontRight
            case .center: role = .center
            case .lfe: role = .lfe
            case .sideLeft: role = .sideLeft
            case .sideRight: role = .sideRight
            case .backLeft: role = .backLeft
            case .backRight: role = .backRight
            case .backCenter: role = .backCenter
            case .wideLeft: role = .wideLeft
            case .wideRight: role = .wideRight
            case .topFrontLeft: role = .topFrontLeft
            case .topFrontRight: role = .topFrontRight
            case .topSideLeft: role = .topMiddleLeft
            case .topSideRight: role = .topMiddleRight
            case .topBackLeft: role = .topBackLeft
            case .topBackRight: role = .topBackRight
            default: return nil
            }
            return role.channelLabel
        }
        guard labels.count == speakers.count, let layout = ChannelLayouts.layout(labels: labels) else { return nil }
        return AVAudioFormat(standardFormatWithSampleRate: Double(decoder.sampleRate), channelLayout: layout)
    }
}
#endif

final class AC4Decoder: NSObject, PCMDecoding {
    let url: URL
    private(set) var objects = 0
    let estimateIMS: Bool
    let sceneLayout: ImmersiveLayout
    private(set) var ims: UInt32 = 0
    #if canImport(Stageweft)
    private var stageweft: StageweftPlayback?
    #endif
    var rendersObjects: Bool {
        #if canImport(Stageweft)
        if let stageweft { return stageweft.isScene }
        #endif
        return objects > 0
    }
    var codec: String {
        #if canImport(Stageweft)
        if let stageweft, stageweft.isScene, !stageweft.track.ajoc { return DolbyAC4.directCodec }
        #endif
        return rendersObjects ? DolbyAC4.objectCodec : DolbyAC4.channelCodec
    }
    var decoderName: String {
        #if canImport(Stageweft)
        if let stageweft {
            if stageweft.isScene {
                let kind = stageweft.track.ajoc ? "A-JOC" : "AC-4 objects"
                return "Stageweft · \(kind) · \(sceneLayout.rawValue) object render"
            }
            return stageweft.compatibleStereo ? "Stageweft · AC-4 IMS · compatible stereo" : "Stageweft · AC-4 · channel PCM"
        }
        #endif
        if objects > 0 { return "A-JOC · \(sceneLayout.rawValue) object render" }
        switch ims {
        case 3: return "Vespertine · AC-4 IMS · estimated \(sceneLayout.rawValue) upmix"
        case 2: return "AC-4 IMS · Dolby Atmos source · compatible stereo"
        case 1: return "AC-4 IMS · compatible stereo"
        default: return "MacinDecode AC-4 · channel PCM"
        }
    }
    private var input: AC4Input?
    private var handle: OpaquePointer?
    private var scratch: [Float] = []
    private(set) var processingFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    private(set) var length: AVAudioFramePosition = 0
    private(set) var position: AVAudioFramePosition = 0
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { (try? InputSource(for: url)) ?? InputSource(data: Data()) }
    var isOpen: Bool { input != nil }
    var decodingIsLossless: Bool { false }
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }

    /// For a transport stream: the PID of the AC-4 stream to play.
    let transportPID: Int?
    /// Frames of a transport stream's AC-4 left out as damaged (see `AC4TransportStream`).
    private(set) var droppedFrames = 0

    /// The presentation asked for; nil plays the first one that decodes.
    let presentation: Int?
    /// The presentation playing, once open (zero-based, in the stream's TOC order).
    private(set) var playing = 0

    /// For a transport stream opened only to see what it holds (a stream or version to list): the bytes read for its frames.
    /// nil reads the whole file, as playing it needs (its length and every seek).
    let scanLimit: Int64?

    init(url: URL, estimateIMS: Bool = false, sceneLayout: ImmersiveLayout = .surround714, transportPID: Int? = nil,
         presentation: Int? = nil, scanLimit: Int64? = nil) {
        self.url = url
        self.estimateIMS = estimateIMS
        self.sceneLayout = sceneLayout
        self.transportPID = transportPID
        self.presentation = presentation
        self.scanLimit = scanLimit
    }
    deinit { try? close() }

    func open() throws {
        guard !isOpen else { return }
        let reader = try PlaybackFile(forReadingFrom: url)
        var size = try reader.seekToEnd()
        var info = VAC4Format()
        var transport: AC4TransportStream.Index?
        if let pid = transportPID {
            // The whole file is read for the index: a new song or a stop gives it up (`NetworkPlaybackCache.cancellingReads`).
            let stop = NetworkPlaybackCache.readCancellation
            transport = AC4TransportStream.index({ stop?() == true ? nil : readFile(reader, $0, $1) }, size: Int64(size), pid: pid,
                                                 limit: scanLimit)
            if stop?() == true { try? reader.close(); throw CancellationError() }
            guard let transport else { try? reader.close(); throw SourceOpenerError.undecodable(.ac4, url) }
            size = UInt64(transport.length)
            droppedFrames = transport.droppedFrames
        }
        let context = AC4Input(reader, transport: transport)
        let raw = transport != nil || url.pathExtension.lowercased() == "ac4"
        if let presentation, presentation < 0 || Int32(exactly: presentation) == nil {
            try? reader.close()
            throw SourceOpenerError.undecodable(.ac4, url)
        }
        #if canImport(Stageweft)
        // Commit the backend only after a successful PCM preflight. Never
        // switch engines partway through a track, even on damaged input.
        let tables = StageweftPlayback.tables
        var source = tables.flatMap { _ in try? context.source(size: size, raw: raw) }
        func openStageweft(_ index: Int?) -> Bool {
            guard let source, let tables, !NetworkPlaybackCache.readsCancelled,
                  let candidate = try? StageweftPlayback(source: source, tables: tables, presentation: index,
                                                          wide: sceneLayout.wide, estimateIMS: estimateIMS),
                  let format = candidate.format, !NetworkPlaybackCache.readsCancelled else { return false }
            input = context
            stageweft = candidate
            playing = Int(candidate.track.index)
            objects = candidate.track.objects
            ims = candidate.compatibleStereo || candidate.track.preVirtualized ? 1 : 0
            length = Int64(candidate.decoder.frames)
            position = 0
            processingFormat = format
            return true
        }
        if openStageweft(presentation) { return }
        if source != nil, raw, transport == nil, let whole = context.wholeFrames(of: size) {
            source = try? context.source(size: whole, raw: raw)
            if openStageweft(presentation) { return }
        }
        if NetworkPlaybackCache.readsCancelled { try? reader.close(); throw CancellationError() }
        #endif
        let pick = presentation.flatMap { Int32(exactly: $0) } ?? -1
        let opened = vac4_open_scene(Unmanaged.passUnretained(context).toOpaque(), readAC4, size, raw, estimateIMS, sceneLayout.wide,
                                     pick, &info)
        #if canImport(Stageweft)
        // Neither engine could open the default. An explicit selection
        // must never silently switch languages. For the automatic choice,
        // try later enabled presentations within the app's listing limit.
        if opened == nil, presentation == nil, let source,
           let available = try? Stageweft.Decoder.presentations(in: source) {
            for track in available.prefix(AC4Presentations.limit).filter(\.enabled).dropFirst() {
                if NetworkPlaybackCache.readsCancelled { break }
                if openStageweft(Int(track.index)) { return }
            }
        }
        #endif
        guard let opened else {
            try? reader.close()
            if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            throw SourceOpenerError.undecodable(.ac4, url)
        }
        input = context
        handle = opened
        playing = Int(info.presentation)
        objects = Int(info.objects)
        ims = info.ims
        length = Int64(info.length)
        position = 0
        if info.sceneChannels != 0 {
            guard info.sceneChannels == sceneLayout.roles.count, info.rate == 48_000 else {
                try close()
                throw DTSError.decoding
            }
            processingFormat = sceneLayout.format
        } else {
            processingFormat = DTSDecoder.format(rate: Double(info.rate), channels: info.mask.nonzeroBitCount, mask: UInt64(info.mask))
        }
    }

    /// Runs `body` with the stream as the wrapper reads it (a transport stream's PID as one raw stream, from its first
    /// `tableSearchBytes`: the wrapper looks at the first frames only); nil when unreadable.
    private static func withStream<T>(_ url: URL, transportPID: Int?, _ body: (UnsafeMutableRawPointer, UInt64, Bool) -> T) -> T? {
        guard let reader = try? PlaybackFile(forReadingFrom: url) else { return nil }
        defer { try? reader.close() }
        guard var size = try? reader.seekToEnd() else { return nil }
        var transport: AC4TransportStream.Index?
        if let pid = transportPID {
            guard let index = AC4TransportStream.index({ readFile(reader, $0, $1) }, size: Int64(size), pid: pid,
                                                       limit: AC4TransportStream.tableSearchBytes) else { return nil }
            transport = index
            size = UInt64(index.length)
        }
        let context = AC4Input(reader, transport: transport)
        let raw = transport != nil || url.pathExtension.lowercased() == "ac4"
        return withExtendedLifetime(context) { body(Unmanaged.passUnretained(context).toOpaque(), size, raw) }
    }

    /// Why the stream's first presentation doesn't decode, as `vac4_refusal` codes it (0 when it does or for another reason).
    static func refusal(url: URL, transportPID: Int? = nil) -> Int {
        withStream(url, transportPID: transportPID) { Int(vac4_refusal($0, readAC4, $1, $2)) } ?? -1
    }

    /// The presentations the stream's first frames declare, as the core's inspector reads them; empty when it can't.
    static func presentations(url: URL, transportPID: Int? = nil) -> [AC4Presentation] {
        withStream(url, transportPID: transportPID) { context, size, raw in presentations(context, size, raw) } ?? []
    }

    private static func presentations(_ context: UnsafeMutableRawPointer, _ size: UInt64, _ raw: Bool) -> [AC4Presentation] {
        var out = [VAC4Presentation](repeating: VAC4Presentation(), count: AC4Presentations.limit)
        let count = vac4_presentations(context, readAC4, size, raw, &out, Int32(out.count))
        func text<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
        }
        let listed = out.prefix(max(0, Int(count))).map { p in
            let language = text(p.language)
            return AC4Presentation(index: Int(p.index), language: language.isEmpty ? nil : language,
                                   summary: text(p.summary), kind: text(p.kind))
        }
        #if canImport(Stageweft)
        // Enrich a matching TOC row without losing the layout, role or
        // complete language tag the existing inspector may have assembled.
        if StageweftPlayback.canInspect,
           let source = try? Unmanaged<AC4Input>.fromOpaque(context).takeUnretainedValue().source(size: size, raw: raw),
           let tracks = try? Stageweft.Decoder.presentations(in: source), !tracks.isEmpty {
            return tracks.prefix(AC4Presentations.limit).map { track in
                let existing = listed.first { $0.index == Int(track.index) }
                var summary = existing?.summary ?? ""
                if track.associatedAudio && !summary.contains("associated_audio") {
                    summary += summary.isEmpty ? "associated_audio" : " associated_audio"
                }
                let kind = track.ajoc ? "A-JOC" : track.directObjects ? "objects" : "channels"
                return AC4Presentation(index: Int(track.index), language: track.language ?? existing?.language,
                                       summary: summary, kind: existing?.kind ?? kind)
            }
        }
        #endif
        return listed
    }

    func close() throws {
        #if canImport(Stageweft)
        stageweft = nil
        #endif
        if let handle { vac4_close(handle) }
        handle = nil
        try? input?.file.close()
        input = nil
    }

    func seek(to frame: AVAudioFramePosition) throws {
        guard let input, frame >= 0, frame <= length else { throw DTSError.decoding }
        let stop = NetworkPlaybackCache.readCancellation
        if stop?() == true { throw CancellationError() }
        input.cancellation.withLock { $0 = stop }
        defer { input.cancellation.withLock { $0 = nil } }
        #if canImport(Stageweft)
        if let stageweft {
            do { try stageweft.seek(to: UInt64(frame)) }
            catch {
                if stop?() == true { throw CancellationError() }
                throw error
            }
            position = frame
            return
        }
        #endif
        guard let handle else { throw DTSError.decoding }
        // A codec sync point may contain only dependent IMS controls. Rebuild
        // from the presentation origin, after priming, in bounded chunks.
        let origin: Int64 = ims == 3 && frame < length ? 0 : frame
        guard vac4_seek(handle, UInt64(origin)) else {
            if stop?() == true { throw CancellationError() }
            throw DTSError.decoding
        }
        position = origin
        if origin < frame {
            let capacity = Int(processingFormat.channelCount) * 4096
            if scratch.count < capacity { scratch = .init(repeating: 0, count: capacity) }
            while position < frame {
                if stop?() == true { throw CancellationError() }
                let n = vac4_read(handle, &scratch, Int32(min(frame - position, 4096)))
                if stop?() == true { throw CancellationError() }
                guard n > 0 else { throw DTSError.decoding }
                position += Int64(n)
            }
        }
    }

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DTSError.decoding }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        guard isOpen, let planes = buffer.floatChannelData, !buffer.format.isInterleaved,
              buffer.format.channelCount == processingFormat.channelCount else { throw DTSError.decoding }
        let channels = Int(processingFormat.channelCount)
        let want = Int(min(length, buffer.frameCapacity, 32_768))
        guard want > 0 else { return }
        #if canImport(Stageweft)
        if let stageweft {
            do {
                let count = try stageweft.read(into: planes, frames: want)
                position += Int64(count)
                buffer.frameLength = AVAudioFrameCount(count)
                return
            } catch {
                if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
                // Say what the listener lost, as the other decoder does below.
                if stageweft.isScene { throw AC4SceneUnavailable() }
                throw SourceOpenerError.undecodable(.ac4, url)
            }
        }
        #endif
        guard let handle else { throw DTSError.decoding }
        if scratch.count < want * channels { scratch = .init(repeating: 0, count: want * channels) }
        let count = Int(vac4_read(handle, &scratch, Int32(want)))
        guard count >= 0 else {
            if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
            // The A-JOC renderer accepts only an LFE alongside the objects.
            // A subwoofer channel cannot stand in for a complete mix.
            if objects > 0 { throw AC4SceneUnavailable() }
            throw SourceOpenerError.undecodable(.ac4, url)
        }
        // MacinDecode's IMS and native reference comparisons use 0.5 × Scene PCM.
        // Keep the full Float32 output, without limiting, integer conversion or DRC.
        for c in 0..<channels {
            let output = planes[c]
            for i in 0..<count { output[i] = scratch[i * channels + c] * 0.5 }
        }
        position += Int64(count)
        buffer.frameLength = AVAudioFrameCount(count)
    }
}

/// IEC 61937-14 words for one exclusive HDMI stream. Preflight every access unit
/// before choosing a single rate for the track. No scene decode is required.
final class AC4CarrierDecoder: NSObject, PCMDecoding {
    let url: URL
    private let input: AC4Input
    private var handle: OpaquePointer?
    let processingFormat: AVAudioFormat
    let baseRate: Double
    let length: AVAudioFramePosition
    private(set) var position: AVAudioFramePosition = 0
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { (try? InputSource(for: url)) ?? InputSource(data: Data()) }
    var isOpen: Bool { handle != nil }
    var decodingIsLossless: Bool { true }
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }

    init?(url: URL, rates: [Double]) {
        guard !rates.isEmpty, let reader = try? PlaybackFile(forReadingFrom: url),
              let size = try? reader.seekToEnd() else { return nil }
        var info = VAC4CarrierInfo()
        var factors: UInt32 = 0
        for (bit, rate) in [48_000.0, 44_100, 192_000, 176_400].enumerated() where rates.contains(rate) {
            factors |= 1 << bit
        }
        let context = AC4Input(reader)
        guard factors != 0, let opened = vac4_carrier_open(Unmanaged.passUnretained(context).toOpaque(),
            readAC4, size, url.pathExtension.lowercased() == "ac4", factors, &info) else { return nil }
        let rate = Double(info.baseRate * info.factor)
        guard rates.contains(rate), let format = AVAudioFormat(commonFormat: .pcmFormatInt16,
            sampleRate: rate, channels: 2, interleaved: true) else { vac4_carrier_close(opened); return nil }
        self.url = url
        input = context
        handle = opened
        baseRate = Double(info.baseRate)
        length = Int64(info.length)
        processingFormat = format
    }

    deinit { try? close() }
    func open() throws { guard isOpen else { throw DTSError.decoding } }
    func close() throws {
        if let handle { vac4_carrier_close(handle); self.handle = nil; try input.file.close() }
    }
    func seek(to frame: AVAudioFramePosition) throws {
        guard let handle, frame >= 0 else { throw DTSError.decoding }
        let landed = vac4_carrier_seek(handle, UInt64(frame))
        guard landed >= 0 else { throw DTSError.decoding }
        position = landed
    }
    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw DTSError.decoding }
        try decode(into: pcm, length: pcm.frameCapacity)
    }
    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        guard let handle, buffer.format == processingFormat, let words = buffer.int16ChannelData?[0] else { throw DTSError.decoding }
        let want = min(length, buffer.frameCapacity, 32_768)
        guard want > 0 else { return }
        let count = vac4_carrier_read(handle, words, Int32(want))
        guard count >= 0 else { throw DTSError.decoding }
        position += Int64(count)
        buffer.frameLength = AVAudioFrameCount(count)
    }
}
