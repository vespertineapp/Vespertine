//
// Vespertine: the badge of Atmos in TrueHD names what is heard, the objects or the channel mix.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
@testable import VespertineAudio
@testable import VespertineLibrary

@Suite("Atmos in TrueHD is marked for what is heard")
struct HeardMixMarkTests {
    @Test("Objects rendered here, the channel mix chosen or after damage, and the bed alone each have their own carrier")
    func trueHD() throws {
        var track = Track.stub(path: "/m/03.thd")
        track.codec = "Dolby Atmos (TrueHD)"; track.isLossless = true; track.bitDepth = 24; track.sampleRate = 48_000
        // The player renders the objects: 12 channels, with the 7.1 channel mix beside them.
        var rendered = SourceFormat(encoding: .pcm, codec: "Dolby Atmos (TrueHD)", sampleRate: 48_000, bitDepth: nil, channels: 12)
        rendered.bedChannels = 8
        #expect(FormatMark.playing(track, source: rendered)?.carrier == "TrueHD")
        #expect(FormatMark.playing(track, source: rendered, channelMixHeard: true)?.carrier == "TrueHD bed")
        // Objects off: FFmpeg decodes the 7.1 bed, untouched.
        let bed = SourceFormat(encoding: .pcm, codec: "Dolby Atmos (TrueHD)", sampleRate: 48_000, bitDepth: 24, channels: 8)
        #expect(FormatMark.playing(track, source: bed)?.carrier == "TrueHD bed · lossless")
        #expect(FormatMark.playing(track, source: rendered)?.text == "DOLBY ATMOS")
    }
}
