// SPDX-License-Identifier: GPL-3.0-or-later
import CoreAudio
import Testing
@testable import VespertineAudio

struct ChannelLevelTests {
    @Test func completeControls() {
        let six: [UInt32] = [1, 2, 3, 4, 5, 6]
        #expect(DeviceQuery.volumeElements(channels: 6) { six.contains($0.mElement) } == six)
        #expect(DeviceQuery.volumeElements(channels: 6) { $0.mElement == 0 } == [0])
        #expect(DeviceQuery.volumeElements(channels: 6) { (1...2).contains($0.mElement) }.isEmpty)
        #expect(DeviceQuery.volumeElements(channels: 2) { (1...2).contains($0.mElement) } == [1, 2])
        #expect(DeviceQuery.volumeElements(channels: 2) { $0.mElement == 1 }.isEmpty)
    }

    @Test func externalUnmuteBeforeSecondMute() {
        let writer = DeviceControl.VolumeWriter()
        let elements: [UInt32] = [1, 2]
        _ = writer.levels(0, restoring: false, elements: elements, current: [0.9, 0.7])
        let quiet: [Float] = [0.1, 0.1]
        let muted = writer.levels(0, restoring: false, elements: elements, current: quiet)
        _ = writer.levels(0, restoring: false, elements: elements, current: muted)
        #expect(writer.levels(0.1, restoring: true, elements: elements, current: muted) == quiet)
        _ = writer.levels(0, restoring: false, elements: elements, current: quiet)
        #expect(writer.levels(0.1, restoring: true, elements: [1, 3], current: [0, 0]) == [0, 0])
    }

    @Test func relativeKeysPreserveBalance() {
        let writer = DeviceControl.VolumeWriter()
        let elements: [UInt32] = [1, 2, 3, 4, 5, 6]
        let down = writer.levels(0.8125, restoring: false, step: .down, elements: elements, current: [1, 1, 1, 1, 1, 0])
        #expect(down.last == 0 && down[0] < 1)
        let current: [Float] = [0.2, 0.4, 0]
        for step in [VolumeControls.Action.up, .down] {
            let target = VolumeControls.apply(step, to: .init(level: 0.2))
            let next = writer.levels(Float(target.level), restoring: false, step: step, elements: [1, 2, 3], current: current)
            #expect(next[0] * 2 == next[1] && next[2] == 0)
            #expect(abs(next[0] - Float(target.level)) < 0.0001)
        }
        #expect(writer.levels(0.5, restoring: false, step: .down, elements: [1, 2, 3], current: current) == current)
        #expect(writer.levels(0.9, restoring: false, step: .up, elements: [1, 2, 3], current: current) == [0.5, 1, 0])
        #expect(writer.levels(0.5, restoring: false, step: .up, elements: [1, 2], current: nil).isEmpty)
        #expect(writer.levels(0.5, restoring: false, elements: [1, 2, 3], current: current) == [0.5, 0.5, 0.5])
    }

    @Test func restoreEachSpeaker() {
        let writer = DeviceControl.VolumeWriter()
        let elements: [UInt32] = [1, 2, 3, 4, 5, 6]
        let original: [Float] = [0.3, 0.6, 0.8, 0, 1, 0.1]
        let muted = writer.levels(0, restoring: false, elements: elements, current: original)
        #expect(muted == Array(repeating: 0, count: 6))
        _ = writer.levels(0, restoring: false, elements: elements, current: muted)
        #expect(writer.levels(0.5, restoring: true, elements: elements, current: muted) == original)
        #expect(writer.levels(0.5, restoring: true, elements: elements, current: original) == original)
    }
}
