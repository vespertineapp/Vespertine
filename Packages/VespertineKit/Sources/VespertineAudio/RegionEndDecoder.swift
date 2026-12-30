//
// Vespertine: ends a CUE track where its file's audio ends, when that is a few frames before the length the file states.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import Foundation
import SFBAudioEngine

/// Stands between a decoder and the `AudioRegionDecoder` over it. The region decoder (SFBAudioEngine 0.14.0) asks for frames
/// until the decoder's position reaches the region's end; a decoder whose audio ends before its stated length (an estimated
/// length, a file cut short) answers with no frames and no error, and it asks again for ever: the track never ends, and the
/// engine thread, inside that call, takes no Stop. At the first read that gives nothing, this says the decoder stands at the
/// region's end, so the region ends there with every frame it decoded. A seek goes on as before.
final class RegionEndDecoder: NSObject, PCMDecoding {
    let inner: PCMDecoding
    /// The region's end, in the decoder's frames.
    private let end: AVAudioFramePosition
    private var ended = false

    init(_ inner: PCMDecoding, end: AVAudioFramePosition) {
        self.inner = inner
        self.end = end
    }

    var inputSource: InputSource { inner.inputSource }
    var sourceFormat: AVAudioFormat { inner.sourceFormat }
    var processingFormat: AVAudioFormat { inner.processingFormat }
    var decodingIsLossless: Bool { inner.decodingIsLossless }
    var properties: [AudioDecodingPropertiesKey: Any] { inner.properties }
    var isOpen: Bool { inner.isOpen }
    var supportsSeeking: Bool { inner.supportsSeeking }
    var position: AVAudioFramePosition { ended ? end : inner.position }
    var length: AVAudioFramePosition { inner.length }

    func open() throws { try inner.open() }
    func close() throws { try inner.close() }
    func decode(into buffer: AVAudioBuffer) throws {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        try decode(into: pcm, length: pcm.frameCapacity)
    }
    func decode(into buffer: AVAudioPCMBuffer, length: AVAudioFrameCount) throws {
        try inner.decode(into: buffer, length: length)
        if buffer.frameLength == 0, length > 0 { ended = true }
    }
    func seek(to frame: AVAudioFramePosition) throws {
        try inner.seek(to: frame)
        ended = false
    }
}
