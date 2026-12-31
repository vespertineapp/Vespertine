//
// Vespertine: counts what a thread's autorelease pool still holds, for the tests of code that reads or decodes on a thread
// draining no pool of its own.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
@testable import VespertineAudio

/// Counts the reads whose autoreleased buffers are still held. `FileHandle` hands its buffers out autoreleased, so `mark()`
/// leaves an object in the same pool at each read: with a pool per read only the last one is alive.
final class HeldReads: Sendable {
    private final class Buffer: NSObject {
        let held: HeldReads
        init(_ held: HeldReads) { self.held = held; super.init() }
        deinit { held.counts.withLock { $0.alive -= 1 } }
    }
    private let counts = Locked<(alive: Int, most: Int, reads: Int)>((0, 0, 0))
    var most: Int { counts.withLock { $0.most } }
    var reads: Int { counts.withLock { $0.reads } }

    /// Runs `body` with every read of a `PlaybackFile` marked.
    func during<T>(_ body: () throws -> T) rethrows -> T {
        try PlaybackFile.$onRead.withValue({ self.mark() }) { try body() }
    }

    /// Leaves an autoreleased object in the current pool, alive until that pool drains.
    func mark() {
        counts.withLock { $0.alive += 1; $0.reads += 1; $0.most = max($0.most, $0.alive) }
        _ = Unmanaged.passRetained(Buffer(self)).autorelease()
    }
}
