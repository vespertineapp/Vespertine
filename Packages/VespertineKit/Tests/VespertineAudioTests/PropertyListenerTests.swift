//
// Vespertine: a Core Audio property listener is gone once it is cancelled, and the volume relay doesn't pile them up.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreAudio
import Foundation
import Testing
@testable import VespertineAudio

/// On Core Audio's real system object, with no device opened or changed: the notices come from this test process
/// muting and unmuting its own input (`kAudioHardwarePropertyProcessInputMute`), which it never records from and puts
/// back afterwards. Skipped where the test process can't reach Core Audio (CI on a Mac in use, VESPERTINE_CI_NO_AUDIO=1).
@Suite("Core Audio property listeners", .serialized)
struct PropertyListenerTests {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let inputMute = AudioObjectPropertyAddress.global(kAudioHardwarePropertyProcessInputMute)
    static let reachable = ProcessInfo.processInfo.environment["VESPERTINE_CI_NO_AUDIO"] != "1"
        && HAL.isSettable(system, inputMute) && (try? HAL.get(system, inputMute, initial: UInt32(0))) != nil

    /// One notice to every listener on the property.
    private func notice() throws {
        let muted = try HAL.get(Self.system, Self.inputMute, initial: UInt32(0))
        try HAL.set(Self.system, Self.inputMute, UInt32(muted == 0 ? 1 : 0))
    }

    private func putBack(_ muted: UInt32) {
        if (try? HAL.get(Self.system, Self.inputMute, initial: UInt32(0))) != muted { try? HAL.set(Self.system, Self.inputMute, muted) }
    }

    /// Waits up to two seconds for `done`, then a little longer for anything that would come late.
    private func wait(until done: () -> Bool) {
        let end = Date().addingTimeInterval(2)
        while !done(), Date() < end { Thread.sleep(forTimeInterval: 0.01) }
        Thread.sleep(forTimeInterval: 0.2)
    }

    @Test("A cancelled listener hears nothing more and lets go of what it holds",
          .enabled(if: reachable, "needs Core Audio's system object"))
    func cancelled() throws {
        let original = try HAL.get(Self.system, Self.inputMute, initial: UInt32(0))
        defer { putBack(original) }
        let queue = DispatchQueue(label: "test.listener")
        let heard = Count()
        var held: Witness? = Witness()
        weak var witness: Witness? = held
        var listener: PropertyListener? = PropertyListener(Self.system, Self.inputMute, queue: queue) { [held] in
            _ = held
            heard.add()
        }
        #expect(listener != nil)
        held = nil
        try notice()
        wait { heard.value >= 1 }
        #expect(heard.value == 1, "one notice, one call")

        listener?.cancel()
        listener = nil
        queue.sync {}
        try notice()
        wait { heard.value > 1 }
        queue.sync {}
        #expect(heard.value == 1, "no call after the listener was cancelled")
        #expect(witness == nil, "what the listener captured is let go")
    }

    @Test("Listening again after each cancel leaves one listener",
          .enabled(if: reachable, "needs Core Audio's system object"))
    func relisten() throws {
        let original = try HAL.get(Self.system, Self.inputMute, initial: UInt32(0))
        defer { putBack(original) }
        let queue = DispatchQueue(label: "test.listener")
        let heard = Count()
        for _ in 0..<20 {
            PropertyListener(Self.system, Self.inputMute, queue: queue) { heard.add() }?.cancel()
        }
        let last = PropertyListener(Self.system, Self.inputMute, queue: queue) { heard.add() }
        try notice()
        wait { heard.value >= 1 }
        queue.sync {}
        #expect(heard.value == 1, "\(heard.value) calls for one notice")
        last?.cancel()
    }

    @Test("Device-list notices leave the volume relay's listeners as they were",
          .enabled(if: reachable, "needs Core Audio's system object"))
    func relayReattach() throws {
        let original = try HAL.get(Self.system, Self.inputMute, initial: UInt32(0))
        defer { putBack(original) }
        // A device ID no device has: the relay's listeners on the device are refused and it never relays, so the
        // only ones left are its two on the system object, the "device list" here being the input mute.
        let ids = Set(DeviceQuery.allDeviceIDs())
        let absent = try #require((AudioObjectID(0x7FFF_0000)...AudioObjectID(0x7FFF_00FF)).first { !ids.contains($0) })
        let relay = VolumeRelay(deviceList: Self.inputMute)
        relay.follow(absent)
        _ = relay.reattachCount()   // attached
        for n in 1...8 {
            try notice()
            wait { relay.reattachCount() >= n }
        }
        #expect(relay.reattachCount() == 8, "one reattach per notice, not one per listener piled up before it")
        relay.stop()
        try notice()
        wait { relay.reattachCount() > 8 }
        #expect(relay.reattachCount() == 8, "nothing listens once the relay has stopped")
    }
}

private final class Witness: Sendable {}

private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}
