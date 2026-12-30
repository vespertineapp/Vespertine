// Vespertine: Dolby AC-4 channel PCM, including the compatible stereo mix in IMS files.
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFAudio
import Foundation
import SFBAudioEngine
import CVespertineDTS

private let readAC4: VAC4ReadAt = { opaque, offset, bytes, count in
    let file = Unmanaged<PlaybackFile>.fromOpaque(opaque).takeUnretainedValue()
    do {
        if file.currentOffset() != offset { try file.seek(toOffset: offset) }
        guard let data = try file.read(upToCount: Int(count)) else { return 0 }
        data.copyBytes(to: bytes, count: data.count)
        return Int32(data.count)
    } catch { return -1 }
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
    private var file: PlaybackFile?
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

    init(url: URL, estimateIMS: Bool = false, sceneLayout: ImmersiveLayout = .surround714) {
        self.url = url
        self.estimateIMS = estimateIMS
        self.sceneLayout = sceneLayout
    }
    deinit { try? close() }

    func open() throws {
        guard !isOpen else { return }
        let reader = try PlaybackFile(forReadingFrom: url)
        let size = try reader.seekToEnd()
        var info = VAC4Format()
        let opened = vac4_open_scene(Unmanaged.passUnretained(reader).toOpaque(), readAC4, size, url.pathExtension.lowercased() == "ac4", estimateIMS, sceneLayout.wide, &info)
        guard let opened else { throw SourceOpenerError.undecodable(.ac4, url) }
        file = reader
        handle = opened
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

    func close() throws {
        if let handle { vac4_close(handle) }
        handle = nil
        try? file?.close()
        file = nil
    }

    func seek(to frame: AVAudioFramePosition) throws {
        guard let handle, frame >= 0, frame <= length, vac4_seek(handle, UInt64(frame)) else { throw DTSError.decoding }
        position = frame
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
        guard count >= 0 else { throw SourceOpenerError.undecodable(.ac4, url) }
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
    private let file: PlaybackFile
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
        guard factors != 0, let opened = vac4_carrier_open(Unmanaged.passUnretained(reader).toOpaque(),
            readAC4, size, url.pathExtension.lowercased() == "ac4", factors, &info) else { return nil }
        let rate = Double(info.baseRate * info.factor)
        guard rates.contains(rate), let format = AVAudioFormat(commonFormat: .pcmFormatInt16,
            sampleRate: rate, channels: 2, interleaved: true) else { vac4_carrier_close(opened); return nil }
        self.url = url
        file = reader
        handle = opened
        baseRate = Double(info.baseRate)
        length = Int64(info.length)
        processingFormat = format
    }

    deinit { try? close() }
    func open() throws { guard isOpen else { throw DTSError.decoding } }
    func close() throws {
        if let handle { vac4_carrier_close(handle); self.handle = nil; try file.close() }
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
