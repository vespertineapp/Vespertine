//
// Vespertine: what the player node's "played" call may let go of. AVFAudio calls a buffer's completion on its own queue
// (AVAudioPlayerNodeImpl.CompletionHandlerQueue). The pump holds itself for the length of that call; if the player was let go
// meanwhile, the pump is freed when the call returns, and with it the engine, which stops its node: on that queue, which
// libdispatch traps (dispatch_assert_queue_not; seen on a CI Mac, 31 Dec). So the sink must leave AVFAudio's queue before it
// calls the pump, and keep the calls in order. The engine here renders offline: nothing is heard.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

#if canImport(AVFAudio)
import AVFAudio
import Foundation
import Testing
@testable import VespertinePhonePlayer

/// Records the label of the queue its last release ran on.
private final class ReleaseProbe: @unchecked Sendable {
    private let report: ReleaseReport

    init(report: ReleaseReport) { self.report = report }

    deinit {
        report.note(String(cString: __dispatch_queue_get_label(nil)))
    }
}

/// Outlives the probe, to say where it went.
private final class ReleaseReport: @unchecked Sendable {
    private let lock = NSLock()
    private var label: String?

    func note(_ queue: String) { lock.withLock { label = queue } }
    /// The queue the probe was freed on, or nil while it hasn't been.
    var queue: String? { lock.withLock { label } }
}

private final class Order: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [Int] = []
    private var labels: Set<String> = []

    func add(_ index: Int) {
        let label = String(cString: __dispatch_queue_get_label(nil))
        lock.withLock {
            seen.append(index)
            labels.insert(label)
        }
    }

    var calls: [Int] { lock.withLock { seen } }
    var queues: Set<String> { lock.withLock { labels } }
}

/// The player's own state while a callback holds it: whether the call has come, and whether the test has let go yet.
private final class Handshake: @unchecked Sendable {
    private let lock = NSLock()
    private var arrived = false
    private let letGo = DispatchSemaphore(value: 0)

    /// In the callback: says it is here, then holds on until the owner has let go (bounded, so a failure can't hang the run).
    func arriveAndHold() {
        lock.withLock { arrived = true }
        _ = letGo.wait(timeout: .now() + 5)
    }

    var hasArrived: Bool { lock.withLock { arrived } }
    func release() { letGo.signal() }
}

@MainActor @Suite struct PlayerSinkCallbackQueue {
    private static let rate: Double = 44_100

    /// AVFAudio's own queues (the player node's is AVAudioPlayerNodeImpl.CompletionHandlerQueue).
    nonisolated private static func isAVFAudios(_ label: String) -> Bool { label.contains("AVAudio") }

    /// An engine rendering offline with a player node on it, playing.
    private static func playingNode() throws -> (AVAudioEngine, AVAudioPlayerNode, AVAudioFormat) {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try engine.start()
        node.play()
        return (engine, node, format)
    }

    private static func silence(_ format: AVAudioFormat, frames: AVAudioFrameCount) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        return buffer
    }

    /// Renders a little at a time until `condition` holds: AVFAudio calls a buffer's completion a moment after the render
    /// that used it up, on its own queue. Counted, not timed (as in PhonePlayerTests).
    private static func render(_ engine: AVAudioEngine, until condition: () -> Bool) async throws {
        let out = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)!
        var looks = 0
        while !condition() {
            if looks == 500 { Issue.record("the condition never held"); return }
            looks += 1
            if engine.isRunning {
                let status: AVAudioEngineManualRenderingStatus = try engine.renderOffline(512, to: out)
                if status != .success { Issue.record("rendering stopped: \(status.rawValue)") }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// As in the crash: the callback holds the pump (a weak reference made strong for the call), the owner lets go while it
    /// runs, and the last release is the callback's own. It must not be on AVFAudio's queue.
    @Test func whatThePlayedCallHoldsIsNotFreedOnAVFAudiosQueue() async throws {
        let (engine, node, format) = try Self.playingNode()
        defer { engine.stop() }
        let sink = NodeSink(node: node, completion: .dataRendered)
        let report = ReleaseReport()
        var owner: ReleaseProbe? = ReleaseProbe(report: report)
        let handshake = Handshake()
        sink.schedule(Self.silence(format, frames: 1_024)) { [weak owner] in
            guard let held = owner else { return }
            withExtendedLifetime(held) { handshake.arriveAndHold() }
        }
        try await Self.render(engine) { handshake.hasArrived }
        owner = nil
        handshake.release()
        try await Self.render(engine) { report.queue != nil }
        let queue = report.queue
        #expect(queue.map(Self.isAVFAudios) == false, "freed on \(queue ?? "?")")
    }

    /// Leaving AVFAudio's queue keeps the calls in the order the buffers were queued, all on one queue of the sink's own.
    @Test func playedCallsComeInOrderOnTheSinksOwnQueue() async throws {
        let (engine, node, format) = try Self.playingNode()
        defer { engine.stop() }
        let sink = NodeSink(node: node, completion: .dataRendered)
        let order = Order()
        let count = 12
        for index in 0..<count {
            sink.schedule(Self.silence(format, frames: 512)) { order.add(index) }
        }
        try await Self.render(engine) { order.calls.count == count }
        #expect(order.calls == Array(0..<count))
        #expect(order.queues.count == 1 && !order.queues.contains(where: Self.isAVFAudios), "called on \(order.queues)")
    }

    /// A stop calls what is still queued (AVFAudio's rule, newest first: they are stale, and the pump tells them apart by
    /// generation); those calls leave its queue too, each once.
    @Test func callsAStopMakesAreDeliveredOffAVFAudiosQueueToo() async throws {
        let (engine, node, format) = try Self.playingNode()
        defer { engine.stop() }
        let sink = NodeSink(node: node, completion: .dataRendered)
        let order = Order()
        for index in 0..<3 {
            sink.schedule(Self.silence(format, frames: 44_100)) { order.add(index) }
        }
        sink.stop()
        try await Self.render(engine) { order.calls.count == 3 }
        #expect(order.calls.sorted() == [0, 1, 2], "called \(order.calls)")
        #expect(order.queues.count == 1 && !order.queues.contains(where: Self.isAVFAudios), "called on \(order.queues)")
    }
}
#endif
