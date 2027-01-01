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
    /// What the device last reported, when that was not the level asked for. Cleared by the next request.
    private var conflicting: Float?

    /// Where a volume key starts from. The slider may be ahead of the device: a knob turned down since the last request
    /// lowers the starting point, without pulling the slider back to an earlier drag position. A key held down keeps
    /// stepping from its own last level.
    var stepLevel: Float? { level.map { min($0, conflicting ?? $0) } }

    private let writer: DeviceControl.VolumeWriter
    var onUnmute: (() -> Void)?
    var onWriteFailure: (() -> Void)?
    private let hal: DispatchQueue
    private let read: @Sendable (AudioObjectID) -> Float?
    private let write: @Sendable (AudioObjectID, Float, Bool, VolumeControls.Action?) -> Bool
    private var reading = false
    private var readAgain = false
    private var writing = false
    private let requested = OSAllocatedUnfairLock(initialState: (level: Float.zero, restoring: false, step: VolumeControls.Action?.none))
    private var settle: Task<Void, Never>?
    private var lastWrite: (level: Float, until: ContinuousClock.Instant)?

    init(id: AudioObjectID, hal: DispatchQueue,
         read: @escaping @Sendable (AudioObjectID) -> Float? = DeviceControl.hardwareVolume,
         write: (@Sendable (AudioObjectID, Float) -> Void)? = nil) {
        self.id = id
        self.hal = hal
        let writer = DeviceControl.VolumeWriter()
        self.writer = writer
        self.read = read
        if let write { self.write = { id, value, _, _ in write(id, value); return true } }
        else { self.write = writer.set }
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
                guard !self.writing else { return }
                // A slow DAC can report earlier drag positions even after acknowledging the key.
                // Recheck conflicts, including a missing value, without writing the level back.
                // Accept rounding promptly. A knob change or ignored write wins at the deadline.
                if let expected, value.map({ abs($0 - expected) < 0.005 && ($0 == 0) == (expected == 0) }) != true {
                    self.readAgain = false
                    self.conflicting = value
                    self.scheduleRead()
                    return
                }
                self.conflicting = nil
                if let value, value > 0 {
                    self.writer.discardRestore()
                    self.onUnmute?()
                }
                self.level = value
                if self.readAgain {
                    self.readAgain = false
                    self.refresh()
                }
            }
        }
    }

    func set(_ value: Float, restoring: Bool = false, step: VolumeControls.Action? = nil) {
        guard value.isFinite else { return }
        let value = min(1, max(0, value))
        level = value
        conflicting = nil
        requested.withLock { $0 = (value, restoring, step) }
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
            let (sent, restoring, step) = requested.withLock { $0 }
            let complete = write(id, sent, restoring, step)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if !complete { self.onWriteFailure?() }
                guard self.level == sent else {
                    self.sendLatest()
                    return
                }
                self.writing = false
                guard complete else {
                    self.level = nil
                    self.refresh()
                    return
                }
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
