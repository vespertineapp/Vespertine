//
// Vespertine: a CUE track whose decoder ends a few frames before the length the file states. SFBAudioRegionDecoder 0.14.0 asks
// the decoder for the rest of the region for ever once it answers with no frames and no error: the song never ended, and the
// engine thread, inside that call, never got to a Stop. Each file here is split as a two-track CUE sheet is (the second track
// starts at 00:00:30, 0.4 s, and runs to the stated end), intact and cut short.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import CVespertineRT
import Foundation
import SFBAudioEngine
import Testing
@testable import VespertineAudio

@Suite("A CUE track ends where its file's audio does")
struct RegionEndTests {
    static let files = ["truehd-tones.thd", "dts-tones.dts", "dts-cd-tones.wav", "Formats/gapless.m4a", "Formats/aac-stereo.mkv", "Formats/gapless.mp3",
                        "Formats/mp3-stereo.mka", "Formats/opus-51.mka", "Formats/opus-51.webm", "Formats/gapless.opus",
                        "Formats/vorbis-stereo.webm", "Formats/vorbis-stereo.ogg", "Formats/stereo24.flac"]
    /// Threads still inside a decode call that never returned (a failing run): kept, so nothing they use is freed under them.
    static let stuck = Locked<[AnyObject]>([])

    static func url(_ name: String) -> URL {
        Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")!
    }

    /// A copy of `name` with only the first `fraction` of its bytes, as a file cut short by a failed copy.
    static func truncated(_ name: String, fraction: Double) throws -> URL {
        let data = try Data(contentsOf: url(name))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("region-end-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let out = directory.appendingPathComponent((name as NSString).lastPathComponent)
        try data.prefix(Int(Double(data.count) * fraction)).write(to: out)
        return out
    }

    struct Read: Sendable { var frames = 0; var failed = false; var tail: [Float] = [] }

    /// Every frame `decoder` gives until it gives none or fails, on a thread of its own; nil when that hasn't ended in `seconds`.
    static func readAll(_ decoder: PCMDecoding, seconds: Double = 20) -> Read? {
        final class Box: @unchecked Sendable { var read = Read(); let decoder: PCMDecoding; init(_ d: PCMDecoding) { decoder = d } }
        let box = Box(decoder)
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            let format = box.decoder.processingFormat
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
            var tail: [Float] = []
            while box.read.frames < 50_000_000 {
                do { try box.decoder.decode(into: buffer, length: 4096) } catch { box.read.failed = true; break }
                let n = Int(buffer.frameLength)
                if n == 0 { break }
                box.read.frames += n
                if let data = buffer.floatChannelData?[0] { tail = Array((tail + UnsafeBufferPointer(start: data, count: n)).suffix(1024)) }
            }
            box.read.tail = tail
            done.signal()
        }
        thread.start()
        guard done.wait(timeout: .now() + seconds) == .success else {
            stuck.withLock { $0.append(thread); $0.append(box) }
            return nil
        }
        return box.read
    }

    /// The file's own frames for a frame of the decoder's (CUE offsets are in the file's frames).
    static func sourceFrames(_ frames: Int64, of url: URL, decoder: PCMDecoding) throws -> Int64 {
        let probed = try SourceOpener.probe(url)
        return Int64((Double(frames) * probed.format.sampleRate / decoder.processingFormat.sampleRate).rounded())
    }

    /// Track 1 (0 to 0.4 s) and track 2 (0.4 s to the stated end) of `url` against the whole file.
    func checkTwoTracks(_ url: URL, name: String) throws {
        let whole = try SourceOpener.pcmDecoder(for: url)
        let stated = whole.length
        let rate = try SourceOpener.probe(url).format.sampleRate
        guard let all = Self.readAll(whole) else { Issue.record("\(name): the whole file never ended"); return }
        let split = Int64(rate * 0.4)
        let end = try Self.sourceFrames(stated, of: url, decoder: whole)
        let front = try SourceOpener.pcmDecoder(for: url, item: PlayableItem(url: url, regionStartFrame: 0, regionFrameLength: split))
        let back = try SourceOpener.pcmDecoder(for: url, item: PlayableItem(url: url, regionStartFrame: split, regionFrameLength: end - split))
        let backLength = back.length
        guard let one = Self.readAll(front) else { Issue.record("\(name): track 1 never ended"); return }
        guard let two = Self.readAll(back) else { Issue.record("\(name): track 2 never ended (stated \(stated), decoded \(all.frames))"); return }
        if all.failed {
            // A file whose own decode fails at the damage: its last track fails or ends there too, never later.
            #expect(one.frames + two.frames <= all.frames + 4096, "\(name): \(one.frames) + \(two.frames) of \(all.frames)")
            return
        }
        #expect(!one.failed && !two.failed, "\(name): a track failed")
        // Track 2 keeps every frame the file's own decoder gives from its start, to the real end.
        let plain = try SourceOpener.pcmDecoder(for: url)
        try plain.seek(to: split)
        let rest = try #require(Self.readAll(plain))
        #expect(two.frames == rest.frames, "\(name): track 2 has \(two.frames) frames, the decoder from its start \(rest.frames)")
        if rest.frames == all.frames - Int(split) {
            #expect(one.frames + two.frames == all.frames, "\(name): \(one.frames) + \(two.frames) frames, the whole file \(all.frames) (stated \(stated))")
        } else {
            // The decoder's own seek lands a few frames off (FFmpeg's Matroska and WebM demuxing; Core Audio's on an MP4 cut
            // short): the same with or without a CUE region, and not what this suite is about.
            withKnownIssue("\(name): seeking the file's own decoder to \(split) gives \(rest.frames) frames, not \(all.frames - Int(split))") {
                #expect(one.frames + two.frames == all.frames)
            }
        }
        // The last frames of the file are the last frames of track 2.
        let n = min(two.tail.count, all.tail.count)
        let diff = zip(two.tail.suffix(n), all.tail.suffix(n)).map { abs($0 - $1) }.max() ?? 0
        #expect(diff < 0.001, "\(name): track 2's end differs from the file's by \(diff)")
        // Its length is still the stated one; and it can be played again from its start (as the plain decoder can from the
        // same place, after its end), or from near its end.
        #expect(back.length == backLength && backLength == end - split)
        try back.seek(to: 0)
        try plain.seek(to: split)
        #expect(Self.readAll(back)?.frames == Self.readAll(plain)?.frames, "\(name): track 2 played again")
        try back.seek(to: max(0, Int64(two.frames) - 1000))
        let again = Self.readAll(back)
        #expect(again != nil && again!.frames <= 1000 + 4096, "\(name): track 2 from near its end")
    }

    @Test("Track 2 of an intact file ends in time, with the file's frames", arguments: RegionEndTests.files)
    func intact(_ name: String) throws {
        try checkTwoTracks(Self.url(name), name: name)
    }

    @Test("Track 2 of a file cut short ends in time, with the frames there are", arguments: RegionEndTests.files)
    func truncatedFile(_ name: String) throws {
        let url = try Self.truncated(name, fraction: 0.7)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        guard (try? SourceOpener.pcmDecoder(for: url)) != nil else { return }   // a file that no longer opens isn't a CUE track's problem
        do { try checkTwoTracks(url, name: "\(name) (cut short)") } catch SourceOpenerError.invalidRegion {
            // What's left says it holds no audio: the track is refused, as before.
        }
    }

    @Test("Stop is taken at the end of a CUE track whose decoder ends early")
    func stopNearTheEnd() throws {
        let url = Self.url("truehd-tones.thd")
        let whole = try SourceOpener.pcmDecoder(for: url)
        let rate = try SourceOpener.probe(url).format.sampleRate
        let split = Int64(rate * 0.4)
        let end = try Self.sourceFrames(whole.length, of: url, decoder: whole)
        let device = OutputDevice(id: 4260, uid: "sim-region", name: "Simulated output", manufacturer: "", modelUID: nil, transport: .usb,
                                  nominalSampleRate: 48_000,
                                  capabilities: DeviceCapabilities(sampleRates: [44_100, 48_000, 96_000], physicalFormats: [], outputChannels: 2, supportsDoP: false),
                                  hasHardwareVolume: false, isDefault: false)
        let engine = PlaybackEngine()
        engine.sessionFactory = { _, plan in try OutputSession(simulating: plan, rate: plan.deviceSampleRate) }
        engine.outputListing = { [device] }
        var settings = EngineSettings()
        settings.deviceUID = device.uid
        engine.update(settings: settings)
        engine.play(PlayableItem(url: url, regionStartFrame: split, regionFrameLength: end - split))
        let deadline = Date().addingTimeInterval(10)
        while engine.snapshot.state != .playing, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        #expect(engine.snapshot.state == .playing)
        // The track is under a second long: its decode reached the end long before now.
        Thread.sleep(forTimeInterval: 0.3)
        engine.stop()
        let taken = engine.waitForCommandsForTesting(timeout: 5)
        #expect(taken, "Stop was not taken")
        guard taken else { Self.stuck.withLock { $0.append(engine) }; return }
        let stopped = Date().addingTimeInterval(5)
        while engine.snapshot.state != .stopped, Date() < stopped { Thread.sleep(forTimeInterval: 0.01) }
        #expect(engine.snapshot.state == .stopped)
        engine.stopAndWait()
    }
}
