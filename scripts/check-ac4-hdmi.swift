// SPDX-License-Identifier: GPL-3.0-or-later
// Read-only. Run with swift scripts/check-ac4-hdmi.swift before and during playback.
// An encoded stream readback cannot establish that the AVR decoded its contents.
import CoreAudio
import Foundation

private func values<T>(_ id: AudioObjectID, _ key: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, initial: T) -> [T] {
    var property = AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &property, 0, nil, &size) == noErr,
          size > 0, Int(size).isMultiple(of: MemoryLayout<T>.stride) else { return [] }
    var result = Array(repeating: initial, count: Int(size) / MemoryLayout<T>.stride)
    guard result.withUnsafeMutableBytes({ AudioObjectGetPropertyData(id, &property, 0, nil, &size, $0.baseAddress!) }) == noErr else { return [] }
    return Array(result.prefix(Int(size) / MemoryLayout<T>.stride))
}

private func describe(_ f: AudioStreamBasicDescription) -> String {
    let code = String(decoding: withUnsafeBytes(of: f.mFormatID.bigEndian) { Array($0) }, as: UTF8.self)
    return "\(code)  \(f.mSampleRate) Hz  \(f.mChannelsPerFrame) ch  \(f.mBitsPerChannel) bits  "
        + "\(f.mBytesPerFrame) bytes/frame  \(f.mFramesPerPacket) frames/packet  \(f.mBytesPerPacket) bytes/packet  "
        + "flags 0x\(String(f.mFormatFlags, radix: 16))"
}

let devices = values(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices, initial: AudioObjectID(0))
let hdmi = devices.filter { values($0, kAudioDevicePropertyTransportType, initial: UInt32(0)).first == kAudioDeviceTransportTypeHDMI }
print("\(hdmi.count) HDMI devices")
for (index, device) in hdmi.enumerated() {
    let streams = values(device, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput, initial: AudioObjectID(0))
    print("HDMI \(index + 1), \(streams.count) output streams")
    for (i, stream) in streams.enumerated() {
        print("  Stream \(i + 1)")
        for (key, label) in [(kAudioStreamPropertyPhysicalFormat, "physical"), (kAudioStreamPropertyVirtualFormat, "virtual")] {
            let current = values(stream, key, initial: AudioStreamBasicDescription()).first
            print("    Current \(label)  \(current.map(describe) ?? "unavailable")")
        }
        let formats = values(stream, kAudioStreamPropertyAvailablePhysicalFormats, initial: AudioStreamRangedDescription())
        let candidates = formats.filter { $0.mFormat.mFormatID == 0x61632d34 }
        print("    \(candidates.count) AC-4 entries in \(formats.count) physical formats")
        for f in candidates { print("    \(describe(f.mFormat))  \(f.mSampleRateRange.mMinimum)...\(f.mSampleRateRange.mMaximum) Hz") }
    }
}
