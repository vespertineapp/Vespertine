// Vespertine: Dolby AC-4 channel PCM, including the compatible stereo mix in IMS files.
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFAudio
import Foundation
import SFBAudioEngine
import CVespertineDTS

// A synchronous Rust command may read on the decoder worker. Pass the active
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

final class AC4Decoder: NSObject, PCMDecoding {
    let url: URL
    private(set) var objects = 0
    let estimateIMS: Bool
    let sceneLayout: ImmersiveLayout
    private(set) var ims: UInt32 = 0
    var decoderName: String {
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
    var isOpen: Bool { handle != nil }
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
        let pick = presentation.flatMap { Int32(exactly: $0) } ?? -1
        let opened = vac4_open_scene(Unmanaged.passUnretained(context).toOpaque(), readAC4, size, raw, estimateIMS, sceneLayout.wide,
                                     pick, &info)
        guard let opened else { try? reader.close(); throw SourceOpenerError.undecodable(.ac4, url) }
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
        guard count > 0 else { return [] }
        func text<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
        }
        return out.prefix(Int(count)).map { p in
            let language = text(p.language)
            return AC4Presentation(index: Int(p.index), language: language.isEmpty ? nil : language,
                                   summary: text(p.summary), kind: text(p.kind))
        }
    }

    func close() throws {
        if let handle { vac4_close(handle) }
        handle = nil
        try? input?.file.close()
        input = nil
    }

    func seek(to frame: AVAudioFramePosition) throws {
        guard let handle, let input, frame >= 0, frame <= length else { throw DTSError.decoding }
        let stop = NetworkPlaybackCache.readCancellation
        if stop?() == true { throw CancellationError() }
        input.cancellation.withLock { $0 = stop }
        defer { input.cancellation.withLock { $0 = nil } }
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
        guard let handle, let planes = buffer.floatChannelData, !buffer.format.isInterleaved,
              buffer.format.channelCount == processingFormat.channelCount else { throw DTSError.decoding }
        let channels = Int(processingFormat.channelCount)
        let want = Int(min(length, buffer.frameCapacity, 32_768))
        guard want > 0 else { return }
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
