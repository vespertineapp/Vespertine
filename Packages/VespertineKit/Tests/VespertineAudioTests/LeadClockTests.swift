// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VespertineAudio

struct LeadClockTests {
    @Test func missingUnits() throws {
        let frames = 40 * 240
        let input = TrueHDPackingTests.signal(.fullScale, frames: frames, channels: 6)
        var units = try TrueHDPackingTests.pack(input, rate: 48_000, channels: 6).units
        units.removeSubrange(48..<112)
        let url = TrueHDPackingTests.temporary("thd")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(units.joined()).write(to: url)
        let source = try FFmpegTrueHDSource(url: url)
        let lead = try #require(try TrueHDChannelLead(source: source, at: 40 * 32, gain: 1))
        let output = (0..<12).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: frames) }
        defer { for plane in output { plane.deallocate() } }
        let read = try lead.read(into: output, frames: frames)
        #expect(read == frames - 40 * 32)
        #expect((640..<3200).allSatisfy { output[0][$0] == 0 })
        #expect(abs(output[0][3200]) > 0.5)
        // A raw index counts only surviving units. A seek after the gap can land ahead of the render.
        if let later = try TrueHDChannelLead(source: source, at: 40 * 120, gain: 1) {
            #expect(try later.read(into: output, frames: frames) == frames - 40 * 120)
        }
    }
}
