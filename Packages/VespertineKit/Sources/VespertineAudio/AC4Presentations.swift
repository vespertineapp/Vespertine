// Vespertine: the presentations of an AC-4 stream (a language, a commentary, another layout) as versions to pick, through
// the same audio-stream index other multi-stream files use.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// One presentation, as the stream's first frames describe it.
public struct AC4Presentation: Sendable, Hashable {
    /// Zero-based, in the stream's TOC order.
    public var index: Int
    /// ISO 639 code, when the stream gives one.
    public var language: String?
    /// The core inspector's one-line description (layout, role); may be empty.
    public var summary: String
    /// Channel-based, object-based, IMS …; may be empty.
    public var kind: String
}

enum AC4Presentations {
    /// Presentation p of a stream is `(p + 1) << shift` in its audio-stream index, added to a transport stream's
    /// `AC4TransportStream.indexBase + PID`. Zero there means no choice: the first presentation that decodes.
    static let shift = 17
    /// Presentations that can be picked (the TOC field allows more; no stream seen has over six).
    static let limit = 32
    static let mask = 0x3F << shift

    /// How a version is named: language, layout, and when the stream says so, that it carries associated audio
    /// (audio description or commentary).
    static func label(_ p: AC4Presentation, language: String?, channels: Int) -> String {
        var parts: [String] = []
        if let language, let name = Locale.current.localizedString(forLanguageCode: language) { parts.append(name) }
        parts.append(ChannelLayouts.name(channels: channels))
        if p.summary.contains("associated_audio") {
            parts.append(String(localized: "with audio description or commentary",
                                comment: "An AC-4 presentation (a version of the soundtrack) that adds audio description or commentary."))
        }
        return parts.joined(separator: " · ")
    }

    static func stream(pid: Int?, presentation: Int) -> Int {
        (pid.map { AC4TransportStream.indexBase + $0 } ?? 0) | (presentation + 1) << shift
    }

    /// The presentation an `audioStream` index picks, if any.
    static func presentation(forStream index: Int?) -> Int? {
        guard let index, index >= 0, index & ~(mask | AC4TransportStream.indexBase | 0x1FFF) == 0 else { return nil }
        let p = (index & mask) >> shift - 1
        return p >= 0 && p < limit ? p : nil
    }
}

extension SourceInspector {
    /// The presentations of the AC-4 stream (`pid` of a transport stream, else the raw or MP4 stream) that the decoder here
    /// plays, each as an audio stream to pick; empty unless there are at least two.
    static func presentationStreams(_ url: URL, pid: Int? = nil, language: String? = nil) -> [ContainerAudioStream] {
        let listed = AC4Decoder.presentations(url: url, transportPID: pid)
        guard listed.count > 1 else { return [] }
        var out: [ContainerAudioStream] = []
        for p in listed.prefix(AC4Presentations.limit) {
            let decoder = AC4Decoder(url: url, transportPID: pid, presentation: p.index,
                                     scanLimit: pid == nil ? nil : AC4TransportStream.tableSearchBytes)
            guard (try? decoder.open()) != nil else { continue }
            let f = decoder.processingFormat
            let codec = decoder.codec
            try? decoder.close()
            let language = p.language ?? language
            out.append(ContainerAudioStream(index: AC4Presentations.stream(pid: pid, presentation: p.index),
                                            codec: codec,
                                            channels: Int(f.channelCount), sampleRate: f.sampleRate, bits: nil,
                                            title: AC4Presentations.label(p, language: language, channels: Int(f.channelCount)),
                                            language: language, isDefault: out.isEmpty, lossless: false))
        }
        // Versions that still read the same are numbered by presentation.
        let counts = Dictionary(grouping: out, by: \.title).mapValues(\.count)
        for i in out.indices where counts[out[i].title, default: 0] > 1 {
            let p = AC4Presentations.presentation(forStream: out[i].index) ?? 0
            out[i].title = (out[i].title.map { $0 + " · " } ?? "") + "\(p + 1)"
        }
        return out.count > 1 ? out : []
    }

    /// A raw AC-4 stream or an MP4 holding AC-4, with more than one presentation the decoder here plays: each one.
    public static func ac4PresentationStreams(in url: URL) -> [ContainerAudioStream] {
        let ext = url.pathExtension.lowercased()
        guard ext == "ac4" || DolbyAC4.containerExtensions.contains(ext), UndecodedFormat.undecodable(at: url) == .ac4 else { return [] }
        return presentationStreams(url)
    }
}

extension PlayableItem {
    /// A receiver would choose its own presentation from the original stream.
    public var hasExplicitAC4Presentation: Bool {
        AC4Presentations.presentation(forStream: audioStream) != nil
    }
}
