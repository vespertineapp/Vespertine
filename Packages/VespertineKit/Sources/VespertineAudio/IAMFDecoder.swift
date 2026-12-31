// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import SFBAudioEngine

/// Speaker order of the decoder, with a permutation from IAMF's ITU order.
/// In system 13 the ±30° front speakers are FLc/FRc. FL/FR are the wides.
enum IAMFOutput: Int, Sendable, CaseIterable {
    case stereo = 0, surround51 = 1, surround514 = 3, surround71 = 8, surround714 = 9, surround916 = 13

    var roles: [SpeakerRole] {
        let stereo: [SpeakerRole] = [.frontLeft, .frontRight]
        let surround = stereo + [.center, .lfe, .sideLeft, .sideRight]
        switch self {
        case .stereo: return stereo
        case .surround51: return surround
        case .surround71: return Array(ImmersiveLayout.surround714.roles.prefix(8))
        case .surround514: return surround + [.topFrontLeft, .topFrontRight, .topBackLeft, .topBackRight]
        case .surround714: return ImmersiveLayout.surround714.roles
        case .surround916: return ImmersiveLayout.surround916.roles
        }
    }

    var permutation: [Int] {
        switch self {
        case .surround71: [0,1,2,3,6,7,4,5]
        case .surround714: [0,1,2,3,6,7,4,5,8,9,10,11]
        case .surround916: [6,7,2,3,4,5,8,9,10,11,12,13,0,1,14,15]
        default: Array(roles.indices)
        }
    }

    var name: String {
        switch self {
        case .stereo: "stereo"
        case .surround51: "5.1"
        case .surround71: "7.1"
        case .surround514: "5.1.4"
        case .surround714: "7.1.4"
        case .surround916: "9.1.6"
        }
    }

    static func matching(_ roles: [SpeakerRole]) -> Self {
        let available = Set(roles)
        return [.surround916, .surround714, .surround514, .surround71, .surround51]
            .first { available.isSuperset(of: $0.roles) } ?? .stereo
    }

    static func resolve(_ device: OutputDevice, group: SpeakerGroup?) -> Self {
        if let group { return matching(group.speakers.map(\.role)) }
        let caps = device.capabilities
        if let labels = caps.speakerLabels, labels.count <= caps.outputChannels {
            return matching(ChannelLayouts.normalizedSurrounds(labels).compactMap(SpeakerRole.init(label:)))
        }
        return .stereo
    }
}

/// File bytes through the player's normal file access. A network copy blocks
/// on missing ranges, and reads made inside `NetworkPlaybackCache.cancellingReads`
/// give up when asked, for local files too, so a long index or seek can be skipped.
final class IAMFFileBytes: IAMFBytes {
    private let file: PlaybackFile
    let count: Int
    init(_ url: URL) throws {
        file = try PlaybackFile(forReadingFrom: url)
        let size = try file.seekToEnd()
        try requireIAMF(size <= UInt64(Int.max / 2), "File too large")
        count = Int(size)
    }
    deinit { try? file.close() }
    func read(_ range: Range<Int>) throws -> Data {
        try requireIAMF(range.lowerBound >= 0 && range.upperBound <= count && range.count <= IAMFStream.largestRead, "Read outside file")
        if NetworkPlaybackCache.readsCancelled { throw CancellationError() }
        // FileHandle returns autoreleased buffers. Without a pool per read, indexing
        // a long file on one thread would hold every byte read until the pool drains.
        return try autoreleasepool {
            try file.seek(toOffset: UInt64(range.lowerBound))
            var result = Data(capacity: range.count)
            while result.count < range.count {
                guard let chunk = try file.read(upToCount: range.count - result.count), !chunk.isEmpty else {
                    throw IAMFError("File ended early")
                }
                result.append(chunk)
            }
            return result
        }
    }
}

final class IAMFDecoder: NSObject, PCMDecoding {
    private let url: URL
    private let renderer: IAMFRenderer
    private let permutation: [Int]
    let output: IAMFOutput
    private let requestedMixID: Int?
    func matches(mixID: Int?) -> Bool { requestedMixID == mixID }
    let processingFormat: AVAudioFormat
    let format: SourceFormat
    var sourceFormat: AVAudioFormat { processingFormat }
    var inputSource: InputSource { (try? InputSource(for: url)) ?? InputSource(data: Data()) }
    var length: AVAudioFramePosition { Int64(renderer.program.frames) }
    var position: AVAudioFramePosition { Int64(renderer.position) }
    private(set) var isOpen = true
    var decodingIsLossless: Bool { false }
    var supportsSeeking: Bool { true }
    var properties: [AudioDecodingPropertiesKey: Any] { [:] }
    var name: String { "IAMF · mix \(renderer.mix.id) · \(output.name) speaker render" }
    var tags: [String: String] { renderer.program.tags.merging(renderer.mix.tags) { outer, _ in outer } }
    var presentations: [IAMFPresentation] {
        renderer.program.mixes.map { mix in
            IAMFPresentation(id: mix.id, labels: mix.labels, tags: mix.tags, loudness: mix.submixes.map { sub in
                sub.layouts.map { info in
                    IAMFPresentation.Loudness(system: info.system, integratedLUFS: Double(info.integrated) / 256,
                                              peakDBFS: Double(info.peak) / 256, truePeakDBTP: info.truePeak.map { Double($0) / 256 })
                }
            })
        }
    }

    init(_ url: URL, output requested: IAMFOutput?, mixID: Int?) throws {
        self.url = url
        requestedMixID = mixID
        // Only the index stays in memory. Packets are read as they are decoded.
        let program = try IAMFProgram(IAMFFileBytes(url))
        let declared = program.mixes.filter { mixID == nil || $0.id == mixID }
            .flatMap(\.submixes).flatMap(\.layouts).compactMap { IAMFOutput(rawValue: $0.system) }
        let selected = requested ?? declared.max { $0.roles.count < $1.roles.count } ?? .stereo
        output = selected
        permutation = selected.permutation
        renderer = try IAMFRenderer(program, output: selected.rawValue, mixID: mixID)
        let labels = selected.roles.map(\.channelLabel)
        guard let layout = ChannelLayouts.layout(labels: labels) else { throw IAMFError("Unknown speaker labels") }
        processingFormat = AVAudioFormat(standardFormatWithSampleRate: Double(program.rate), channelLayout: layout)
        let codecs = renderer.mix.submixes.flatMap(\.elements).compactMap { track in
            program.elements[track.id].flatMap { program.codecs[$0.codec] }
        }
        let lossy = codecs.contains(where: \.lossy)
        let names = Set(codecs.map(\.name)).sorted().joined(separator: " + ")
        format = SourceFormat(encoding: lossy ? .lossy : .pcm, codec: "Eclipsa Audio (IAMF) · \(names)",
                              sampleRate: Double(program.rate), bitDepth: lossy ? nil : codecs.map(\.bits).max(),
                              channels: labels.count, channelLabels: labels)
        super.init()
    }

    func open() throws { try requireIAMF(isOpen, "Decoder closed") }
    func close() throws { isOpen = false }
    func seek(to frame: AVAudioFramePosition) throws {
        try open()
        try renderer.seek(Int(frame))
    }

    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { throw IAMFError("Expected PCM buffer") }
        try decode(into: pcm, length: pcm.frameCapacity)
    }

    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        buffer.frameLength = 0
        try open()
        guard buffer.format == processingFormat, let planes = buffer.floatChannelData else { throw IAMFError("PCM layout mismatch") }
        let block = try renderer.read(Int(min(4096, length, buffer.frameCapacity)))
        guard let count = block.first?.count, count > 0 else { return }
        for (channel, source) in permutation.enumerated() {
            block[source].withUnsafeBufferPointer { planes[channel].update(from: $0.baseAddress!, count: count) }
        }
        buffer.frameLength = AVAudioFrameCount(count)
    }
}

public struct IAMFPresentation: Sendable {
    public struct Loudness: Sendable {
        public let system: Int
        public let integratedLUFS, peakDBFS: Double
        public let truePeakDBTP: Double?
    }
    public let id: Int
    public let labels: [String]
    public let tags: [String: String]
    public let loudness: [[Loudness]]
}

extension SourceInspector {
    public static func isIAMF(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "iamf" || (["m4a", "mp4", "m4b", "m4v", "mov"].contains(ext) && MP4.audioSampleEntry(url) == "iamf")
    }

    public static func iamfInspection(_ url: URL) throws -> (format: SourceFormat, duration: Double, tags: [String: String]) {
        let decoder = try IAMFDecoder(url, output: nil, mixID: nil)
        return (decoder.format, Double(decoder.length) / decoder.format.sampleRate, decoder.tags)
    }

    public static func iamfPresentations(_ url: URL) throws -> [IAMFPresentation] {
        try IAMFDecoder(url, output: nil, mixID: nil).presentations
    }
}
