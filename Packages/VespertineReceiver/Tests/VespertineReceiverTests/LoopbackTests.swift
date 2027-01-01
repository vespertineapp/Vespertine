// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import VespertineReceiver

private struct Loopback {
    let fd: Int32
    let port: UInt16

    init(_ kind: Int32) throws {
        let socketFD = socket(AF_INET, kind, 0)
        guard socketFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                guard bind(socketFD, $0, size) == 0 else { return Int32(-1) }
                return getsockname(socketFD, $0, &size)
            }
        }
        guard result == 0, fcntl(socketFD, F_SETFL, O_NONBLOCK) == 0, kind != SOCK_STREAM || listen(socketFD, 1) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            close(socketFD)
            throw error
        }
        fd = socketFD
        port = UInt16(bigEndian: address.sin_port)
    }

    static func permitted(_ kind: Int32) -> Bool {
        do {
            let server = try Loopback(kind)
            close(server.fd)
            return true
        } catch let error as POSIXError where [.EPERM, .EACCES].contains(error.code) {
            return false
        } catch { return true } // Surface all other errors in the test.
    }
}

@MainActor
struct LoopbackTests {
    @Test(.enabled(if: Loopback.permitted(SOCK_STREAM), "Loopback TCP bind denied"), arguments: ReceiverFamily.allCases)
    func tcp(_ family: ReceiverFamily) async throws {
        let server = try Loopback(SOCK_STREAM)
        defer { close(server.fd) }
        let link = ReceiverLink(find: { _, _, _ in ReceiverEndpoint(host: "127.0.0.1") },
                                connect: { host, _ in ControlSocket(host: host, port: server.port) },
                                queryDelay: .milliseconds(5), changed: { _ in })
        defer { link.stop() }
        let pioneer = family == .pioneer
        link.configure(enabled: true, hdmiName: pioneer ? "SC-81" : "TX-NR717")
        let deadline = ContinuousClock.now + .seconds(2)
        var peer: Int32 = -1
        while peer < 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            peer = accept(server.fd, nil, nil)
        }
        try #require(peer >= 0)
        defer { close(peer) }
        var noPipe: Int32 = 1
        setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &noPipe, 4)
        let requests = ReceiverQuery.allCases.compactMap { $0.bytes(family) }
        let answers = pioneer
            ? ["RGD<004><SC-81/CUXJ><A1>", "PWR0", "FN19", "MUT1", "VOL121", "LM0110", "VST409", plus]
            : ["NRI" + info, "PWR01", "SLI10", "AMT00", "MVL3E", "LMD00", "IFVHDMI 2,1080p", audio]
        var buffer = [UInt8](repeating: 0, count: 4096)
        var pending = Data()
        var count = 0
        while ContinuousClock.now < deadline, count < 8 {
            try await Task.sleep(for: .milliseconds(5))
            let n = recv(peer, &buffer, buffer.count, MSG_DONTWAIT)
            if n > 0 { pending.append(contentsOf: buffer.prefix(n)) }
            while let index = requests.firstIndex(where: { pending.starts(with: $0) }) {
                pending.removeFirst(requests[index].count)
                let answer = answers[index]
                let bytes = pioneer ? Data((answer + "\r\n").utf8) : frame(answer)
                try #require(bytes.withUnsafeBytes { send(peer, $0.baseAddress, $0.count, 0) } == bytes.count)
                count += 1
            }
        }
        #expect(count == 8)
        while ContinuousClock.now < deadline {
            if case .linked(let status, _) = link.state, status.inputCodec == .dolbyDigitalPlus {
                #expect(status.volumeDB == -20 && status.channelsIn == 6)
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Missing audio reply")
    }

    /// The player that answered describes itself over HTTP: a Pioneer is kept with its model, another maker isn't.
    @Test(.enabled(if: Loopback.permitted(SOCK_STREAM), "Loopback TCP bind denied"), arguments: [("PIONEER CORPORATION", true), ("Someone else", false)])
    func description(_ maker: String, _ kept: Bool) async throws {
        let server = try Loopback(SOCK_STREAM)
        defer { close(server.fd) }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/description.xml"))
        async let found = ReceiverDiscovery.describe([ReceiverEndpoint(host: "127.0.0.1", description: url)])
        let deadline = ContinuousClock.now + .seconds(2)
        var peer: Int32 = -1
        while peer < 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            peer = accept(server.fd, nil, nil)
        }
        try #require(peer >= 0)
        var noPipe: Int32 = 1
        setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &noPipe, 4)
        var request = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while ContinuousClock.now < deadline, request.range(of: Data("\r\n\r\n".utf8)) == nil {
            try await Task.sleep(for: .milliseconds(5))
            let n = recv(peer, &buffer, buffer.count, MSG_DONTWAIT)
            if n > 0 { request.append(contentsOf: buffer.prefix(n)) }
        }
        #expect(request.starts(with: Data("GET /description.xml HTTP/1.1\r\n".utf8)))
        let body = "<root><device><manufacturer>\(maker)</manufacturer><modelName>SC-81/CUXJ</modelName></device></root>"
        let reply = Data("HTTP/1.1 200 OK\r\nContent-Type: text/xml\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
        #expect(reply.withUnsafeBytes { send(peer, $0.baseAddress, $0.count, 0) } == reply.count)
        close(peer)
        #expect(await found == (kept ? [ReceiverEndpoint(host: "127.0.0.1", advertisedModel: "SC-81")] : []))
    }

    @Test(.enabled(if: Loopback.permitted(SOCK_DGRAM), "Loopback UDP bind denied"), arguments: ReceiverFamily.allCases)
    func udp(_ family: ReceiverFamily) async throws {
        let server = try Loopback(SOCK_DGRAM)
        defer { close(server.fd) }
        async let replies = ReceiverDiscovery.collect(family, host: "127.0.0.1", port: server.port, window: .milliseconds(500))
        let deadline = ContinuousClock.now + .milliseconds(400)
        var buffer = [UInt8](repeating: 0, count: 4096)
        var source = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        var n = -1
        while n < 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            n = withUnsafeMutablePointer(to: &source) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(server.fd, &buffer, buffer.count, 0, $0, &size)
                }
            }
        }
        try #require(n > 0)
        #expect(Data(buffer.prefix(n)) == (family == .pioneer ? ReceiverDiscovery.search : ReceiverQuery.discoverOnkyo))
        let reply = family == .pioneer
            ? Data("HTTP/1.1 200 OK\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\nLOCATION: http://127.0.0.1:8080/description.xml\r\n\r\n".utf8)
            : frame("ECNTX-NR717/60128/DX/")
        let sent = withUnsafePointer(to: &source) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { peer in
                reply.withUnsafeBytes { sendto(server.fd, $0.baseAddress, $0.count, 0, peer, size) }
            }
        }
        #expect(sent == reply.count)
        let found = try await replies
        #expect(found.map(\.host) == ["127.0.0.1"])
    }
}
