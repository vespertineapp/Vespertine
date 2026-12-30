// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("ADM common speaker definitions")
struct ADMTrackTests {
    /// One impulse per track. Write the CHNA records backwards to separate record order,
    /// one-based track index and speaker identity. The metadata follows the audio.
    private func wave(_ type: String, _ ids: [Int], pack: Int = 3, xml: String? = nil, duplicate: Bool = false) -> Data {
        func le<T: FixedWidthInteger>(_ n: T) -> Data { withUnsafeBytes(of: n.littleEndian) { Data($0) } }
        func text(_ s: String) -> Data { Data(s.utf8) }
        func chunk(_ id: String, _ bytes: Data) -> Data {
            text(id) + le(UInt32(bytes.count)) + bytes + Data(count: bytes.count & 1)
        }
        let n = ids.count
        var map = le(UInt16(n)) + le(UInt16(n))
        var audio = Data()
        for i in ids.indices {
            for j in ids.indices { audio += le(Int16(i == j ? 8192 : 0)) }
        }
        for i in ids.indices.reversed() {
            map += le(UInt16(duplicate ? 1 : i + 1))
            map += text(String(format: "ATU_%08X", i + 1))
            map += text(String(format: type == "RIFF" ? "AT_0001%04x_01" : "AC_0001%04X_00", ids[i]))
            map += text(String(format: "AP_0001%04X", pack))
            map.append(0)
        }
        var fmt = le(UInt16(1)) + le(UInt16(n)) + le(UInt32(48_000))
        fmt += le(UInt32(96_000 * n)) + le(UInt16(2 * n)) + le(UInt16(16))
        var body = chunk("fmt ", fmt)
        body += text("data") + le(type == "RIFF" ? UInt32(audio.count) : UInt32.max) + audio
        body += chunk("chna", map)
        if let xml { body += chunk("axml", text(xml)) }
        if type != "RIFF" {
            let sizes = le(UInt64(body.count + 40)) + le(UInt64(audio.count)) + le(UInt64(n)) + le(UInt32(0))
            body = chunk("ds64", sizes) + body
        }
        return text(type) + le(type == "RIFF" ? UInt32(body.count + 4) : UInt32.max) + text("WAVE") + body
    }

    @Test("CHNA DirectSpeakers binds each permuted track to its physical role", arguments: ["RIFF", "RF64", "BW64"])
    func direct(_ type: String) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + (type == "BW64" ? ".bw64" : ".wav"))
        defer { try? FileManager.default.removeItem(at: url) }
        try wave(type, [4, 3, 2, 1, 6, 5]).write(to: url)
        let probe = try SourceOpener.probe(url)
        try #require(probe.format.codec == "ADM DirectSpeakers")
        let roles: [SpeakerRole] = [.lfe, .center, .frontRight, .frontLeft, .sideRight, .sideLeft]
        #expect(probe.format.channelLabels == roles.map(\.channelLabel))
        let decoder = try SourceOpener.pcmDecoder(for: url)
        let b = try #require(AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 8))
        try decoder.decode(into: b)
        try #require(b.frameLength == 6)
        for i in 0..<6 {
            for j in 0..<6 { #expect(b.floatChannelData![j][i] == (i == j ? 0.25 : 0)) }
        }
        try decoder.seek(to: 3)
        try decoder.decode(into: b)
        #expect(b.frameLength == 3 && b.floatChannelData![3][0] == 0.25)
    }

    @Test("Common 7.1.4 identifiers preserve rear and upper speakers")
    func heights() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try wave("RIFF", [1, 2, 3, 4, 28, 29, 10, 11, 34, 35, 30, 31], pack: 23).write(to: url)
        let source = try SourceOpener.probe(url)
        #expect(source.format.channelLabels == ImmersiveLayout.surround714.roles.map(\.channelLabel))
    }

    @Test("Object metadata, duplicate indices, incomplete packs and unknown mappings never become raw stems")
    func refuse() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let ids = Array(1...6)
        for wave in [wave("RIFF", ids, xml: "<audioFormatExtended><audioObject/></audioFormatExtended>"),
                     wave("RIFF", ids, duplicate: true), wave("RIFF", [1, 2, 3, 4, 5, 5]),
                     wave("RIFF", ids, pack: 5), wave("RIFF", ids, pack: 0x1001)] {
            try wave.write(to: url)
            #expect(throws: (any Error).self) { try SourceOpener.probe(url) }
        }
    }
}
