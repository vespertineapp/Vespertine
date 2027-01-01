// Vespertine: AC-3 and E-AC-3 from the selected stream of a multiplexed file.
// SPDX-License-Identifier: GPL-3.0-or-later

import CVespertineDTS
import Foundation

/// Keep the compressed bytes, including dependent substreams and Atmos metadata. Use a
/// separate demuxer so metering and receiver reads cannot consume each other's packets.
final class ContainerDolbySource: DolbyFrameSource {
    private let decoder: FFmpegDecoder
    private var packet = [UInt8](repeating: 0, count: 65_536)
    private var offset = 0
    private var size = 0
    private var nextSample: Int64 = 0
    // A remux can start this track anywhere on the container clock. Uninterrupted
    // playback starts at the first packet, so seeks use that same audio origin.
    private var origin: Int64 = 0
    var totalSamples: Int64 { decoder.length }
    var sampleRate: Double { decoder.processingFormat.sampleRate }
    let isEnhanced: Bool

    init(url: URL, stream: Int?) throws {
        decoder = FFmpegDecoder(url: url, stream: stream)
        try decoder.open()
        let kind = BitstreamFormat(codec: decoder.describe.codec)
        guard kind == .ac3 || kind == .eac3 else { throw SourceOpenerError.unsupported(url) }
        isEnhanced = kind == .eac3
        guard try readPacket() else { throw DTSError.decoding }
        origin = nextSample
    }

    private func readPacket() throws -> Bool {
        guard let handle = decoder.rawHandle else { throw DTSError.decoding }
        var sample: Int64 = -1
        size = Int(nff_read_packet(handle, &packet, Int32(packet.count), &sample))
        offset = 0
        guard size >= 0 else { throw DTSError.decoding }
        if sample >= 0 { nextSample = sample }
        return size > 0
    }

    func next() throws -> DolbyFrames.Frame? {
        if offset == size, try !readPacket() { return nil }
        guard offset + 6 <= size, let frame = DolbyFrames.frame(in: packet, at: offset),
              offset + frame.bytes.count <= size, frame.isEnhanced == isEnhanced, frame.sampleRate == sampleRate
        else { throw DTSError.decoding }
        offset += frame.bytes.count
        return frame
    }

    func seek(toSample sample: Int64) throws -> Int64 {
        let preroll = max(0, sample - 1536)
        guard let handle = decoder.rawHandle, nff_seek_packets(handle, origin + min(preroll, Int64.max - origin)) else { throw DTSError.decoding }
        nextSample = origin
        guard try readPacket() else { throw DTSError.decoding }
        // Container timestamps can be rounded to milliseconds. Restore the audio block
        // boundary before counting frames from a sparse index entry.
        let unit: Int64 = isEnhanced ? 256 : 1536
        return (max(0, nextSample - origin) + unit / 2) / unit * unit
    }
}
