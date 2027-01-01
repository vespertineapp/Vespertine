// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import VespertineReceiver

@MainActor
private final class FakeReceiver: ReceiverSocket {
    let family: ReceiverFamily
    var writes = [String]()
    var discoveries = 0
    var ports = [UInt16]()
    var closed = false
    var event: (@MainActor @Sendable (SocketEvent) -> Void)?
    var ignoreVolume = false
    var ignoreMute = false
    var muted = false
    var input = "FN19"
    var identity: String?
    var busy = false
    var refuseFirstPort = false

    init(_ family: ReceiverFamily) { self.family = family }

    func link() -> ReceiverLink {
        ReceiverLink(find: { [self] _, _, _ in
            discoveries += 1
            return ReceiverEndpoint(host: "127.0.0.1")
        }, connect: { [self] _, port in
            ports.append(port)
            return self
        }, queryDelay: .milliseconds(2), changed: { _ in })
    }

    func start(_ event: @escaping @MainActor @Sendable (SocketEvent) -> Void) {
        self.event = event
        closed = false
        event(refuseFirstPort && ports.last == 8102 ? .closed : .ready)
    }

    func close() { closed = true }

    func push(_ line: String) {
        let bytes = family == .pioneer ? Data((line + "\r\n").utf8) : frame(line)
        event?(.bytes(bytes.prefix(2)))
        event?(.bytes(bytes.dropFirst(2)))
    }

    func write(_ bytes: Data) {
        let command = String(decoding: bytes.dropFirst(family == .pioneer ? 0 : 18).dropLast(), as: UTF8.self)
        writes.append(command)
        if busy { push("B00"); return }
        if ignoreMute && command == "?M" { return }
        if ignoreVolume && ["?V", "MVLQSTN"].contains(command) { return }
        let responses = [
            "?RGD": identity ?? "RGD<004><SC-81/CUXJ><A1>", "?P": "PWR0", "?M": muted ? "MUT0" : "MUT1", "?F": input,
            "?AST": plus, "?V": "VOL121", "?L": "LM0110", "?VST": "VST409",
            "NRIQSTN": "NRI" + info, "PWRQSTN": "PWR01", "AMTQSTN": muted ? "AMT01" : "AMT00", "SLIQSTN": "SLI10",
            "IFAQSTN": audio, "MVLQSTN": "MVL3E", "LMDQSTN": "LMD00", "IFVQSTN": "IFVHDMI 2,1080p"
        ]
        if let reply = responses[command] { push(reply) }
    }
}

@MainActor
struct ReceiverLinkTests {
    private func eventually(_ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }

    @Test func discoveredVolumeNeedsPlaybackConfirmationOnEveryLink() async throws {
        let server = FakeReceiver(.pioneer)
        let link = server.link()
        link.configure(enabled: true, hdmiName: "SC-81")
        try await eventually { server.writes.last == "?AST" }
        link.adjustVolume(session: link.volumeSession, from: -20, by: 1)
        #expect(server.writes.count == 8)
        guard case .linked(let report, _) = link.state else { Issue.record("Missing receiver"); return }
        #expect(report.volumeDB == -20 && !report.canAdjustVolume && report.address == "127.0.0.1")
        link.formatChanged(.init(codec: .dolbyDigitalPlus, rateHz: 48000, channels: 6))
        server.push(plus)
        try await eventually {
            if case .linked(_, .confirmed) = link.state { return true }
            return false
        }
        link.formatChanged(nil)
        link.adjustVolume(session: link.volumeSession, from: -20, by: 1)
        #expect(server.writes.last == "123VL")
        server.push("VOL123")
        link.configure(enabled: true, hdmiName: "SC-81")
        try await eventually { server.writes.last == "?AST" }
        link.adjustVolume(session: link.volumeSession, from: -20, by: 1)
        #expect(server.writes.last == "?AST")
        link.stop()
    }

    @Test func muteUnknownOrChangedBeforeReadback() async throws {
        for unknown in [true, false] {
            let server = FakeReceiver(.pioneer)
            server.ignoreMute = unknown
            let link = server.link()
            link.configure(enabled: true, hdmiName: "SC-81", address: "127.0.0.1")
            try await eventually { server.writes.last == "?AST" }
            server.ignoreVolume = true
            link.adjustVolume(session: link.volumeSession, from: -20, by: 1)
            if !unknown { server.push("MUT0") }
            server.push("VOL121")
            #expect(!server.writes.contains("123VL"))
            link.stop()
        }
    }

    @Test(arguments: ["FN17", "MUT0", "PWR1"])
    func changedDuringDrag(_ change: String) async throws {
        let server = FakeReceiver(.pioneer)
        let link = server.link()
        link.configure(enabled: true, hdmiName: "SC-81", address: "127.0.0.1")
        try await eventually { server.writes.last == "?AST" }
        let session = link.volumeSession
        server.push(change)
        #expect(session != link.volumeSession)
        server.push("FN19")
        server.push("MUT1")
        link.adjustVolume(session: session, from: -20, by: 10)
        #expect(!server.writes.contains("141VL"))
        link.stop()
    }

    @Test func freshInputAndMuteRequired() async throws {
        for missingMute in [true, false] {
            let server = FakeReceiver(.pioneer)
            let link = server.link()
            link.configure(enabled: true, hdmiName: "SC-81", address: "127.0.0.1")
            try await eventually { server.writes.last == "?AST" }
            server.ignoreMute = missingMute
            if !missingMute { server.input = "FN17" }
            link.adjustVolume(session: link.volumeSession, from: -20, by: 10)
            server.push("VOL121")
            #expect(!server.writes.contains("141VL"))
            link.stop()
        }
    }

    @Test func offMeansNoIO() async throws {
        let server = FakeReceiver(.pioneer)
        let link = server.link()
        #expect(link.state == .off)
        for address in [nil, "127.0.0.1"] {
            link.configure(enabled: false, hdmiName: "SC-81", address: address)
            link.formatChanged(.init(codec: .pcm, rateHz: 44100, channels: 2))
            link.adjustVolume(session: link.volumeSession, from: -20, by: 1)
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(server.discoveries == 0 && server.ports.isEmpty && server.writes.isEmpty)
        link.configure(enabled: true, hdmiName: "HDMI")
        #expect(link.state == .failed(.unsupported) && server.discoveries == 0)
        link.configure(enabled: true, hdmiName: "SC-81")
        link.stop()
        try await Task.sleep(for: .milliseconds(30))
        #expect(server.discoveries == 0 && server.ports.isEmpty && server.writes.isEmpty)
    }

    @Test(arguments: ReceiverFamily.allCases)
    func snapshotPushGestureAndOptOut(_ family: ReceiverFamily) async throws {
        let server = FakeReceiver(family)
        let link = server.link()
        let pioneer = family == .pioneer
        let model = pioneer ? "SC-81" : "TX-NR717"
        link.configure(enabled: true, hdmiName: model, address: "127.0.0.1")
        try await eventually { server.writes.count >= 8 }
        guard case let .linked(status, verdict) = link.state else { Issue.record("No status"); return }
        #expect(verdict == .unknown)
        #expect(status.model == model && status.volumeDB == -20)
        #expect(status.inputCodec == .dolbyDigitalPlus && status.channelsIn == 6)
        #expect(server.writes.count == 8)
        #expect(server.ports == [pioneer ? 8102 : 60128])
        server.muted = true
        server.push(pioneer ? "MUT0" : "AMT01")
        guard case .linked(let changed, _) = link.state else { Issue.record("Push dropped"); return }
        #expect(changed.muted == true && server.writes.count == 8)
        link.adjustVolume(session: link.volumeSession, from: -20, by: 1)
        #expect(server.writes.last == (pioneer ? "123VL" : "MVL3F"))
        server.push(pioneer ? "VOL123" : "MVL3F")
        for _ in 0..<30 { link.adjustVolume(session: link.volumeSession, from: -19, by: 1) }
        #expect(server.writes.count == 12)
        link.stop()
        #expect(server.closed)
        server.push(pioneer ? "VOL130" : "MVL40")
        link.adjustVolume(session: link.volumeSession, from: -19, by: 5)
        #expect(link.state == .off && server.writes.count == 12)
    }

    @Test func failuresAndFallback() async throws {
        let server = FakeReceiver(.pioneer)
        let link = server.link()
        server.identity = "RGD<004><SC-810/CUXJ><A1>"
        link.configure(enabled: true, hdmiName: "SC-81", address: "127.0.0.1")
        try await eventually { link.state == .failed(.wrongDevice) }
        #expect(server.writes == ["?RGD"] && server.closed)
        server.busy = true
        link.configure(enabled: true, hdmiName: "SC-81", address: "127.0.0.1")
        try await eventually { link.state == .failed(.busy) }
        server.busy = false
        server.identity = nil
        server.refuseFirstPort = true
        link.configure(enabled: true, hdmiName: "SC-81", address: "127.0.0.1")
        try await eventually { server.writes.last == "?AST" }
        #expect(server.ports.suffix(2) == [8102, 23])
        server.ignoreVolume = true
        link.adjustVolume(session: link.volumeSession, from: -20, by: 1)
        server.push("VOL101")
        #expect(server.writes.last == "?V")
        server.push("PWR1")
        guard case .linked(let report, .unknown) = link.state else { Issue.record("Expected standby"); return }
        #expect(report.poweredOn == false && report.volumeDB == nil && !report.hasSignal)
        server.event?(.closed)
        #expect(link.state == .failed(.disconnected))
    }

    @Test func uncertainVolumeIsNeverReplayed() async throws {
        let server = FakeReceiver(.pioneer)
        let link = server.link()
        link.configure(enabled: true, hdmiName: "SC-81", address: "127.0.0.1")
        try await eventually { server.writes.last == "?AST" }
        link.adjustVolume(session: link.volumeSession, from: -20, by: 30)
        #expect(server.writes.last == "161VL")
        try await eventually { link.state == .failed(.disconnected) }
        link.adjustVolume(session: link.volumeSession, from: -20, by: 1)
        link.configure(enabled: true, hdmiName: "SC-81", address: "127.0.0.1")
        try await eventually { server.writes.last == "?AST" }
        #expect(server.writes.filter { $0.hasSuffix("VL") } == ["161VL"])
        link.stop()
    }

    @Test func cancelPendingReadAcrossOutputSwitch() async throws {
        let server = FakeReceiver(.pioneer)
        let link = server.link()
        link.configure(enabled: true, hdmiName: "SC-81", address: "127.0.0.1")
        try await eventually { server.writes.last == "?AST" }
        server.ignoreVolume = true
        link.adjustVolume(session: link.volumeSession, from: -20, by: 5)
        #expect(server.writes.last == "?V")
        let oldEvent = server.event
        link.configure(enabled: false, hdmiName: "SC-81", address: "127.0.0.1")
        oldEvent?(.bytes(Data("VOL121\r\n".utf8)))
        #expect(link.state == .off && server.writes.last == "?V")
    }

    @Test func oneQueryAfterFormatSettles() async throws {
        let server = FakeReceiver(.onkyo)
        let link = server.link()
        link.configure(enabled: true, hdmiName: "TX-NR717")
        try await eventually { server.writes.last == "IFAQSTN" }
        let plan = ReceiverPlan(codec: .pcm, rateHz: 48000, channels: 2)
        for _ in 0..<8 { link.formatChanged(plan) }
        server.push(audio)
        try await Task.sleep(for: .milliseconds(1150))
        guard case .linked(_, .unknown) = link.state else { Issue.record("Premature mismatch"); return }
        try await Task.sleep(for: .seconds(3))
        try await eventually { server.writes.count == 9 }
        guard case .linked(_, .different) = link.state else { Issue.record("Missing mismatch"); return }
        #expect(server.writes.filter { $0 == "IFAQSTN" }.count == 2)
        link.stop()
    }
}
