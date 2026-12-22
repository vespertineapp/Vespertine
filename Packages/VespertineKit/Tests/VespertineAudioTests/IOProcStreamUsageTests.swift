//
// Vespertine: what the playback I/O proc tells Core Audio about a device's inputs. Playback reads nothing from them
// (`nrt_device_ioproc` ignores its input buffers), so on a device that also has inputs every input stream is switched off
// for that I/O proc, and a device without inputs is not written to at all.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreAudio
import Foundation
import Testing
@testable import VespertineAudio

@Suite("I/O proc stream usage")
struct IOProcStreamUsageTests {
    /// What a call to `write` was given.
    private struct Written: Equatable {
        var device: AudioObjectID
        var selector: AudioObjectPropertySelector
        var scope: AudioObjectPropertyScope
        var bytes: [UInt8]
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [Written] = []
        var status: OSStatus = noErr
        var written: [Written] { lock.withLock { calls } }

        func write(_ device: AudioObjectID, _ address: AudioObjectPropertyAddress, _ size: UInt32, _ data: UnsafeRawPointer) -> OSStatus {
            let bytes = Array(UnsafeRawBufferPointer(start: data, count: Int(size)))
            lock.withLock { calls.append(Written(device: device, selector: address.mSelector, scope: address.mScope, bytes: bytes)) }
            return status
        }
    }

    private let proc = UnsafeMutableRawPointer(bitPattern: 0x1234_5678)!

    private func words(_ bytes: [UInt8], from offset: Int, count: Int) -> [UInt32] {
        (0..<count).map { i in bytes[(offset + 4 * i)..<(offset + 4 * i + 4)].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } }
    }

    @Test("The payload names the I/O proc, counts the streams and has every one off")
    func payloadLayout() {
        let bytes = IOProcStreamUsage.allOff(ioProc: proc, streams: 3)
        // AudioHardwareIOProcStreamUsage: the proc's address, the number of streams, then one word per stream.
        #expect(bytes.count == MemoryLayout<UInt>.size + 4 + 3 * 4)
        #expect(bytes.prefix(MemoryLayout<UInt>.size).withUnsafeBytes { $0.loadUnaligned(as: UInt.self) } == UInt(bitPattern: proc))
        #expect(words(bytes, from: MemoryLayout<UInt>.size, count: 1) == [3])
        #expect(words(bytes, from: MemoryLayout<UInt>.size + 4, count: 3) == [0, 0, 0])
    }

    @Test("A device with inputs has all of them turned off for the I/O proc, in the input scope only", arguments: [1, 2, 16])
    func inputsTurnedOff(streams: Int) {
        let recorder = Recorder()
        let status = IOProcStreamUsage.turnInputOff(device: 42, ioProc: proc, inputStreams: streams, write: recorder.write)
        #expect(status == noErr)
        #expect(recorder.written.count == 1)
        let call = recorder.written.first
        #expect(call?.device == 42)
        #expect(call?.selector == kAudioDevicePropertyIOProcStreamUsage)
        #expect(call?.scope == kAudioObjectPropertyScopeInput)   // the output streams are left as they are
        #expect(call?.bytes == IOProcStreamUsage.allOff(ioProc: proc, streams: streams))
    }

    @Test("A device without inputs is not written to")
    func outputOnlyDeviceUntouched() {
        let recorder = Recorder()
        #expect(IOProcStreamUsage.turnInputOff(device: 42, ioProc: proc, inputStreams: 0, write: recorder.write) == noErr)
        #expect(recorder.written.isEmpty)
    }

    @Test("A refusal from Core Audio comes back as its status and is not fatal")
    func refusalIsReported() {
        let recorder = Recorder()
        recorder.status = kAudioHardwareIllegalOperationError
        #expect(IOProcStreamUsage.turnInputOff(device: 42, ioProc: proc, inputStreams: 2, write: recorder.write) == kAudioHardwareIllegalOperationError)
        #expect(recorder.written.count == 1)
    }
}
