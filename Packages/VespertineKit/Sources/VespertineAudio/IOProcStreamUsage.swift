//
// Vespertine: which streams of a device a playback I/O proc uses.
// SPDX-License-Identifier: GPL-3.0-or-later
//
// An I/O proc starts with every stream of its device on, inputs included. On a device that also has inputs (a USB audio
// interface, a virtual loopback, the Apple virtual sound device of a Mac in a VM) that makes macOS treat the app as recording:
// the orange microphone light shows for as long as music plays. Playback reads nothing from the inputs, so its I/O proc
// turns them off before the device starts. macOS still asks, once, whether the app may use the microphone when the I/O proc
// is created, whatever is turned off afterwards: Core Audio makes that check at creation, for an app with the audio-input
// entitlement, which room measurement and the loopback test need.
//

import CoreAudio
import Foundation

enum IOProcStreamUsage {
    /// Writes a property of `device`; `AudioObjectSetPropertyData` in the app, a recorder in tests.
    typealias Write = (_ device: AudioObjectID, _ address: AudioObjectPropertyAddress, _ size: UInt32, _ data: UnsafeRawPointer) -> OSStatus

    static func systemWrite(_ device: AudioObjectID, _ address: AudioObjectPropertyAddress, _ size: UInt32, _ data: UnsafeRawPointer) -> OSStatus {
        var address = address
        return AudioObjectSetPropertyData(device, &address, 0, nil, size, data)
    }

    /// An `AudioHardwareIOProcStreamUsage` for `ioProc` with `streams` streams, every one off: the I/O proc's address, the
    /// number of streams, then one word per stream (0 is off). Core Audio wants every stream of that direction listed.
    static func allOff(ioProc: UnsafeMutableRawPointer, streams: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        withUnsafeBytes(of: UInt(bitPattern: ioProc)) { bytes.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(streams)) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: [UInt8](repeating: 0, count: 4 * streams))
        return bytes
    }

    /// Turns every input stream of `device` off for `ioProc`, which is not started yet. `inputStreams` is how many the device
    /// has; none means there is nothing to say, and nothing is written. The output streams are not touched. Returns what Core
    /// Audio answered: a device that refuses leaves the I/O proc as it was, which plays all the same.
    @discardableResult
    static func turnInputOff(device: AudioObjectID, ioProc: UnsafeMutableRawPointer, inputStreams: Int, write: Write = IOProcStreamUsage.systemWrite) -> OSStatus {
        guard inputStreams > 0 else { return noErr }
        let bytes = allOff(ioProc: ioProc, streams: inputStreams)
        let address = AudioObjectPropertyAddress.input(kAudioDevicePropertyIOProcStreamUsage)
        return bytes.withUnsafeBytes { write(device, address, UInt32($0.count), $0.baseAddress!) }
    }

    /// The same for the I/O proc `procID` that `AudioDeviceCreateIOProcID` returned.
    @discardableResult
    static func turnInputOff(device: AudioObjectID, procID: AudioDeviceIOProcID) -> OSStatus {
        turnInputOff(device: device, ioProc: unsafeBitCast(procID, to: UnsafeMutableRawPointer.self),
                     inputStreams: DeviceQuery.inputStreams(device).count)
    }
}
