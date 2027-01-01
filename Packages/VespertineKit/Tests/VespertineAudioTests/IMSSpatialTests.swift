// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Experimental IMS spatial estimate")
struct IMSSpatialTests {
    @Test("Only a complete labelled 9.1.6 speaker set enables wide rendering")
    func selection() {
        let full = ImmersiveLayout.surround916.roles
        #expect(ImmersiveLayout.matching(full.reversed()) == .surround916)
        for i in full.indices {
            var missing = full
            missing[i] = full[(i + 1) % full.count]
            #expect(ImmersiveLayout.matching(missing) == .surround714)
        }
    }

    @Test("The estimate never replaces a real A-JOC scene")
    func scene() throws {
        let url = try #require(Bundle.module.url(forResource: "ajoc-move.ac4", withExtension: nil, subdirectory: "Fixtures/Formats"))
        let source = try SourceOpener.probe(url, estimateIMS: true)
        #expect(source.format.codec == DolbyAC4.objectCodec)
        #expect(source.decoderName.contains("A-JOC · 7.1.4 object render"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VESPERTINE_IMS_DIR"] != nil))
    func verifyIMS() async throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VESPERTINE_IMS_DIR"]!)
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "m4a" && !$0.lastPathComponent.hasPrefix(".") }
        try #require(!files.isEmpty)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (i, url) in files.enumerated() {
                if i >= 4 { try await group.next() }
                group.addTask {
                    try Self.verify(url, layout: .surround714)
                    try Self.verify(url, layout: .surround916)
                }
            }
            try await group.waitForAll()
        }
    }

    private static func verify(_ url: URL, layout: ImmersiveLayout) throws {
        let channels = layout.roles.count
        let stereo = AC4Decoder(url: url)
        let estimate = AC4Decoder(url: url, estimateIMS: true, sceneLayout: layout)
        try stereo.open()
        try estimate.open()
        try #require(stereo.processingFormat.channelCount == 2 && estimate.processingFormat.channelCount == channels)
        try #require(estimate.length == stereo.length && estimate.ims == 3)
        let pair = try #require(AVAudioPCMBuffer(pcmFormat: stereo.processingFormat, frameCapacity: 4096))
        let scene = try #require(AVAudioPCMBuffer(pcmFormat: estimate.processingFormat, frameCapacity: 4096))
        var reference: [[Float]] = []
        let midpoint = estimate.length / 8192 * 4096
        var foldError: Float = 0
        var height: Float = 0
        repeat {
            let start = estimate.position
            try stereo.decode(into: pair)
            try estimate.decode(into: scene)
            try #require(pair.frameLength == scene.frameLength)
            let p = scene.floatChannelData!
            let n = Int(scene.frameLength)
            if start == midpoint {
                reference = (0..<channels).map { Array(UnsafeBufferPointer(start: p[$0], count: n)) }
            }
            for i in 0..<n {
                for c in 0..<2 {
                    var ambient = p[4+c][i] + p[6+c][i] + p[8+c][i] + p[10+c][i]
                    if layout.wide { ambient += p[12+c][i] + p[14+c][i] }
                    let fold = p[c][i] + (p[2][i] + ambient) * Float(0.5).squareRoot()
                    foldError = max(foldError, abs(fold - pair.floatChannelData![c][i]))
                    height = max(height, abs(p[8+c][i]), abs(p[10+c][i]))
                }
                if p[3][i] != 0 { Issue.record("Unwanted LFE"); return }
            }
        } while scene.frameLength > 0
        #expect(estimate.position == estimate.length)
        try #require(reference.count == channels)
        try estimate.seek(to: midpoint)
        try estimate.decode(into: scene)
        var delta: Float = 0
        for c in 0..<channels {
            try #require(reference[c].count == Int(scene.frameLength))
            for i in reference[c].indices { delta = max(delta, abs(reference[c][i] - scene.floatChannelData![c][i])) }
        }
        print("IMS \(layout.rawValue) frames \(estimate.length) height \(height) fold error \(foldError) seek delta \(delta)")
        #expect(foldError < 1e-6)
        #expect(delta < 1e-5)
    }
}
