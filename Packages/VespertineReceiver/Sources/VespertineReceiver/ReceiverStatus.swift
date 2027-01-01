// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum ReceiverCodec: String, Sendable, CaseIterable {
    case pcm = "PCM", dsd = "DSD", dolbyDigital = "Dolby Digital", dolbyDigitalPlus = "Dolby Digital Plus"
    case trueHD = "Dolby TrueHD", atmos = "Dolby Atmos", dts = "DTS", dtsHD = "DTS-HD", dtsX = "DTS:X"
    case aac = "AAC", analog = "Analog"

    static func parse(_ text: String) -> Self? {
        switch text.uppercased().filter({ $0.isLetter || $0.isNumber || $0 == "+" }) {
        case "PCM", "LPCM", "LINEARPCM", "MULTICH", "MULTICHPCM", "MULTICHANNELPCM": .pcm
        case "DSD", "DIRECTSTREAMDIGITAL": .dsd
        case "AC3", "DD", "DOLBYD", "DOLBYDIGITAL", "DOLBYDEX": .dolbyDigital
        case "EAC3", "DD+", "DOLBYD+", "DOLBYDIGITAL+", "DOLBYDIGITALPLUS", "DOLBYDPLUS": .dolbyDigitalPlus
        case "DOLBYTRUEHD", "TRUEHD": .trueHD
        case "DOLBYATMOS", "ATMOS": .atmos
        case "DTS", "DTSES", "DTS9624": .dts
        case "DTSHD", "DTSHDMSTR", "DTSHDMA", "DTSHDHR", "DTSHDMASTERAUDIO": .dtsHD
        case "DTSX": .dtsX
        case "AAC": .aac
        case "ANALOG": .analog
        default: nil
        }
    }
}

public struct ReceiverStatus: Equatable, Sendable {
    public internal(set) var address: String?
    public internal(set) var volumeTrusted = false
    public var canAdjustVolume: Bool {
        volumeTrusted && poweredOn == true && input != nil && muted != nil && volumeDB != nil
    }
    public internal(set) var model: String?
    public internal(set) var poweredOn: Bool?
    public internal(set) var input: String?
    public internal(set) var volumeDB: Double?
    public internal(set) var muted: Bool?
    public internal(set) var listeningMode: String?
    public internal(set) var inputCodec: ReceiverCodec?
    public internal(set) var rateHz: Int?
    public internal(set) var channelsIn: Int?
    public internal(set) var channelsOut: Int?
    public internal(set) var audioPort: String?
    public internal(set) var videoPort: String?

    public init() {}

    mutating func clearSignal() {
        inputCodec = nil
        rateHz = nil
        channelsIn = nil
        channelsOut = nil
        audioPort = nil
    }

    public var hasSignal: Bool {
        inputCodec != nil && (rateHz != nil || channelsIn != nil)
    }
}

/// The audio payload. For encoded HDMI bursts the carrier can have a different rate and channel count.
public struct ReceiverPlan: Equatable, Sendable {
    public let codec: ReceiverCodec
    public let rateHz: Int
    /// The channels a receiver decodes without the objects: 8 for a 7.1 stream that also carries Atmos.
    public let channels: Int
    /// The stream carries Atmos objects. Receivers that play them report Dolby Atmos.
    public let atmos: Bool

    public init(codec: ReceiverCodec, rateHz: Int, channels: Int, atmos: Bool = false) {
        self.codec = codec
        self.rateHz = rateHz
        self.channels = channels
        self.atmos = atmos
    }
}

public enum ReceiverVerdict: Sendable, Equatable {
    case confirmed, different, unknown

    /// Compare only a fresh report for this plan. A positive lock can arrive after a second.
    /// Allow four seconds before calling a difference, including the previous song's format.
    public static func compare(_ plan: ReceiverPlan, with report: ReceiverStatus, elapsed: Duration) -> Self {
        guard elapsed >= .seconds(1), report.poweredOn != false,
              plan.channels > 0, plan.rateHz > 0 else { return .unknown }
        if let port = report.audioPort, !port.uppercased().hasPrefix("HDMI") { return .unknown }
        let codecMatch: Bool?
        let objects = report.inputCodec == .atmos && [.trueHD, .dolbyDigitalPlus].contains(plan.codec)
        if objects {
            // Atmos by itself does not identify the underlying stream, unless Atmos was sent.
            codecMatch = plan.atmos ? true : nil
        } else {
            codecMatch = report.inputCodec.map { $0 == plan.codec }
        }
        // Compare exact nominal rates, including multiples within either clock family.
        let rateMatch = report.rateHz.map { $0 == plan.rateHz }
        // A receiver playing the objects counts their speakers, not the channels in the stream.
        let countMatch = objects && plan.atmos ? true : report.channelsIn.map { $0 == plan.channels }
        let checks = [codecMatch, rateMatch, countMatch]
        if checks.allSatisfy({ $0 == true }) { return .confirmed }
        if elapsed >= .seconds(4), checks.contains(false),
           report.rateHz != nil || report.channelsIn != nil { return .different }
        return .unknown
    }
}
