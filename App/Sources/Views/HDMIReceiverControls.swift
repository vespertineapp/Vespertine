// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import VespertineAudio
import VespertineReceiver

struct HDMIReceiverControls: View {
    @Environment(AppModel.self) private var model
    let device: OutputDevice
    @State private var address = ""

    var body: some View {
        let settings = model.settings
        let receiver = model.hdmiReceiver
        let saved = settings.receiverAddress(for: device.uid)
        Toggle(isOn: Binding(get: { saved != nil }, set: { enabled in
            if !enabled { receiver.disconnect() }
            settings.setReceiverAddress(enabled ? address : nil, for: device.uid)
        })) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Show what the receiver gets").font(Typeface.ui(12))
                Text("For a Pioneer or Onkyo receiver on this network: the signal path shows what it receives, and its volume is here.")
                    .font(Typeface.ui(10.5)).foregroundStyle(Palette.text3).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch).controlSize(.mini)
        .onAppear { address = saved ?? "" }

        if let saved {
            VStack(alignment: .leading, spacing: 6) {
                switch receiver.state {
                case .off, .connecting:
                    Text("Connecting…")
                    addressField(saved)
                case .failed(let reason):
                    Text(verbatim: message(reason, searched: saved.isEmpty)).fixedSize(horizontal: false, vertical: true)
                    addressField(saved)
                case .linked(let status, _):
                    if let name = status.model, let host = status.address {
                        Text(verbatim: "\(name) · \(host)").textSelection(.enabled)
                    }
                    if status.poweredOn == false {
                        Text("Receiver is in standby.")
                    } else if let level = status.volumeDB, level <= 0 {
                        if status.canAdjustVolume, let muted = status.muted {
                            let session = receiver.session
                            HDMIReceiverVolume(level: level, muted: muted) { start, delta in
                                receiver.adjust(uid: device.uid, session: session, from: start, by: delta)
                            }
                            .id(session)
                        } else {
                            HStack {
                                Text("Receiver volume")
                                Spacer()
                                Text(verbatim: "\(level.formatted(.number.precision(.fractionLength(1)))) dB")
                                if status.muted == true { Text("Muted") }
                            }
                            if !status.volumeTrusted {
                                Text("Volume unlocks when the receiver confirms playback.")
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } else {
                        Text("Connected")
                    }
                }
            }
            .font(Typeface.ui(10.5)).foregroundStyle(Palette.text3)
        }
    }

    /// Only while there is no link: an address to try, or an empty one to search this network again.
    private func addressField(_ saved: String) -> some View {
        HStack {
            TextField("Address", text: $address)
                .textFieldStyle(.roundedBorder)
                .onSubmit { connect(saved) }
            Button(action: { connect(saved) }) {
                if address.trimmingCharacters(in: .whitespaces).isEmpty { Text("Find Receiver") }
                else if saved != address { Text("Connect") } else { Text("Reconnect") }
            }
        }
        .font(Typeface.ui(12)).foregroundStyle(Palette.text)
        .controlSize(.small)
    }

    private func connect(_ saved: String) {
        address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if saved == address { model.hdmiReceiver.reconnect() }
        else { model.settings.setReceiverAddress(address, for: device.uid) }
    }

    private func message(_ failure: ReceiverFailure, searched: Bool) -> String {
        switch failure {
        case .ambiguous: String(localized: "Several receivers match. Enter an address.")
        case .unavailable where searched: String(localized: "No receiver found on this network. Enter its address.")
        case .unavailable: String(localized: "No answer at this address. Check that the receiver is on and on this network.")
        case .invalidAddress: String(localized: "Enter the receiver’s address on this network, like 192.168.1.20.")
        case .wrongDevice: String(localized: "The device at this address isn’t this output’s receiver.")
        case .unsupported: String(localized: "This output’s HDMI name doesn’t say which receiver it is. Pioneer and Onkyo models work.")
        case .busy: String(localized: "The receiver is busy. Try again in a moment.")
        case .disconnected: String(localized: "The connection was lost.")
        case .invalidReply: String(localized: "The receiver’s answer couldn’t be read.")
        }
    }
}

private struct HDMIReceiverVolume: View {
    let level: Double
    /// The receiver’s own mute. Its next volume step lifts it, so the row says so first.
    let muted: Bool
    let adjust: (Double, Double) -> Void
    @State private var start: Double?
    @State private var preview: Double?

    var body: some View {
        HStack {
            Text("Receiver volume").font(Typeface.ui(12)).foregroundStyle(Palette.text)
            BrassSlider(value: Binding(get: { ((preview ?? level) + 82) / 82 }, set: { preview = $0 * 82 - 82 }),
                        relativeDrag: true, accessibilityName: String(localized: "Receiver volume"),
                        accessibilityValueText: { _ in label }, accessibilityStep: 1 / 82,
                        onEditingChanged: { editing in
                            if editing { start = level; return }
                            if let start, let preview { adjust(start, preview - start) }
                            start = nil
                            preview = nil
                        })
                .focusable()
                .onKeyPress(.leftArrow) { adjust(level, -1); return .handled }
                .onKeyPress(.rightArrow) { adjust(level, 1); return .handled }
            Text(verbatim: label).font(Typeface.mono(10)).lineLimit(1).minimumScaleFactor(0.6).frame(width: 60, alignment: .trailing)
        }
    }

    private var label: String {
        if muted, preview == nil { return String(localized: "Muted", comment: "Receiver volume: the receiver itself is muted") }
        return "\((preview ?? level).formatted(.number.precision(.fractionLength(1)))) dB"
    }
}
