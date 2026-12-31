// SPDX-License-Identifier: GPL-3.0-or-later
import CVespertineDTS
import Foundation

/// Stateful per substream. The converter is pulled on the decode worker only.
final class IAMFPackets {
    let codec: IAMFCodec
    let channels: Int
    private var converter: OpaquePointer?

    init(_ codec: IAMFCodec, channels: Int) throws {
        self.codec = codec
        self.channels = channels
        if codec.name == "LPCM" { return }
        let type = codec.name == "Opus" ? NIAMF_OPUS : codec.name == "FLAC" ? NIAMF_FLAC : NIAMF_AAC
        converter = codec.cookie.withUnsafeBytes { raw in
            niamf_create(Int32(type), Int32(channels), Int32(codec.rate), Int32(codec.samples),
                         raw.bindMemory(to: UInt8.self).baseAddress, Int32(raw.count))
        }
        try requireIAMF(converter != nil, "Cannot initialize \(codec.name)")
    }

    deinit { niamf_destroy(converter) }

    func decode(_ packet: Data) throws -> [[Float]] {
        let n = codec.samples
        var planes = Array(repeating: [Float](repeating: 0, count: n), count: channels)
        if let converter {
            var buffer = [Float](repeating: 0, count: n * channels)
            let success = packet.withUnsafeBytes { raw in
                niamf_packet(converter, raw.bindMemory(to: UInt8.self).baseAddress!, Int32(raw.count), &buffer, Int32(n * channels))
            }
            try requireIAMF(success, "Invalid \(codec.name) audio packet")
            for c in 0..<channels { planes[c] = Array(buffer[c * n..<(c + 1) * n]) }
        } else {
            let bytes = codec.bits / 8
            let little = codec.little
            try requireIAMF(packet.count == bytes * channels * n, "PCM packet size")
            packet.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for c in 0..<channels {
                    for i in 0..<n {
                        let offset = (i * channels + c) * bytes
                        var word: UInt32 = 0
                        for b in 0..<bytes {
                            word = (word << 8) | UInt32(raw[offset + (little ? bytes - 1 - b : b)])
                        }
                        planes[c][i] = Float(Int32(bitPattern: word << (32 - codec.bits))) / 2147483648
                    }
                }
            }
        }
        return planes
    }
}
