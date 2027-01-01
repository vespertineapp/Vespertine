//
// Vespertine: hardware volume for one watch of the selected output.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreAudio
import Foundation
import Observation
import os
import VespertineAudio

/// Core Audio can notify once per channel, well after the pointer has moved on. Keep the requested
/// level on screen until the last write settles, then read the DAC's actual (possibly rounded) level.
@MainActor @Observable
final class HardwareVolume {
    let id: AudioObjectID
    private(set) var level: Float?
    private var reported: Float?
    private var confirmed: Float?

    /// The slider may be ahead of the device. A conflicting read can lower the starting
    /// point for a key without pulling the slider back to an earlier drag position.
    var stepLevel: Float? {
        guard let level, let reported, let confirmed else { return nil }
        return min(level, reported, confirmed)
    }

    private let hal: DispatchQueue
    private let read: @Sendable (AudioObjectID) -> Float?
    private let write: @Sendable (AudioObjectID, Float) -> Void
    private var reading = false
    private var readAgain = false
    private var writing = false
    private let requested = OSAllocatedUnfairLock(initialState: Float.zero)
    private var settle: Task<Void, Never>?
    private var lastWrite: (level: Float, until: ContinuousClock.Instant)?

    init(id: AudioObjectID, hal: DispatchQueue,
         read: @escaping @Sendable (AudioObjectID) -> Float? = DeviceControl.hardwareVolume,
         write: @escaping @Sendable (AudioObjectID, Float) -> Void = DeviceControl.setHardwareVolume) {
        self.id = id
        self.hal = hal
        self.read = read
        self.write = write
    }

    func refresh() {
        guard !writing, settle == nil else { return }
        guard !reading else { readAgain = true; return }
        reading = true
        // A read begun during settling can itself block past the deadline.
        let expected = lastWrite.flatMap { .now < $0.until ? $0.level : nil }
        hal.async { [weak self, id, read] in
            let value = read(id)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reading = false
                // Both queues are serial. A read queued before a write finishes here before that
                // write's completion, so it can never replace a newer slider position.
                self.reported = value
                guard !self.writing else { return }
                // A slow DAC can report earlier drag positions even after acknowledging the key.
                // Recheck conflicts, including a missing value, without writing the level back.
                // Accept rounding promptly. A knob change or ignored write wins at the deadline.
                if let expected, value.map({ abs($0 - expected) < 0.005 && ($0 == 0) == (expected == 0) }) != true {
                    self.readAgain = false
                    self.scheduleRead()
                    return
                }
                self.confirmed = value
                self.level = value
                if self.readAgain {
                    self.readAgain = false
                    self.refresh()
                }
            }
        }
    }

    func set(_ value: Float) {
        guard value.isFinite else { return }
        let value = min(1, max(0, value))
        level = value
        requested.withLock { $0 = value }
        readAgain = false
        lastWrite = nil
        settle?.cancel()
        settle = nil
        guard !writing else { return }
        writing = true
        sendLatest()
    }

    private func sendLatest() {
        // Sample the newest request when the serial queue is free, even if a device scan
        // held it up for the entire drag. Never hold the lock across a Core Audio call.
        hal.async { [weak self, id, write, requested] in
            guard self != nil else { return }
            let sent = requested.withLock { $0 }
            write(id, sent)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.level == sent else {
                    self.sendLatest()
                    return
                }
                self.writing = false
                self.lastWrite = (sent, .now + .seconds(1))
                self.scheduleRead()
            }
        }
    }

    private func scheduleRead() {
        // Allow both channels to catch up, even if the device sends no notification.
        settle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self else { return }
            self.settle = nil
            self.refresh()
        }
    }
}
