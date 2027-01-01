// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import VespertineReceiver

let idle = "AST0307000000000000000000000000000000000000000070000000000"
let plus = "AST1602" + "1111100010000000" + "00000" + "101000000000000000" + "02240000000"
let info = #"<response><device><model>TX-NR717</model><zonelist><zone id="1" value="1" volmax="82" volstep="1"/></zonelist></device></response>"#
let audio = "IFAHDMI 2,Dolby D+,48 kHz,5.1 ch,Stereo,2.0 ch,48 kHz,"

/// Independent reply encoder, including the terminators used by the receiver.
func frame(_ value: String) -> Data {
    let body = Array(("!1" + value + "\u{1a}\r\n").utf8)
    return Data([73, 83, 67, 80, 0, 0, 0, 16, 0, 0, UInt8(body.count >> 8), UInt8(body.count & 255),
                 1, 0, 0, 0] + body)
}

struct ReceiverTests {
    @Test func recordedStatusAndShortReplies() throws {
        var r = ReceiverReplies(.pioneer)
        for line in ["RGD<004><SC-81/CUXJ><A1>", "PWR0", "VOL136", "MUT1", "FN06", "LM0110", idle] {
            try r.accept(line)
        }
        #expect(r.status.model == "SC-81")
        #expect(r.status.poweredOn == true && r.status.muted == false)
        #expect(r.status.volumeDB == -12.5)
        #expect(r.status.listeningMode == "Stereo")
        #expect(r.status.input == "SAT/CBL")
        #expect(r.status.inputCodec == .pcm && !r.status.hasSignal)
        #expect(r.status.channelsOut == nil)
        try r.accept(plus)
        #expect(r.status.channelsIn == 6 && r.status.channelsOut == 2)
        #expect(r.status.inputCodec == .dolbyDigitalPlus && r.status.rateHz == 48000)
        try r.accept("AST1701101")
        #expect(r.status.inputCodec == .trueHD && r.status.rateHz == 44100)
        #expect(r.status.channelsIn == nil && r.status.channelsOut == nil)
        try r.accept("AST0302ABC")
        #expect(r.status.inputCodec == nil && r.status.rateHz == nil)
        try r.accept("VOL000")
        #expect(r.status.volumeDB == nil)
        #expect(throws: ReceiverFailure.busy) { try r.accept("B00") }
    }

    @Test func onkyoFieldsAndMissingData() throws {
        var r = ReceiverReplies(.onkyo)
        try r.accept("MVL2A")
        #expect(r.status.volumeDB == nil)
        for line in ["NRI" + info, "PWR01", "AMT00", "SLI10", "LMD01", "IFVHDMI 2,1080p", audio] {
            try r.accept(line)
        }
        #expect(r.status.model == "TX-NR717")
        #expect(r.status.poweredOn == true && r.status.muted == false)
        #expect(r.status.input == "BD/DVD" && r.status.volumeDB == -40)
        #expect(r.status.listeningMode == "Stereo")
        #expect(r.status.videoPort == "HDMI 2" && r.status.audioPort == "HDMI 2")
        #expect(r.status.inputCodec == .dolbyDigitalPlus && r.status.rateHz == 48000)
        #expect(r.status.channelsIn == 6 && r.status.channelsOut == 2)
        try r.accept("IFAHDMI 1,Multich PCM,44.1kHz,8ch,Stereo,2ch")
        #expect(r.status.channelsIn == 8 && r.status.inputCodec == .pcm && r.status.rateHz == 44100)
        try r.accept("IFAN/A")
        #expect(!r.status.hasSignal && r.status.channelsOut == nil)
        try r.accept("MVLN/A")
        #expect(r.status.volumeDB == nil)
        #expect(ReceiverReplies.channels("7.1.4 ch") == 12)
        #expect(ReceiverReplies.channels("7...1") == nil)
        #expect(ReceiverReplies.rate("nan") == nil && ReceiverReplies.rate("1e312") == nil)
        #expect(ReceiverCodec.parse("Dolby D") == .dolbyDigital)
        #expect(ReceiverCodec.parse("E-AC-3") == .dolbyDigitalPlus)
        #expect(ReceiverCodec.parse("TrueHD") == .trueHD)
        #expect(ReceiverCodec.parse("DTS-HD MA") == .dtsHD)
        #expect(ReceiverCodec.parse("Unknown") == nil)
    }

    @Test func everySplit() throws {
        for family in ReceiverFamily.allCases {
            let data = family == .pioneer ? Data("VOL136\r\nLM0110\r\n".utf8) : frame(audio) + frame("MVL2A")
            for i in 0...data.count {
                var stream = ReplyStream(family)
                let a = try stream.feed(data.prefix(i))
                let b = try stream.feed(data.dropFirst(i))
                #expect(a + b == (family == .pioneer ? ["VOL136", "LM0110"] : [audio, "MVL2A"]))
            }
        }
        var stream = ReplyStream(.onkyo)
        var huge = frame("PWR01")
        huge[8] = 127
        #expect(throws: ReceiverFailure.invalidReply) { try stream.feed(huge) }
        var text = ReplyStream(.pioneer)
        #expect(throws: ReceiverFailure.invalidReply) { try text.feed(Data(repeating: 65, count: 4097)) }
    }

    @Test func discoveryNeverGuesses() throws {
        #expect(ReceiverFamily.identify("Pioneer Elite SC-81")?.model == "SC-81")
        #expect(ReceiverFamily.identify("tx-nr717")?.family == .onkyo)
        #expect(ReceiverFamily.identify("SC-81 TX-NR717") == nil)
        #expect(ReceiverFamily.identify("HDMI") == nil)
        let a = try #require(ReceiverDiscovery.parse(frame("ECNTX-NR717/60128/DX/"), from: "127.0.0.1", family: .onkyo))
        let b = ReceiverEndpoint(host: "127.0.0.2", advertisedModel: "TX-NR717")
        #expect(try ReceiverDiscovery.select([a,a], model: "TX-NR717") == a)
        #expect(throws: ReceiverFailure.ambiguous) { try ReceiverDiscovery.select([a,b], model: "TX-NR717") }
        #expect(throws: ReceiverFailure.wrongDevice) { try ReceiverDiscovery.select([a], model: "TX-NR71") }
        #expect(ReceiverDiscovery.parse(frame("ECNTX-NR717/23/DX/"), from: a.host, family: .onkyo) == nil)
        for host in ["example.com", "8.8.8.8", "192.168.0.5:23", "255.255.255.255", "10.1.1.1\rPF", ""] {
            #expect(!ReceiverDiscovery.validAddress(host))
        }
        // The reply an SC-81 gives.
        func ssdp(_ location: String) -> Data {
            Data("HTTP/1.1 200 OK\r\nEXT:\r\nLOCATION: \(location)\r\nSERVER: KnOS/3.2 UPnP/1.0 DMP/3.5\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n".utf8)
        }
        let reply = ReceiverDiscovery.parse(ssdp("http://127.0.0.1:8080/description.xml"), from: a.host, family: .pioneer)
        #expect(reply?.host == a.host && reply?.description?.port == 8080)
        #expect(ReceiverDiscovery.parse(ssdp("http://8.8.8.8/d.xml"), from: "8.8.8.8", family: .pioneer) == nil)
        for elsewhere in ["http://example.com/", "http://127.0.0.2/d.xml", "https://127.0.0.1/d.xml", "http://me@127.0.0.1/d.xml", ""] {
            #expect(ReceiverDiscovery.parse(ssdp(elsewhere), from: a.host, family: .pioneer) == nil)
        }
    }

    @Test func descriptionNamesThePioneer() {
        func model(_ maker: String, _ name: String) -> String? {
            ReceiverDiscovery.pioneerModel(Data("<root><device><friendlyName>SC-99</friendlyName><manufacturer>\(maker)</manufacturer><modelName>\(name)</modelName></device></root>".utf8))
        }
        #expect(model("PIONEER CORPORATION", "SC-81/CUXJ") == "SC-81")
        #expect(model("PIONEER CORPORATION", "VSX-1021") == "VSX-1021")
        #expect(model("Another maker", "SC-81/CUXJ") == nil)
        #expect(model("PIONEER CORPORATION", "N-50") == nil)
        #expect(ReceiverDiscovery.pioneerModel(Data("<manufacturer>PIONEER".utf8)) == nil)
    }

    @Test func fixedCommandSet() throws {
        let pioneer = ReceiverQuery.allCases.compactMap { $0.bytes(.pioneer) }.map { String(decoding: $0, as: UTF8.self) }
        #expect(pioneer == ["?RGD\r", "?P\r", "?F\r", "?M\r", "?V\r", "?L\r", "?VST\r", "?AST\r"])
        let onkyo = ReceiverQuery.allCases.compactMap { $0.bytes(.onkyo) }
        #expect(onkyo.map { String(decoding: $0.dropFirst(16), as: UTF8.self) } ==
                ["NRI","PWR","SLI","AMT","MVL","LMD","IFV","IFA"].map { "!1" + $0 + "QSTN\r" })
        #expect(String(decoding: ReceiverQuery.discoverOnkyo.dropFirst(16), as: UTF8.self) == "!xECNQSTN\r")
        for scale in VolumeScale.allCases {
            for n in 1...scale.reference {
                let level = try #require(scale.decibels(n))
                for drag in [-100.0, -1.2, -0.5, 0.0, 0.49, 0.75, 1, 5.7, 100] {
                    guard let bytes = scale.adjustment(start: level, current: level, movement: drag) else {
                        #expect(abs(drag) < scale.step || (drag < 0 ? n == 1 : n == scale.reference))
                        continue
                    }
                    let text = String(decoding: bytes.dropFirst(scale == .sc81 ? 0 : 16), as: UTF8.self)
                    let code: Int
                    if scale == .sc81 {
                        #expect(text.count == 6 && text.hasSuffix("VL\r"))
                        code = try #require(Int(text.prefix(3)))
                    } else {
                        #expect(text.count == 8 && text.hasPrefix("!1MVL") && text.hasSuffix("\r"))
                        code = try #require(Int(text.dropFirst(5).prefix(2), radix: 16))
                    }
                    let result = try #require(scale.decibels(code))
                    #expect(result <= 0 && abs(result - level) <= abs(drag))
                    #expect((result - level) * drag > 0)
                }
            }
            for invalid in [Double.nan, .infinity, -.infinity, 0] {
                #expect(scale.adjustment(start: -20, current: -20, movement: invalid) == nil)
            }
            #expect(scale.adjustment(start: -20, current: -40, movement: 3) == nil)
            #expect(scale.adjustment(start: -20, current: nil, movement: 3) == nil)
        }
    }
}

struct VerdictTests {
    let plan = ReceiverPlan(codec: .dolbyDigitalPlus, rateHz: 48000, channels: 6)

    @Test func lockAndMissingFields() throws {
        var r = ReceiverReplies(.pioneer)
        try r.accept(idle)
        #expect(ReceiverVerdict.compare(plan, with: r.status, elapsed: .seconds(8)) == .unknown)
        try r.accept(plus)
        #expect(ReceiverVerdict.compare(plan, with: r.status, elapsed: .milliseconds(999)) == .unknown)
        #expect(ReceiverVerdict.compare(plan, with: r.status, elapsed: .seconds(1)) == .confirmed)
        for mask in 1...7 {
            var report = r.status
            if mask & 1 != 0 { report.inputCodec = nil }
            if mask & 2 != 0 { report.rateHz = nil }
            if mask & 4 != 0 { report.channelsIn = nil }
            #expect(ReceiverVerdict.compare(plan, with: report, elapsed: .seconds(4)) == .unknown)
        }
        for field in 0...2 {
            var report = r.status
            if field == 0 { report.inputCodec = .pcm }
            if field == 1 { report.rateHz = 44100 }
            if field == 2 { report.channelsIn = 2 }
            #expect(ReceiverVerdict.compare(plan, with: report, elapsed: .milliseconds(3999)) == .unknown)
            #expect(ReceiverVerdict.compare(plan, with: report, elapsed: .seconds(4)) == .different)
        }
        try r.accept("AST0306")
        #expect(ReceiverVerdict.compare(plan, with: r.status, elapsed: .seconds(4)) == .different)
        try r.accept("PWR1")
        #expect(ReceiverVerdict.compare(plan, with: r.status, elapsed: .seconds(10)) == .unknown)
    }

    @Test func ratesAndChannels() throws {
        let rates = [44100, 48000, 88200, 96000, 176400, 192000]
        for rate in rates {
            let sent = ReceiverPlan(codec: .pcm, rateHz: rate, channels: 8)
            for actual in rates {
                for layout in ["8", "7.1", "5.1"] {
                    var r = ReceiverReplies(.onkyo)
                    try r.accept("IFAHDMI,PCM,\(actual) Hz,\(layout) ch,Stereo,2 ch")
                    let verdict = ReceiverVerdict.compare(sent, with: r.status, elapsed: .seconds(5))
                    #expect(verdict == (actual == rate && layout != "5.1" ? .confirmed : .different))
                }
            }
        }
    }

    /// An SC-81 decodes the 7.1 bed of an Atmos song and calls it TrueHD. An Atmos receiver names the objects.
    @Test func atmosSong() throws {
        let sent = ReceiverPlan(codec: .trueHD, rateHz: 48000, channels: 8, atmos: true)
        for (report, expected) in [("Dolby TrueHD,48 kHz,7.1", ReceiverVerdict.confirmed), ("Atmos,48 kHz,7.1.4", .confirmed),
                                   ("Atmos,48 kHz,---", .confirmed), ("Atmos,44.1 kHz,7.1.4", .different),
                                   ("PCM,48 kHz,7.1", .different), ("Dolby TrueHD,48 kHz,2.0", .different)] {
            var r = ReceiverReplies(.onkyo)
            try r.accept("IFAHDMI,\(report) ch,Stereo,2 ch")
            #expect(ReceiverVerdict.compare(sent, with: r.status, elapsed: .seconds(5)) == expected, "\(report)")
        }
    }

    @Test func noInferenceFromListeningMode() throws {
        var r = ReceiverReplies(.onkyo)
        try r.accept("IFAHDMI,Atmos,48 kHz,5.1,Dolby D+,5.1")
        #expect(ReceiverVerdict.compare(plan, with: r.status, elapsed: .seconds(5)) == .unknown)
        try r.accept("IFAOptical,Dolby D+,48 kHz,5.1,Stereo,2.0")
        #expect(ReceiverVerdict.compare(plan, with: r.status, elapsed: .seconds(5)) == .unknown)
        try r.accept("IFAHDMI,PCM,48 kHz,5.1,Dolby D+,5.1")
        #expect(ReceiverVerdict.compare(plan, with: r.status, elapsed: .seconds(5)) == .different)
    }
}
