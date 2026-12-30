// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio

/// Common interleaved order at the scene decoder boundary. The first twelve
/// positions stay stable. The four extra labels have no standard WAVE mask.
enum ImmersiveLayout: String, Sendable {
    case surround714 = "7.1.4"
    case surround916 = "9.1.6"

    var wide: Bool { self == .surround916 }
    var roles: [SpeakerRole] {
        var order: [SpeakerRole] = [.frontLeft, .frontRight, .center, .lfe,
                                    .backLeft, .backRight, .sideLeft, .sideRight,
                                    .topFrontLeft, .topFrontRight, .topBackLeft, .topBackRight]
        if wide { order += [.wideLeft, .wideRight, .topMiddleLeft, .topMiddleRight] }
        return order
    }

    var format: AVAudioFormat {
        let layout = ChannelLayouts.layout(labels: roles.map(\.channelLabel))!
        return AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout)
    }

    /// Never infer speaker positions from the number of interface outputs.
    static func matching(_ roles: [SpeakerRole]) -> Self {
        Set(roles).isSuperset(of: Self.surround916.roles) ? .surround916 : .surround714
    }

    static func resolve(on device: OutputDevice, group: SpeakerGroup?) -> Self {
        guard device.capabilities.outputChannels >= 16 else { return .surround714 }
        if let group {
            return .matching(group.speakers.map(\.role))
        }
        guard let labels = device.capabilities.speakerLabels,
              labels.count <= device.capabilities.outputChannels,
              ChannelLayouts.speakerMap(source: Self.surround916.roles.map(\.channelLabel), outputs: labels) != nil
        else { return .surround714 }
        return .matching(ChannelLayouts.normalizedSurrounds(labels).compactMap(SpeakerRole.init(label:)))
    }
}
