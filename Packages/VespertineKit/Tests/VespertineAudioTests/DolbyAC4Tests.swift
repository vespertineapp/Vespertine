//
// Vespertine: Dolby AC-4 files are named for what they are, not "not recognized".
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineAudio

@Suite("Dolby AC-4")
struct DolbyAC4Tests {
    /// An MP4 with an 'ac-4' track (immersive stereo, as Dolby's 2024 Atmos Music stereo masters are): a real container, frames that
    /// aren't decodable (scripts/make-ac4-fixture.py).
    private var stub: URL { Bundle.module.url(forResource: "dolby-ac4-ims-stub.mp4", withExtension: nil, subdirectory: "Fixtures")! }

    @Test("Opening it says it is Dolby AC-4 and that this Mac can't decode it")
    func openingNamesTheCodec() throws {
        let failure = #expect(throws: (any Error).self) { try SourceOpener.probe(stub) }
        let message = failure?.localizedDescription ?? ""
        #expect(message.contains("Dolby AC-4"), "\(message)")
        #expect(!message.contains("not recognized"), "\(message)")
    }

    @Test("AC-4 at 29.97, 59.94 or 119.88 fps, which the decoder has no output clock for, is refused with the rate named")
    func fractionalFrameRates() throws {
        var mp4 = try Data(contentsOf: stub)
        let dsi = try #require(mp4.range(of: Data("dac4".utf8))).upperBound
        #expect(DolbyAC4.frameRateIndex(at: stub) == 13)
        mp4[dsi + 1] = mp4[dsi + 1] & ~0x1E | 3 << 1
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try mp4.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let failure = #expect(throws: (any Error).self) { try SourceOpener.probe(url) }
        #expect(failure?.localizedDescription == "This file can't be played (Dolby AC-4 · 29.97 fps).")
        // A raw stream: the TOC after the sync word and size (bitstream_version 2, fs_index 1, frame_rate_index 8).
        let raw = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ac4")
        try Data([0xAC, 0x40, 0, 5, 0x80, 0x06, 0x30, 0xA5, 0xA5]).write(to: raw)
        defer { try? FileManager.default.removeItem(at: raw) }
        let rawFailure = #expect(throws: (any Error).self) { try SourceOpener.probe(raw) }
        #expect(rawFailure?.localizedDescription == "This file can't be played (Dolby AC-4 · 59.94 fps).")
        #expect(DolbyAC4.tocFrameRateIndex([0xAC, 0x41, 0xFF, 0xFF, 0, 0, 9, 0x80, 0x07, 0x70]) == 13)
        // 25 fps, which the decoder takes: the stub's frames are refused for what they are, without a rate.
        let other = #expect(throws: (any Error).self) { try SourceOpener.probe(stub) }
        #expect(other?.localizedDescription == "This file can't be played (Dolby AC-4).")
    }

    @Test("The first IMS presentation can be matched against a receiver codec declaration")
    func configuration() throws {
        #expect(DolbyAC4.codecParameter(at: stub) == "ac-4.02.02.00")
        let config = try #require(MP4.audioDescription(stub, configuration: true)?.dac4)
        for n in 0..<29 { #expect(DolbyAC4.codecParameter(config.prefix(n)) == nil) }
        var altered = config
        altered[12] = 1
        altered[14] = 0xfb
        #expect(DolbyAC4.codecParameter(altered) == "ac-4.02.01.03")
        altered[13] = 255
        #expect(DolbyAC4.codecParameter(altered) == nil)
    }

    @Test("Its format is reported as lossy Dolby AC-4, 48 kHz stereo, with no bit depth")
    func formatIsHonest() throws {
        let format = try #require(SourceInspector.undecodableFormat(stub))
        #expect(format.codec == "Dolby AC-4")
        #expect(format.encoding == .lossy)
        #expect(format.sampleRate == 48_000)
        #expect(format.channels == 2)
        #expect(format.bitDepth == nil)
    }

    @Test("Ordinary files are not mistaken for it", arguments: ["dolby-digital-plus-tones.m4a", "dolby-digital-tones.ac3", "dts-tones.mka"])
    func otherFilesAreNotAC4(name: String) throws {
        let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")!
        #expect(SourceInspector.undecodableFormat(url) == nil)
    }
}
