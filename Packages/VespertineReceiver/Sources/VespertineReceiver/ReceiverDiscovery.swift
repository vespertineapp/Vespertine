// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Network

struct ReceiverEndpoint: Sendable, Hashable {
    let host: String
    var advertisedModel: String?
}

enum ReceiverDiscovery {
    static let search = Data([
        "M-SEARCH * HTTP/1.1", "HOST: 239.255.255.250:1900", "MAN: \"ssdp:discover\"", "MX: 1",
        "ST: urn:schemas-upnp-org:device:MediaRenderer:1", "", ""
    ].joined(separator: "\r\n").utf8)

    static func validAddress(_ host: String) -> Bool {
        guard let ip = IPv4Address(host), ip.debugDescription == host else { return false }
        let bytes = Array(ip.rawValue)
        return bytes[0] == 10 || (bytes[0] == 192 && bytes[1] == 168)
            || (bytes[0] == 172 && (16...31).contains(bytes[1]))
            || (bytes[0] == 169 && bytes[1] == 254) || bytes[0] == 127
    }

    static func parse(_ data: Data, from host: String, family: ReceiverFamily) -> ReceiverEndpoint? {
        guard validAddress(host) else { return nil }
        switch family {
        case .pioneer:
            // Never follow LOCATION or trust an advertised control port. Verify the
            // responder on the control socket before requesting any status.
            let lines = String(decoding: data, as: UTF8.self).lowercased().components(separatedBy: "\r\n")
            guard lines.first?.hasPrefix("http/1.1 200") == true,
                  lines.contains(where: { $0.hasPrefix("st:") && $0.contains(":device:mediarenderer:") }),
                  lines.contains(where: { $0.hasPrefix("server:") && $0.contains("pioneer") }) else { return nil }
            return ReceiverEndpoint(host: host)
        case .onkyo:
            var stream = ReplyStream(.onkyo)
            guard let reply = try? stream.feed(data).first, reply.hasPrefix("ECN") else { return nil }
            let parts = reply.dropFirst(3).split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count >= 2, parts[1] == "60128",
                  let parsed = ReceiverFamily.identify(String(parts[0])), parsed.family == .onkyo else { return nil }
            return ReceiverEndpoint(host: host, advertisedModel: parsed.model)
        }
    }

    static func select(_ replies: Set<ReceiverEndpoint>, model: String) throws -> ReceiverEndpoint {
        let matches = replies.filter { $0.advertisedModel == nil || $0.advertisedModel == model }
        guard let only = matches.first else { throw replies.isEmpty ? ReceiverFailure.unavailable : .wrongDevice }
        guard matches.count == 1 else { throw ReceiverFailure.ambiguous }
        return only
    }

    /// One short discovery window per connection. A datagram socket accepts replies
    /// from multiple addresses, including unicast replies to the broadcast.
    static func find(_ family: ReceiverFamily, model: String, address: String?) async throws -> ReceiverEndpoint {
        if let address {
            guard validAddress(address) else { throw ReceiverFailure.invalidAddress }
            return ReceiverEndpoint(host: address)
        }
        let host = family == .pioneer ? "239.255.255.250" : "255.255.255.255"
        let port: UInt16 = family == .pioneer ? 1900 : 60128
        let replies = try await collect(family, host: host, port: port, window: .milliseconds(1600))
        return try select(replies, model: model)
    }

    static func collect(_ family: ReceiverFamily, host: String, port: UInt16,
                        window: Duration) async throws -> Set<ReceiverEndpoint> {
        try Task.checkCancellation()
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { throw ReceiverFailure.unavailable }
        defer { close(fd) }
        var enable: Int32 = 1
        if family == .onkyo {
            guard setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &enable, socklen_t(MemoryLayout.size(ofValue: enable))) == 0
            else { throw ReceiverFailure.unavailable }
        }
        var target = sockaddr_in()
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &target.sin_addr) == 1 else { throw ReceiverFailure.invalidAddress }
        let bytes = Array(family == .pioneer ? search : ReceiverQuery.discoverOnkyo)
        try Task.checkCancellation()
        let sent = withUnsafePointer(to: &target) { address in
            address.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard sent == bytes.count else { throw ReceiverFailure.unavailable }
        let deadline = ContinuousClock.now + window
        var replies = Set<ReceiverEndpoint>()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            var sender = sockaddr_in()
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &sender) { address in
                address.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, &buffer, buffer.count, MSG_DONTWAIT, $0, &size)
                }
            }
            if count < 0 {
                guard errno == EAGAIN || errno == EINTR else { throw ReceiverFailure.unavailable }
                try await Task.sleep(for: .milliseconds(40))
                continue
            }
            let ip = withUnsafeBytes(of: sender.sin_addr) { $0.map(String.init).joined(separator: ".") }
            if let reply = parse(Data(buffer.prefix(count)), from: ip, family: family) { replies.insert(reply) }
            if replies.count > 64 { throw ReceiverFailure.ambiguous }
        }
        return replies
    }
}
