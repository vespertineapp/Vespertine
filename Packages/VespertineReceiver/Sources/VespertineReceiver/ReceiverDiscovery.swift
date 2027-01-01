// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Network

struct ReceiverEndpoint: Sendable, Hashable {
    let host: String
    var advertisedModel: String?
    /// Where a UPnP player that answered the search describes itself, always on the same host.
    var description: URL?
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
            // Every UPnP player answers. The reply doesn't have to name its maker (an SC-81 signs as
            // "KnOS/3.2 UPnP/1.0 DMP/3.5"), so its description decides. Only on the host that answered.
            let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
            guard lines.first?.lowercased().hasPrefix("http/1.1 200") == true,
                  lines.contains(where: { $0.lowercased().hasPrefix("st:") && $0.lowercased().contains(":device:mediarenderer:") }),
                  let location = lines.first(where: { $0.lowercased().hasPrefix("location:") })?
                      .dropFirst(9).trimmingCharacters(in: .whitespaces),
                  let url = URL(string: location), url.scheme?.lowercased() == "http", url.host() == host,
                  url.user() == nil, url.password() == nil else { return nil }
            return ReceiverEndpoint(host: host, description: url)
        case .onkyo:
            var stream = ReplyStream(.onkyo)
            guard let reply = try? stream.feed(data).first, reply.hasPrefix("ECN") else { return nil }
            let parts = reply.dropFirst(3).split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count >= 2, parts[1] == "60128",
                  let parsed = ReceiverFamily.identify(String(parts[0])), parsed.family == .onkyo else { return nil }
            return ReceiverEndpoint(host: host, advertisedModel: parsed.model)
        }
    }

    /// The model in a Pioneer receiver's UPnP description ("SC-81" from "SC-81/CUXJ"), nil for anything else.
    static func pioneerModel(_ description: Data) -> String? {
        let text = String(decoding: description, as: UTF8.self)
        func field(_ name: String) -> String? {
            guard let open = text.range(of: "<\(name)>"),
                  let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
            return text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard field("manufacturer")?.lowercased().contains("pioneer") == true,
              let name = field("modelName")?.split(separator: "/").first,
              let parsed = ReceiverFamily.identify(String(name)), parsed.family == .pioneer else { return nil }
        return parsed.model
    }

    /// Ask each player that answered for its description and keep the Pioneer receivers.
    static func describe(_ replies: Set<ReceiverEndpoint>) async -> Set<ReceiverEndpoint> {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 3
        configuration.connectionProxyDictionary = [:]
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return await withTaskGroup(of: ReceiverEndpoint?.self) { group in
            for reply in replies {
                guard let url = reply.description else { continue }
                group.addTask {
                    guard let (bytes, response) = try? await session.bytes(from: url),
                          (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                    var data = Data()
                    do {
                        for try await byte in bytes {
                            data.append(byte)
                            if data.count >= 65_536 { break }
                        }
                    } catch { return nil }
                    return pioneerModel(data).map { ReceiverEndpoint(host: reply.host, advertisedModel: $0) }
                }
            }
            var found = Set<ReceiverEndpoint>()
            for await endpoint in group { if let endpoint { found.insert(endpoint) } }
            return found
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    static func select(_ replies: Set<ReceiverEndpoint>, model: String) throws -> ReceiverEndpoint {
        let matches = replies.filter { $0.advertisedModel == nil || $0.advertisedModel == model }
        guard let only = matches.first else { throw replies.isEmpty ? ReceiverFailure.unavailable : .wrongDevice }
        guard matches.count == 1 else { throw ReceiverFailure.ambiguous }
        return only
    }

    /// One short discovery window per connection, asked twice. A datagram socket accepts replies
    /// from multiple addresses, including unicast replies to the broadcast.
    static func find(_ family: ReceiverFamily, model: String, address: String?) async throws -> ReceiverEndpoint {
        if let address {
            guard validAddress(address) else { throw ReceiverFailure.invalidAddress }
            return ReceiverEndpoint(host: address)
        }
        let host = family == .pioneer ? "239.255.255.250" : "255.255.255.255"
        let port: UInt16 = family == .pioneer ? 1900 : 60128
        let replies = try await collect(family, host: host, port: port, window: .seconds(2))
        return try select(family == .pioneer ? await describe(replies) : replies, model: model)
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
        func ask() -> Bool {
            withUnsafePointer(to: &target) { address in
                address.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            } == bytes.count
        }
        guard ask() else { throw ReceiverFailure.unavailable }
        // Wi-Fi can lose the one datagram, so it goes out a second time.
        var again: ContinuousClock.Instant? = .now + window / 4
        let deadline = ContinuousClock.now + window
        var replies = Set<ReceiverEndpoint>()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let due = again, ContinuousClock.now >= due {
                again = nil
                _ = ask()
            }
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
