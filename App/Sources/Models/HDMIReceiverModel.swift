// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation
import VespertineAudio
import VespertineReceiver

@MainActor
@Observable
final class HDMIReceiverModel {
    private struct Route: Equatable {
        let uid: String
        let name: String
        let address: String
    }
    private var route: Route?
    private var plan: ReceiverPlan?
    private(set) var state: ReceiverState = .off
    var session: UUID { link.volumeSession }
    @ObservationIgnored private lazy var link = ReceiverLink { [weak self] in self?.state = $0 }

    /// Follow real playback even while the inspector, output menu and main window are closed.
    func observe(_ app: AppModel) {
        let (next, format) = withObservationTracking {
            guard !app.settings.hdmiReceivers.isEmpty, let device = app.activeDevice, device.transport == .hdmi || device.transport == .displayPort,
                  let address = app.settings.receiverAddress(for: device.uid) else { return (nil as Route?, nil as ReceiverPlan?) }
            let path = app.player.isPlaying && !app.player.buffering ? app.player.signalPath : nil
            return (Route(uid: device.uid, name: device.name, address: address),
                    path?.deviceUID == device.uid ? path.flatMap(Self.format) : nil)
        } onChange: { [weak self, weak app] in
            Task { @MainActor in
                if let app { self?.observe(app) }
            }
        }
        plan = format
        if route != next {
            route = next
            reconnect()
        } else if next != nil {
            link.formatChanged(format)
        }
    }

    func reconnect() {
        guard let route else { link.stop(); return }
        link.configure(enabled: true, hdmiName: route.name, address: route.address.isEmpty ? nil : route.address, plan: plan)
    }

    func disconnect() {
        route = nil
        link.stop()
    }

    func adjust(uid: String, session: UUID, from: Double, by: Double) {
        guard self.session == session, route?.uid == uid else { return }
        link.adjustVolume(session: session, from: from, by: by)
    }

    static func format(_ path: SignalPath) -> ReceiverPlan? {
        guard path.renderer == nil, path.group == nil else { return nil }
        let plan = path.plan
        let codec: ReceiverCodec
        let rate: Double
        let channels: Int
        var atmos = false
        switch plan.mode {
        case .dop: return nil
        case .pcm:
            codec = plan.packed == nil ? .pcm : .trueHD
            rate = plan.deviceSampleRate
            channels = plan.packed?.channels ?? plan.deviceChannels
        case .bitstream:
            switch BitstreamFormat(codec: path.source.codec) {
            case .ac3: codec = .dolbyDigital
            case .eac3: codec = .dolbyDigitalPlus
            case .dts: codec = .dts
            case .truehd: codec = .trueHD
            case nil: return nil
            }
            rate = path.source.sampleRate
            // With Atmos the source counts the speakers Vespertine would render. The stream itself carries the bed.
            channels = path.source.bedChannels ?? path.source.channels
            atmos = path.source.codec.hasPrefix(DolbyAtmos.codecName)
        }
        guard (1...12000000).contains(rate), channels > 0 else { return nil }
        return ReceiverPlan(codec: codec, rateHz: Int(rate.rounded()), channels: channels, atmos: atmos)
    }

    func step(for path: SignalPath) -> SignalPathView.Step? {
        guard route?.uid == path.deviceUID, let plan, Self.format(path) == plan,
              case .linked(let status, let verdict) = state, status.poweredOn == true,
              status.hasSignal, let model = status.model, let codec = status.inputCodec else { return nil }
        return Self.step(plan: plan, model: model, codec: codec, rateHz: status.rateHz, channels: status.channelsIn,
                         listeningMode: status.listeningMode, verdict: verdict)
    }

    /// The signal path's last step. A match reads like the untouched steps before it (brass), a difference like a
    /// step that changes the signal (copper); until the receiver has locked, neither is claimed.
    static func step(plan: ReceiverPlan, model: String, codec: ReceiverCodec, rateHz: Int?, channels: Int?,
                     listeningMode: String?, verdict: ReceiverVerdict) -> SignalPathView.Step {
        let brand: String
        if model.hasPrefix("TX-") || model.hasPrefix("PR-") { brand = "Onkyo" }
        else if model.hasPrefix("D") { brand = "Integra" }
        else { brand = "Pioneer" }
        let name = "\(brand) \(model)"
        let received = Self.description(codec, rateHz, channels)
        var details = [String]()
        if verdict == .different {
            let sent = Self.description(plan.codec, plan.rateHz, plan.channels)
            details.append(String(localized: "Vespertine sent \(sent)."))
        }
        if let listeningMode {
            details.append(String(localized: "Plays it as: \(listeningMode)"))
        }
        let value: String
        let tone: SignalPathView.Step.Tone
        switch verdict {
        case .confirmed:
            value = String(localized: "confirmed", comment: "Signal path: the receiver reports the format Vespertine sent")
            tone = .good
        case .different:
            value = String(localized: "different", comment: "Signal path: the receiver reports another format than Vespertine sent")
            tone = .changed
        case .unknown:
            value = ""
            tone = .plain
        }
        return .init(title: String(localized: "\(name) receives \(received)"), detail: details.joined(separator: " "), value: value, tone: tone)
    }

    private static func description(_ codec: ReceiverCodec, _ hz: Int?, _ count: Int?) -> String {
        var fields = [codec.rawValue]
        // A no-break space: the rate never wraps away from its unit in the narrow inspector.
        if let hz { fields.append("\(SampleRate.format(Double(hz)))\u{00A0}kHz") }
        if let count { fields.append(ChannelLayouts.name(channels: count)) }
        return fields.joined(separator: ", ")
    }
}
