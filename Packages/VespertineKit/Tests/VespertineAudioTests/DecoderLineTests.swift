// Vespertine: tests for the decoder's line in the signal path as it is shown.
// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
@testable import VespertineAudio

@Suite("Decoder line")
struct DecoderLineTests {
    @Test("An object render's line keeps the decoder's and format's names and says what it renders to")
    func objectRender() {
        #expect(SignalPath.decoderLine("OpenJOC · E-AC-3 JOC · 7.1.4 object render") == "OpenJOC · E-AC-3 JOC · 7.1.4 object render")
        #expect(SignalPath.decoderLine("oadec · TrueHD · 7.1.4 object render") == "oadec · TrueHD · 7.1.4 object render")
        #expect(SignalPath.decoderLine("A-JOC · 5.1.2 object render") == "A-JOC · 5.1.2 object render")
    }

    @Test("Every other decoder's line is shown as the engine names it")
    func otherLines() {
        for line in ["libFLAC", "FFmpeg E-AC-3 · 5.1 · Channel mix", "MacinDecode AC-4 · channel PCM", "object render",
                     "IAMF · mix 42 · stereo speaker render", "Object audio was interrupted. Playing the channel bed.", ""] {
            #expect(SignalPath.decoderLine(line) == line)
        }
    }
}
