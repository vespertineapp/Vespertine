//
// Vespertine: playing to a device that also has inputs (a USB audio interface, a virtual loopback) must not run that
// device's input side. An I/O proc that is left with every stream on makes macOS treat the app as recording: the orange
// microphone light stays on for as long as music plays. Playback reads nothing from the inputs, so its I/O proc turns them
// off.
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Opt-in: VESPERTINE_DUPLEX_PLAYBACK=1 swift test --filter PlaybackInputSideLoopback
// Needs a virtual device that has inputs ("Vespertine Loopback" unless VESPERTINE_DUPLEX_DEVICE names another), not in use by
// another process, and audio input access already granted to the test process (so no permission dialog appears).
// Nothing is audible: the device is virtual.
//

import AVFAudio
import CoreAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("Playback leaves a device's inputs alone (hardware)", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["VESPERTINE_DUPLEX_PLAYBACK"] == "1"))
struct PlaybackInputSideLoopbackTests {
    static let deviceName = ProcessInfo.processInfo.environment["VESPERTINE_DUPLEX_DEVICE"] ?? LoopbackGuard.deviceName

    /// This process's own flag in Core Audio's process list (`kAudioProcessPropertyIsRunningInput` and the like).
    private func processFlag(_ selector: AudioObjectPropertySelector) throws -> UInt32 {
        var pid = getpid()
        var address = AudioObjectPropertyAddress.global(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var process = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process),
                  "translate pid")
        try #require(process != 0, "this process has no Core Audio process object yet")
        return try HAL.get(process, .global(selector), initial: UInt32(0))
    }

    @Test("A session on a device that also has inputs runs its output, and not its input")
    func inputSideStaysOff() throws {
        let all = DeviceQuery.outputDevices(dopEnabledUIDs: [])
        let device = try #require(all.first { $0.name == Self.deviceName && $0.transport == .virtual }, "no \(Self.deviceName)")
        try #require(!DeviceQuery.inputStreams(device.id).isEmpty, "\(Self.deviceName) has no inputs, so it cannot show the difference")
        try #require(!LoopbackGuard.inUseByOthers(device.id), "the device is in use by another process; left alone")
        try #require(AVAudioApplication.shared.recordPermission == .granted, "audio input access is not granted yet; a dialog would appear")

        let rate = device.nominalSampleRate
        let source = SourceFormat(encoding: .pcm, codec: "FLAC", sampleRate: rate, bitDepth: 24, channels: 2)
        let session = try OutputSession(deviceID: device.id, plan: FormatPlanner.plan(source: source, device: device.capabilities), exclusive: false)
        defer { session.invalidate(releaseHog: false) }
        try session.start()
        Thread.sleep(forTimeInterval: 0.5)

        #expect(try processFlag(kAudioProcessPropertyIsRunningOutput) == 1, "the session should be playing")
        #expect(try processFlag(kAudioProcessPropertyIsRunningInput) == 0, "playback opened the device's input side")
    }
}
