// SPDX-License-Identifier: GPL-3.0-or-later
import CoreAudio
import CVespertineRT
import Foundation
import Testing

@Suite("Encoded output during a device change")
struct EncodedOutputBufferTests {
    @Test("A wrong buffer shape writes silence without consuming a burst", arguments: [2, 8], [false, true])
    func changedChannels(_ width: Int, _ swapped: Bool) throws {
        let ring = try #require(nrt_ring_create(32, UInt32(width)))
        defer { nrt_ring_destroy(ring) }
        let context = try #require(nrt_context_create(ring, 32))
        defer { nrt_context_destroy(context) }
        nrt_context_set_words16(context, true, swapped)
        var words = [UInt16](repeating: 0, count: width * 4)
        words[0...4] = [0xf872, 0x4e1f, 1, 16, 0x0b77]
        let samples = words.map { Float(Int16(bitPattern: $0)) / 32768 }
        let written = samples.withUnsafeBufferPointer { nrt_ring_write(ring, $0.baseAddress!, 4) }
        try #require(written == 4)

        func render(channels: Int, count: Int) -> [UInt16] {
            var result = [UInt16](repeating: 0xffff, count: count)
            result.withUnsafeMutableBytes { raw in
                let buffer = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: buffer)
                var now = AudioTimeStamp(), input = AudioBufferList()
                _ = nrt_device_ioproc(0, &now, &input, &now, &list, &now, UnsafeMutableRawPointer(context))
            }
            return result
        }
        for channels in [0, 1, width == 2 ? 8 : 2] {
            #expect(render(channels: channels, count: words.count).allSatisfy { $0 == 0 })
        }
        #expect(render(channels: width, count: words.count - 1).allSatisfy { $0 == 0 })
        // A second buffer invalidates even a correctly shaped first buffer.
        let split = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(split.unsafeMutablePointer) }
        var output = [UInt16](repeating: 0xffff, count: words.count * 2)
        output.withUnsafeMutableBytes { raw in
            for i in 0..<2 {
                split[i] = AudioBuffer(mNumberChannels: UInt32(width), mDataByteSize: UInt32(raw.count / 2),
                                       mData: raw.baseAddress!.advanced(by: i * raw.count / 2))
            }
            var now = AudioTimeStamp(), input = AudioBufferList()
            _ = nrt_device_ioproc(0, &now, &input, &now, split.unsafeMutablePointer, &now, UnsafeMutableRawPointer(context))
        }
        #expect(output.allSatisfy { $0 == 0 })
        #expect(nrt_ring_readable(ring) == 4)
        #expect(nrt_context_frames_rendered(context) == 0)
        #expect(render(channels: width, count: words.count) == (swapped ? words.map(\.byteSwapped) : words))
        #expect(nrt_ring_readable(ring) == 0)
        #expect(nrt_context_frames_rendered(context) == 4)
    }
}
