import Foundation
import Testing
@testable import VespertineAudio

/// A seek that another seek replaces while the song opens gives up its reads. The object renderer's open then fails, and the
/// song must not settle for a decoder without the objects: the engine keeps what it opened for the next seek, and the song
/// went on as 5.1 with no mix choice.
@Suite("A song opening for a replaced seek")
struct SceneOpenCancelTests {
    /// Opens `url` with the reads given up at each point of the open in turn: each gives up, or opens the object render.
    static func giveUpAnywhere(_ url: URL) throws {
        var checks = 0
        let whole = try NetworkPlaybackCache.cancellingReads(when: { () -> Bool in checks += 1; return false }) { () throws -> ProbedSource in
            try SourceOpener.probe(url)
        }
        #expect(whole.decoderName.contains("object render"))
        try #require(checks > 0)
        var settled: [String] = []
        for after in 0..<checks {
            var asked = 0
            do {
                let opened = try NetworkPlaybackCache.cancellingReads(when: { () -> Bool in asked += 1; return asked > after }) { () throws -> ProbedSource in
                    try SourceOpener.probe(url)
                }
                if !opened.decoderName.contains("object render") { settled.append("\(after): \(opened.decoderName)") }
            } catch {
                if !(error is CancellationError) { settled.append("\(after): \(error)") }
            }
        }
        #expect(settled.isEmpty, "\(settled.count) of \(checks): \(settled.prefix(3))")
    }

    @Test("Dolby Digital Plus Atmos gives up, rather than open without its objects")
    func jocGivesUp() throws {
        let url = try SceneMixTests.repeatedJOC(10)
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.giveUpAnywhere(url)
    }

    @Test("TrueHD Atmos gives up, rather than open its bed only", .disabled(if: SceneRegressionTests.objectsOff))
    func trueHDGivesUp() throws {
        try Self.giveUpAnywhere(try #require(TrueHDScene.url))
    }
}
