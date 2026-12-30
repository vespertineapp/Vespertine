//
// Vespertine: the engine thread runs for as long as the app does, so what a pass of its loop autoreleases must be let go
// when that pass ends, not when the thread does (never).
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Cocoa and the frameworks under it hand back autoreleased strings, data and blocks from calls the engine makes on every
// pass (a song's probe, the converter, the device list). A thread drains its autorelease pool only when it ends; the engine's
// never does, so without a pool of its own around each pass, all of it stays in memory for as long as music plays.
//

import Foundation
import Testing
@testable import VespertineAudio

@Suite("Engine thread: autorelease pool")
struct EngineAutoreleaseTests {
    private final class Marker: NSObject {}
    private final class WeakMarker: @unchecked Sendable { weak var marker: Marker?; init(_ marker: Marker) { self.marker = marker } }

    @Test("What a pass of the engine's loop autoreleases is let go when the pass ends")
    func passDrainsItsPool() async throws {
        let seen = Locked<[WeakMarker]>([])
        let engine = PlaybackEngine()
        defer { engine.stopAndWait() }
        // Called on the engine thread, in the pass that handles a change of devices. The marker is autoreleased as an
        // Objective-C call would return it: its last reference is the pool's.
        engine.outputListing = {
            let marker = Marker()
            _ = Unmanaged.passRetained(marker).autorelease()
            seen.withLock { $0.append(WeakMarker(marker)) }
            return []
        }
        for _ in 0..<5 {
            engine.devicesChanged()
            #expect(engine.waitForCommandsForTesting(timeout: 10))
        }
        let made = seen.withLock { $0.count }
        #expect(made >= 5, "the engine thread never asked for the outputs: nothing was tested")
        // The pass that handled the last change ends a moment after the command that waited for it.
        var alive = made
        for _ in 0..<200 {
            alive = seen.withLock { $0.filter { $0.marker != nil }.count }
            if alive == 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(alive == 0, "\(alive) of \(made) autoreleased objects were still held by the engine thread's pool two seconds on")
    }
}
