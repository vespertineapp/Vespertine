//
// Vespertine: the transport's hardware volume, with a serial queue in place of Core Audio.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import os
import Testing
import VespertineAudio
@testable import Vespertine

@Suite("Hardware volume during a drag") @MainActor
struct HardwareVolumeTests {
    private func waitUntil(_ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(done())
    }

    @Test("A read already on its way and per-channel notifications cannot rewind a drag")
    func staleRead() async throws {
        let hal = DispatchQueue(label: "test.volume.read")
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let volume = HardwareVolume(id: 1, hal: hal, read: { _ in
            reads.withLock { count in
                count += 1
                return count == 1 ? 0.1 : 0.31
            }
        }, write: { _, _ in })

        volume.refresh()
        hal.sync {} // The old reading is now waiting for the main queue.
        volume.set(0.314)
        for _ in 0..<100 { volume.refresh() }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(volume.level == 0.314)
        try await waitUntil { volume.level == 0.31 }
        #expect(reads.withLock { $0 } == 2)
    }

    @Test("A lower read during settling limits the next volume key")
    func knobDuringSettle() async throws {
        let device = OSAllocatedUnfairLock(initialState: Float(0.875))
        let volume = HardwareVolume(id: 1, hal: DispatchQueue(label: "test.volume.knob"),
                                    read: { _ in device.withLock { $0 } },
                                    write: { _, v in device.withLock { $0 = v } })
        volume.set(0.875)
        try await waitUntil { volume.stepLevel == 0.875 }
        device.withLock { $0 = 0.125 }
        volume.refresh()
        try await waitUntil { volume.stepLevel == 0.125 }
        let base = try #require(volume.stepLevel)
        #expect(VolumeControls.apply(.down, to: .init(level: Double(base))).level == 0.0625)
        #expect(VolumeControls.apply(.up, to: .init(level: Double(base))).level == 0.1875)
        volume.set(0.0625)
        #expect(volume.stepLevel == 0.0625)
    }

    @Test("A volume key held down keeps stepping while the device is slow")
    func heldKey() async throws {
        let hal = DispatchQueue(label: "test.volume.held")
        let device = OSAllocatedUnfairLock(initialState: Float(0.5))
        let volume = HardwareVolume(id: 1, hal: hal, read: { _ in device.withLock { $0 } },
                                    write: { _, v in device.withLock { $0 = v } })
        volume.refresh()
        try await waitUntil { volume.level == 0.5 }
        hal.suspend()
        for _ in 0..<4 {
            let base = try #require(volume.stepLevel)
            volume.set(Float(VolumeControls.apply(.up, to: .init(level: Double(base))).level))
        }
        #expect(volume.level == 0.75)
        hal.resume()
        try await waitUntil { device.withLock { $0 } == 0.75 }
    }

    @Test("A blocked HAL skips superseded levels, then the knob works again")
    func blockedQueue() async throws {
        let hal = DispatchQueue(label: "test.volume.blocked")
        let writes = OSAllocatedUnfairLock(initialState: [Float]())
        let device = OSAllocatedUnfairLock(initialState: Float(0.2))
        let volume = HardwareVolume(id: 1, hal: hal, read: { _ in device.withLock { $0 } },
                                    write: { _, level in writes.withLock { $0.append(level) } })
        hal.suspend()
        for i in 0...200 {
            let requested = Float(100 - abs(i - 100)) / 100
            volume.set(requested)
            volume.refresh()
            #expect(volume.level == requested)
        }
        hal.resume()
        // A device that ignored the last write and sent no notification still gets read back.
        try await waitUntil { volume.level == 0.2 }
        #expect(writes.withLock { $0 } == [0])
        device.withLock { $0 = 0.42 }
        volume.refresh()
        try await waitUntil { volume.level == 0.42 }
    }

    @Test("A change during a write reaches the device, even when the last request is mute")
    func inFlight() async throws {
        let hal = DispatchQueue(label: "test.volume.write")
        let writes = OSAllocatedUnfairLock(initialState: [Float]())
        let volume = HardwareVolume(id: 1, hal: hal, read: { _ in 0 },
                                    write: { _, level in writes.withLock { $0.append(level) } })
        volume.set(0.3)
        hal.sync {} // The first write has run but its completion has not.
        volume.set(0.4)
        volume.set(0)
        try await waitUntil { writes.withLock { $0.count == 2 } }
        #expect(writes.withLock { $0 } == [0.3, 0])
        #expect(volume.level == 0)
    }

    @Test("Switching outputs drops a queued write, even if the device ID is reused")
    func switchedOutput() async throws {
        let hal = DispatchQueue(label: "test.volume.switch")
        let writes = OSAllocatedUnfairLock(initialState: [Float]())
        hal.suspend()
        var volume = HardwareVolume(id: 1, hal: hal, read: { _ in 0.3 },
                                    write: { _, level in writes.withLock { $0.append(level) } })
        volume.set(0.7)
        volume = HardwareVolume(id: 1, hal: hal, read: { _ in 0.2 },
                                write: { _, level in writes.withLock { $0.append(level) } })
        #expect(volume.level == nil)
        volume.refresh()
        hal.resume()
        try await waitUntil { volume.level == 0.2 }
        #expect(writes.withLock { $0.isEmpty })
    }
}

extension HardwareVolumeTests {
    @Test("A key immediately after a drag survives delayed and reordered DAC readings", arguments: [false, true])
    func slowDAC(reordered: Bool) async throws {
        let hal = DispatchQueue(label: "test.volume.slow")
        let writes = OSAllocatedUnfairLock(initialState: [Float]())
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let key: Float = 0.5625
        let replies: [Float] = reordered ? [key, 0.5, 0.25, 0.56] : [0.25, 0.5, 0.5, 0.56]
        let volume = HardwareVolume(id: 1, hal: hal, read: { _ in
            reads.withLock { n in
                defer { n += 1 }
                return replies[min(n, replies.count - 1)]
            }
        }, write: { _, value in writes.withLock { $0.append(value) } })

        volume.set(0.25)
        hal.sync {}
        volume.set(0.5)
        try await waitUntil { writes.withLock { $0.count == 2 } }
        let level = try #require(volume.level)
        volume.set(Float(VolumeControls.apply(.up, to: .init(level: Double(level))).level))
        try await waitUntil { reads.withLock { $0 > 0 } }
        if reordered { volume.refresh() }
        // The DAC eventually returns its rounded level without another notification.
        for _ in 0..<150 {
            if volume.level == 0.56 { break }
            try #require(volume.level == key)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(volume.level == 0.56)
        #expect(writes.withLock { $0 } == [0.25, 0.5, key])
    }
}
