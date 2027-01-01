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
        let gate = try #require(nrt_carrier_claim())
        defer { nrt_carrier_release(gate) }
        nrt_context_guard_carrier(context, gate, 4)
        nrt_carrier_confirm(gate, nrt_carrier_generation(gate))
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
        let before = nrt_carrier_generation(gate)
        var address = AudioObjectPropertyAddress()
        _ = nrt_carrier_changed(0, 1, &address, UnsafeMutableRawPointer(gate))
        nrt_carrier_confirm(gate, before)
        #expect(!nrt_carrier_ready(gate))
        #expect(render(channels: width, count: words.count).allSatisfy { $0 == 0 })
        nrt_carrier_confirm(gate, nrt_carrier_generation(gate))
        for channels in [0, 1, width == 2 ? 8 : 2] {
            #expect(render(channels: channels, count: words.count).allSatisfy { $0 == 0 })
        }
        #expect(render(channels: width, count: words.count - 1).allSatisfy { $0 == 0 })
        #expect(render(channels: width, count: words.count * 2).allSatisfy { $0 == 0 })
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

    @Test("A PCM carrier waits for a complete, correctly routed callback", arguments: [false, true])
    func changedPCMCarrier(_ dop: Bool) throws {
        let ring = try #require(nrt_ring_create(32, 2))
        defer { nrt_ring_destroy(ring) }
        let context = try #require(nrt_context_create(ring, 32))
        defer { nrt_context_destroy(context) }
        let gate = try #require(nrt_carrier_claim())
        defer { nrt_carrier_release(gate) }
        nrt_context_guard_carrier(context, gate, 2)
        nrt_context_set_passthrough(context, true)
        nrt_context_set_dop(context, dop)
        let samples: [Float] = dop
            ? [0x056969, 0x056996, -0x059697, -0x05966a].map { Float($0) / 8_388_608 }
            : [0xf872, 0x4e1f, 1, 16].map { Float(Int16(bitPattern: $0)) / 32768 }
        let written = samples.withUnsafeBufferPointer { nrt_ring_write(ring, $0.baseAddress!, 2) }
        try #require(written == 2)

        func render(_ layout: [(channels: Int, samples: Int)]) -> [Float] {
            let list = AudioBufferList.allocate(maximumBuffers: layout.count)
            defer { for buffer in list { free(buffer.mData) }; free(list.unsafeMutablePointer) }
            for (i, part) in layout.enumerated() {
                let bytes = part.samples * MemoryLayout<Float>.size
                let data = malloc(bytes)!
                memset(data, 0xff, bytes)
                list[i] = AudioBuffer(mNumberChannels: UInt32(part.channels), mDataByteSize: UInt32(bytes), mData: data)
            }
            var now = AudioTimeStamp(), input = AudioBufferList()
            _ = nrt_device_ioproc(0, &now, &input, &now, list.unsafeMutablePointer, &now, UnsafeMutableRawPointer(context))
            return list.flatMap { buffer in
                Array(UnsafeBufferPointer(start: buffer.mData!.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4))
            }
        }
        #expect(render([(2, 4)]).allSatisfy { $0 == 0 })
        nrt_carrier_confirm(gate, nrt_carrier_generation(gate))
        #expect(render([(2, 8)]).allSatisfy { $0 == 0 })
        if !dop {
            // Stereo IEC over an eight-channel PCM link can play as noise.
            #expect(render([(8, 16)]).allSatisfy { $0 == 0 })
        }
        #expect(render([(1, 2)]).allSatisfy { $0 == 0 })
        #expect(render([(1, 2), (1, 1)]).allSatisfy { $0 == 0 })
        #expect(render([(2, 3)]).allSatisfy { $0 == 0 })
        #expect(nrt_ring_readable(ring) == 2)
        #expect(nrt_context_frames_rendered(context) == 0)
        #expect(render([(1, 2), (1, 2)]) == [samples[0], samples[2], samples[1], samples[3]])
        #expect(nrt_ring_readable(ring) == 0)
        #expect(nrt_context_frames_rendered(context) == 2)

        let next = samples.withUnsafeBufferPointer { nrt_ring_write(ring, $0.baseAddress!, 2) }
        try #require(next == 2)
        if dop {
            // A stereo DAC route can use the first pair on a larger interface.
            #expect(render([(2, 4), (2, 4)]) == samples + [0, 0, 0, 0])
        } else {
            #expect(render([(2, 4)]) == samples)
            nrt_context_set_words16(context, true, false)
            let queued = samples.withUnsafeBufferPointer { nrt_ring_write(ring, $0.baseAddress!, 2) }
            try #require(queued == 2)
            #expect(render([(2, 2), (2, 2)]).allSatisfy { $0 == 0 })
            #expect(nrt_ring_readable(ring) == 2)
        }
        #expect(nrt_context_frames_rendered(context) == 4)
    }
}
