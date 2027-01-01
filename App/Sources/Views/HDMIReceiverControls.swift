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
        let saved = settings.hdmiReceivers[device.uid]
        Toggle("Show what the receiver gets", isOn: Binding(get: { saved != nil }, set: { enabled in
            if !enabled { receiver.disconnect() }
            settings.hdmiReceivers[device.uid] = enabled ? address : nil
        }))
        .font(Typeface.ui(12)).toggleStyle(.switch).controlSize(.mini)
        .onAppear { address = saved ?? "" }

        if let saved {
            VStack(alignment: .leading, spacing: 6) {
                switch receiver.state {
                case .off, .connecting: Text("Connecting…")
                case .failed(let reason): Text(verbatim: message(reason))
                case .linked(let status, _):
                    if status.poweredOn == false {
                        Text("Receiver is in standby.")
                    } else if let level = status.volumeDB, level <= 0 {
                        let session = receiver.session
                        HDMIReceiverVolume(level: level) { start, delta in
                            receiver.adjust(uid: device.uid, session: session, from: start, by: delta)
                        }
                        .id(session)
                    } else {
                        Text("Connected")
                    }
                }
                HStack {
                    TextField("Address", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { connect(saved) }
                    Button(action: { connect(saved) }) {
                        if saved != address { Text("Connect") } else { Text("Reconnect") }
                    }
                }
                .controlSize(.small)
            }
            .font(Typeface.ui(11)).foregroundStyle(Palette.text2)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func connect(_ saved: String) {
        address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if saved == address { model.hdmiReceiver.reconnect() }
        else { model.settings.hdmiReceivers[device.uid] = address }
    }

    private func message(_ failure: ReceiverFailure) -> String {
        switch failure {
        case .ambiguous: String(localized: "Several receivers match. Enter an address.")
        case .wrongDevice, .unsupported: String(localized: "Unknown Device")
        case .busy: String(localized: "it asks to wait before another try")
        case .disconnected: String(localized: "The connection was lost.")
        case .invalidAddress, .unavailable, .invalidReply: String(localized: "Not connected yet.")
        }
    }
}

private struct HDMIReceiverVolume: View {
    let level: Double
    let adjust: (Double, Double) -> Void
    @State private var start: Double?
    @State private var preview: Double?

    var body: some View {
        HStack {
            Text("Receiver volume")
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
            Text(verbatim: label).font(Typeface.mono(10)).frame(width: 60, alignment: .trailing)
        }
    }

    private var label: String {
        "\((preview ?? level).formatted(.number.precision(.fractionLength(1)))) dB"
    }
}
