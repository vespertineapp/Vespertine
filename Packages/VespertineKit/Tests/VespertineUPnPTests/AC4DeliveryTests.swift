// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
import VespertineAudio
@testable import VespertineUPnP

@Suite("AC-4 delivery to network renderers", .serialized)
struct AC4DeliveryTests {
    static let stub = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("VespertineAudioTests/Fixtures/dolby-ac4-ims-stub.mp4")

    @Test("The receiver must name the codec and take the original file without processing")
    func decisions() throws {
        let item = PlayableItem(url: Self.stub)
        var f = try #require(DolbyAC4.format(of: Self.stub))
        f.codec = DolbyAC4.channelCodec
        func plan(_ mime: String, settings: RendererSettings = .init(), song: PlayableItem? = nil, limits: StreamLimits? = nil) -> RendererModeDecision {
            let caps = RendererCapabilities.parse(sink: "http-get:*:\(mime):*,http-get:*:audio/flac:*")
            let song = song ?? item
            return RendererMode.decide(item: song, url: song.url, source: f, settings: settings, capabilities: caps, limits: limits)
        }
        let exact = "audio/mp4; codecs=ac-4.02.02.00"
        #expect(plan(exact) == .passThrough(mime: exact))
        #expect(plan("audio/mp4; codecs=\"AC-4\"") == .passThrough(mime: "audio/mp4; codecs=ac-4"))
        for mime in ["audio/*", "*", "audio/mp4", "audio/ac4", "audio/mp4;codecs=ac-4.02.01.03",
                     "audio/mp4;codecs=ac-4;rate=44100", "audio/mp4;codecs=ac-4;channels=1",
                     "audio/mp4;codecs=ac-4x", "audio/mp4;codecs=ac-4;codecs=aac"] {
            #expect(plan(mime) == .processed([.format]))
        }
        #expect(plan(exact, settings: .init(digitalVolumeDB: -3)) == .processed([.volume]))
        #expect(plan(exact, song: PlayableItem(url: Self.stub, regionStartFrame: 120)) == .processed([.format]))
        #expect(plan(exact, limits: .sonos) == .processed([.format]))
        let raw = PlayableItem(url: URL(fileURLWithPath: "/music/sample.ac4"))
        #expect(plan("audio/ac4", song: raw) == .passThrough(mime: "audio/ac4"))
        #expect(plan(exact, song: raw) == .processed([.format]))
    }

    @Test("The player fetches the unmodified MP4 even if the Mac cannot decode the presentation")
    func delivery() async throws {
        // Synthetic placeholder packets test transport only. They cannot be decoded locally.
        try await send(Self.stub, type: "audio/mp4;codecs=ac-4.02.02.00")
    }

    private var scene: URL {
        Self.stub.deletingLastPathComponent().appendingPathComponent("Formats/ajoc-move.ac4")
    }

    @Test("A player with explicit AC-4 support gets the complete A-JOC scene")
    func rawScene() async throws {
        try await send(scene, type: "audio/ac4")
    }

    @Test("Render A-JOC and JOC into a FLAC width the player takes", arguments: [2, 6, 8], ["ajoc-move.ac4", "joc-714.ec3"])
    func renderedScene(width: Int, filename: String) async throws {
        let scene = self.scene.deletingLastPathComponent().appendingPathComponent(filename)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fake = try await FakeRenderer(kind: .av(setNext: true))
        fake.sink = width == 2 ? "http-get:*:audio/flac:*" : "http-get:*:audio/flac;channels=\(width):*"
        let media = MediaServer()
        try await media.start()
        defer { media.stop(); fake.stop() }
        let device = try await RendererDevice.load(location: fake.location)
        let playback = RendererPlayback(renderer: device, transport: try device.makeTransport(), media: media,
                                        processed: ProcessedStreamMaker(directory: directory), pollInterval: 0.05)
        defer { playback.shutdown() }
        let events = EventLog()
        playback.eventHandler = { events.add($0) }
        playback.play(PlayableItem(url: scene))
        try #require(await events.wait(for: "started"))
        let uri = try #require(fake.currentURI)
        let bytes = try #require(await fake.fetched(uri))
        let file = directory.appendingPathComponent("received.flac")
        try bytes.write(to: file)
        let samples = try flacSamples(file)
        #expect(samples.count == width * (filename.hasSuffix(".ac4") ? 30_720 : 38_400))
        #expect(samples.contains { $0 != 0 })
        let render = try NetworkRender(item: PlayableItem(url: scene), url: scene, equalizer: nil, roomCorrection: nil,
                                       digitalVolumeDB: nil, target: .fixed(sampleRate: 48_000, channels: width))
        let expected = renderAll(render)
        try #require(expected.count == samples.count)
        // FLAC puts the back pair before the side pair. The engine uses MPEG speaker order.
        let order = width == 8 ? [0, 1, 2, 3, 6, 7, 4, 5] : Array(0..<width)
        let matches = samples.indices.allSatisfy { i in
            samples[i] == expected[i - i % width + order[i % width]]
        }
        #expect(matches)
        let stage = try #require(playback.snapshot.signalPath?.renderer)
        #expect(stage.sentCodec == "FLAC" && stage.sentBitDepth == 24)
        #expect(stage.processing.contains(.downmix))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VESPERTINE_AC4_NETWORK_FILE"] != nil))
    func localFile() async throws {
        let file = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VESPERTINE_AC4_NETWORK_FILE"]!)
        let source = try SourceDescription.describe(PlayableItem(url: file), url: file)
        let profile = try #require(source.format.ac4CodecParameter)
        try await send(file, type: "audio/mp4;codecs=\(profile)")
    }

    private func send(_ file: URL, type: String) async throws {
        let fake = try await FakeRenderer(kind: .av(setNext: true))
        fake.sink = "http-get:*:\(type):*"
        let media = MediaServer()
        try await media.start()
        defer { media.stop(); fake.stop() }
        let device = try await RendererDevice.load(location: fake.location)
        let playback = RendererPlayback(renderer: device, transport: try device.makeTransport(), media: media, pollInterval: 0.05)
        defer { playback.shutdown() }
        let events = EventLog()
        playback.eventHandler = { events.add($0) }
        playback.play(PlayableItem(url: file))
        try #require(await events.wait(for: "started"))
        let uri = try #require(fake.currentURI)
        let bytes = try #require(await fake.fetched(uri))
        let expected = try Data(contentsOf: file)
        #expect(bytes == expected)
        let path = try #require(playback.snapshot.signalPath)
        #expect(path.renderer?.sentCodec == "Dolby AC-4")
        #expect(path.renderer?.passesThrough == true)
        #expect(path.source.encoding == .lossy && !path.isBitPerfect)
    }
}
