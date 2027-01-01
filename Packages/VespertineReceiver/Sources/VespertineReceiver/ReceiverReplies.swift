// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum ReceiverFailure: Error, Sendable, Equatable {
    case unsupported, invalidAddress, unavailable, busy, wrongDevice, ambiguous, disconnected, invalidReply
}

struct ReceiverReplies {
    let family: ReceiverFamily
    private(set) var status = ReceiverStatus()
    private(set) var scale: VolumeScale?
    private var rawVolume: Int?

    init(_ family: ReceiverFamily) { self.family = family }

    mutating func invalidateAudio() { status.clearSignal() }

    @discardableResult
    mutating func accept(_ line: String) throws -> ReceiverQuery? {
        let previous = status
        let field = try family == .pioneer ? pioneer(line) : onkyo(line)
        if field == .power, status.poweredOn != true {
            status.clearSignal()
            status.input = nil
            status.muted = nil
            status.volumeDB = nil
            rawVolume = nil
        }
        if field == .input, previous.input != nil, previous.input != status.input { status.clearSignal() }
        if field == .volume || field == .identity {
            status.volumeDB = rawVolume.flatMap { scale?.decibels($0) }
        }
        return field
    }

    private mutating func pioneer(_ line: String) throws -> ReceiverQuery? {
        if line == "B00" { throw ReceiverFailure.busy }
        if line.hasPrefix("RGD<") {
            let parts = line.split(separator: "<")
            guard parts.count >= 3, let raw = parts[2].split(whereSeparator: { $0 == "/" || $0 == ">" }).first
            else { throw ReceiverFailure.invalidReply }
            status.model = raw.uppercased()
            scale = status.model == "SC-81" ? .sc81 : nil
            return .identity
        }
        if line.hasPrefix("AST") {
            status.clearSignal()
            let bytes = Array(line.utf8.dropFirst(3))
            guard bytes.count >= 4, bytes.allSatisfy({ (48...57).contains($0) }) else { return .audio }
            let code = Int(bytes[0] - 48) * 10 + Int(bytes[1] - 48)
            status.inputCodec = switch code {
            case 0...2: .analog
            case 3, 4: .pcm
            case 5: .dolbyDigital
            case 6...11: .dts
            case 12, 67: .aac
            case 14, 28, 71: .dsd
            case 16: .dolbyDigitalPlus
            case 17: .trueHD
            case 19...27: .dtsHD
            case 29...31: .atmos
            default: nil
            }
            let rate = Int(bytes[2] - 48) * 10 + Int(bytes[3] - 48)
            status.rateHz = [0: 32000, 1: 44100, 2: 48000, 3: 88200, 4: 96000, 5: 176400, 6: 192000,
                             32: 2822400, 33: 5644800][rate]
            func count(_ range: Range<Int>) -> Int? {
                guard bytes.count >= range.upperBound, bytes[range].allSatisfy({ $0 == 48 || $0 == 49 }) else { return nil }
                let n = bytes[range].filter { $0 == 49 }.count
                return n > 0 ? n : nil
            }
            status.channelsIn = count(4..<20)
            status.channelsOut = count(25..<43)
            return .audio
        }
        if line.hasPrefix("VST") {
            status.videoPort = line.dropFirst(3).first == "4" ? "HDMI" : nil
            return .video
        }
        if line.hasPrefix("VOL") {
            let value = line.dropFirst(3)
            rawVolume = value.count == 3 && value.allSatisfy(\.isNumber) ? Int(value) : nil
            return .volume
        }
        switch line {
        case "PWR0", "PWR1": status.poweredOn = line == "PWR0"; return .power
        case "MUT0", "MUT1": status.muted = line == "MUT0"; return .mute
        default: break
        }
        let code = String(line.dropFirst(2)).uppercased()
        if line.hasPrefix("FN"), code.count == 2, code.allSatisfy(\.isNumber) {
            status.input = ["25": "BD", "04": "DVD", "06": "SAT/CBL", "15": "DVR/BDR", "05": "TV",
                            "19": "HDMI 1", "20": "HDMI 2", "21": "HDMI 3", "22": "HDMI 4",
                            "23": "HDMI 5", "24": "HDMI 6", "01": "CD", "17": "iPod/USB"][code] ?? code
            return .input
        }
        if line.hasPrefix("LM"), code.count == 4, code.allSatisfy(\.isHexDigit) {
            status.listeningMode = [
                "0110": "Stereo", "010C": "2ch Straight Decode", "1108": "Straight Decode",
                "0401": "Auto Surround · Stereo", "0405": "Auto Surround · Straight Decode",
                "0501": "ALC · Stereo", "0505": "ALC · Straight Decode", "020D": "Ext. Stereo",
                "0601": "Direct · Stereo", "0605": "Direct · Straight Decode",
                "0701": "Pure Direct · 2ch", "0705": "Pure Direct · Straight Decode", "0E01": "HDMI Through"
            ][code] ?? line
            return .listeningMode
        }
        return nil
    }

    private mutating func onkyo(_ line: String) throws -> ReceiverQuery? {
        let value = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        let hex = value.count == 2 && value.allSatisfy(\.isHexDigit)
        switch line.prefix(3) {
        case "NRI":
            guard value != "N/A" else { return nil }
            let info = ZoneInfo()
            guard !value.contains("<!DOCTYPE"), !value.contains("<!ENTITY") else { throw ReceiverFailure.invalidReply }
            let parser = XMLParser(data: Data(value.utf8))
            parser.shouldResolveExternalEntities = false
            parser.delegate = info
            guard parser.parse(), let model = info.model else { throw ReceiverFailure.invalidReply }
            status.model = model.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            scale = info.scale
            return .identity
        case "PWR": status.poweredOn = ["01": true, "00": false][value]; return .power
        case "AMT": status.muted = ["01": true, "00": false][value]; return .mute
        case "SLI":
            status.input = hex ? (["00": "VCR/DVR", "01": "CBL/SAT", "02": "GAME", "03": "AUX",
                                   "05": "PC", "10": "BD/DVD", "23": "TV/CD", "2B": "NET"][value] ?? value) : nil
            return .input
        case "LMD":
            status.listeningMode = hex ? (["00": "Stereo", "01": "Direct", "02": "Surround", "04": "THX",
                                           "0C": "All Ch Stereo", "0F": "Mono", "11": "Pure Audio",
                                           "40": "Straight Decode", "FF": "Auto Surround"][value] ?? line) : nil
            return .listeningMode
        case "MVL":
            rawVolume = hex ? Int(value, radix: 16) : nil
            return .volume
        case "IFV":
            status.videoPort = Self.field(value.components(separatedBy: ",").first)
            return .video
        case "IFA":
            status.clearSignal()
            let fields = value.components(separatedBy: ",")
            func field(_ index: Int) -> String? { index < fields.count ? Self.field(fields[index]) : nil }
            status.audioPort = field(0)
            status.inputCodec = field(1).flatMap(ReceiverCodec.parse)
            status.rateHz = field(2).flatMap(Self.rate)
            status.channelsIn = field(3).flatMap(Self.channels)
            if let mode = field(4) { status.listeningMode = mode }
            status.channelsOut = field(5).flatMap(Self.channels)
            return .audio
        default: return nil
        }
    }

    static func field(_ value: String?) -> String? {
        guard let s = value?.trimmingCharacters(in: .whitespaces), s.count <= 64,
              !["", "N/A", "---", "NONE", "UNKNOWN"].contains(s.uppercased()),
              s.unicodeScalars.allSatisfy({ (32...126).contains($0.value) }) else { return nil }
        return s
    }

    static func rate(_ value: String) -> Int? {
        var text = value.lowercased().replacingOccurrences(of: " ", with: "")
        if text.hasSuffix("hz") { text.removeLast(2) }
        let kilo = text.hasSuffix("k")
        if kilo { text.removeLast() }
        guard let n = Double(text), n.isFinite, (1...12000000).contains(n) else { return nil }
        let hz = n * (kilo || n < 1000 ? 1000 : 1)
        guard (8000...12000000).contains(hz) else { return nil }
        return Int(hz.rounded())
    }

    static func channels(_ value: String) -> Int? {
        var text = value.lowercased().replacingOccurrences(of: " ", with: "")
        if text.hasSuffix("ch") { text.removeLast(2) }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var count = 0
        for part in parts {
            guard part.allSatisfy(\.isNumber), let n = Int(part), n <= 32 else { return nil }
            count += n
        }
        return (1...32).contains(count) ? count : nil
    }
}

/// Retain only the model and the main zone's volume units. Receivers use different
/// scales for the same MVL bytes. Without explicit units leave volume unavailable.
private final class ZoneInfo: NSObject, XMLParserDelegate {
    var model: String?
    var scale: VolumeScale?
    private var readingModel = false
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        readingModel = elementName == "model"
        if readingModel { model = "" }
        if elementName == "zone", attributes["id"] == "1", attributes["value"] == "1", attributes["volmax"] == "82" {
            scale = ["1": .onkyoWhole, "0.5": .onkyoHalf][attributes["volstep"] ?? ""]
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if readingModel { model?.append(string) }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        readingModel = false
    }
}
