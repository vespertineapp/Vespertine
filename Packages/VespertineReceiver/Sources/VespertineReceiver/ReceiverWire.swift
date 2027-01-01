// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum ReceiverFamily: Sendable, CaseIterable {
    case pioneer, onkyo

    var ports: [UInt16] { self == .pioneer ? [8102, 23] : [60128] }

    static func identify(_ name: String) -> (family: Self, model: String)? {
        let tokens = name.uppercased().split(whereSeparator: { $0.isWhitespace || "()[]".contains($0) })
        let candidates = tokens.compactMap { token -> (Self, String)? in
            let model = String(token)
            guard model.count <= 30, model.contains(where: \.isNumber),
                  model.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 }) else { return nil }
            if ["SC-", "VSX-", "SC-LX"].contains(where: model.hasPrefix) { return (.pioneer, model) }
            if ["TX-", "DTR-", "DHC-", "DRX-", "PR-"].contains(where: model.hasPrefix) { return (.onkyo, model) }
            return nil
        }
        return candidates.count == 1 ? candidates[0] : nil
    }
}

/// Only these queries and a bounded main-zone volume can reach the control socket.
enum ReceiverQuery: CaseIterable, Sendable {
    case identity, power, input, mute, volume, listeningMode, video, audio

    func bytes(_ family: ReceiverFamily) -> Data? {
        switch family {
        case .pioneer:
            let command: String = switch self {
            case .identity: "?RGD"
            case .power: "?P"
            case .input: "?F"
            case .mute: "?M"
            case .volume: "?V"
            case .listeningMode: "?L"
            case .audio: "?AST"
            case .video: "?VST"
            }
            return Data((command + "\r").utf8)
        case .onkyo:
            let command: String = switch self {
            case .identity: "NRI"
            case .power: "PWR"
            case .input: "SLI"
            case .mute: "AMT"
            case .volume: "MVL"
            case .listeningMode: "LMD"
            case .audio: "IFA"
            case .video: "IFV"
            }
            return packet("!1" + command + "QSTN\r")
        }
    }

    static let discoverOnkyo = packet("!xECNQSTN\r")
}

private func packet(_ payload: String) -> Data {
    let bytes = Data(payload.utf8)
    var result = Data("ISCP".utf8)
    for value in [16, bytes.count, 1 << 24] {
        withUnsafeBytes(of: UInt32(value).bigEndian) { result.append(contentsOf: $0) }
    }
    return result + bytes
}

enum VolumeScale: Sendable, CaseIterable {
    case sc81, onkyoWhole, onkyoHalf

    var step: Double { self == .onkyoWhole ? 1 : 0.5 }
    var reference: Int { self == .sc81 ? 161 : Int(82 / step) }
    var maximum: Int { self == .sc81 ? 185 : Int(100 / step) }

    func decibels(_ raw: Int) -> Double? {
        guard (1...maximum).contains(raw) else { return nil } // zero is minimum / -∞
        return Double(raw - reference) * step
    }

    /// A relative gesture, rounded toward zero. Reject a stale starting level, including a
    /// change made with the physical knob while the user was dragging.
    func adjustment(start: Double, current: Double?, movement: Double) -> Data? {
        guard start == current, start.isFinite, movement.isFinite, movement != 0,
              start >= -82, start <= 0, (start / step).rounded() == start / step else { return nil }
        let initial = reference + Int(start / step)
        guard initial > 0 else { return nil }
        let delta = Int((max(-100, min(100, movement)) / step).rounded(.towardZero))
        let raw = min(reference, max(1, initial + delta))
        guard raw != initial else { return nil }
        if self == .sc81 { return Data(String(format: "%03dVL\r", raw).utf8) }
        return packet(String(format: "!1MVL%02X\r", raw))
    }
}

/// Each connection owns its own partial frame. Never accept an unbounded size from a peer.
struct ReplyStream {
    let family: ReceiverFamily
    private var buffer = Data()
    init(_ family: ReceiverFamily) { self.family = family }

    mutating func feed(_ data: Data) throws -> [String] {
        buffer.append(data)
        var lines = [String]()
        while !buffer.isEmpty {
            switch family {
            case .pioneer:
                guard let end = buffer.firstIndex(where: { $0 == 13 || $0 == 10 }) else {
                    if buffer.count > 4096 { throw ReceiverFailure.invalidReply }
                    return lines
                }
                if end > buffer.startIndex, let text = String(data: buffer[..<end], encoding: .ascii) { lines.append(text) }
                buffer.removeFirst(end - buffer.startIndex + 1)
            case .onkyo:
                guard buffer.count >= 16 else { return lines }
                func word(_ index: Int) -> Int {
                    buffer.dropFirst(index).prefix(4).reduce(0) { ($0 << 8) | Int($1) }
                }
                let header = word(4), count = word(8)
                guard buffer.starts(with: "ISCP".utf8), (16...64).contains(header), (5...65536).contains(count),
                      buffer[buffer.startIndex + 12] == 1 else { throw ReceiverFailure.invalidReply }
                guard buffer.count >= header + count else { return lines }
                let body = buffer.dropFirst(header).prefix(count)
                if body.starts(with: "!1".utf8) || body.starts(with: "!xECN".utf8) {
                    let text = String(decoding: body.dropFirst(2), as: UTF8.self)
                    lines.append(text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{19}\u{1a}\r\n\0 ")))
                }
                buffer.removeFirst(header + count)
            }
        }
        return lines
    }
}
