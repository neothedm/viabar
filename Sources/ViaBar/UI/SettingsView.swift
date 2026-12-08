import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: VIADeviceModel

    var body: some View {
        Form {
            Section("Keyboard definition") {
                if let def = store.definition {
                    LabeledContent("Name", value: def.name)
                    LabeledContent("VID", value: String(format: "0x%04X", def.vendorID))
                    LabeledContent("PID", value: String(format: "0x%04X", def.productID))
                    LabeledContent("Matrix", value: "\(def.matrixRows) × \(def.matrixCols)")
                    LabeledContent("Custom keycodes", value: "\(def.customKeycodes.count)")
                    if let url = store.definitionURL {
                        LabeledContent("File", value: url.lastPathComponent)
                    }
                } else {
                    Text("No definition loaded").foregroundStyle(.secondary)
                }
            }

            Section("Advanced") {
                if store.isConnected {
                    LabeledContent("VIA protocol", value: "\(store.protocolVersion)"
                                   + (store.protocolVersion >= 12 ? " (QMK 0.19+ keycodes)" : " (classic keycodes)"))
                }
                if store.protocolVersion < 12 {
                    Picker("Custom keycode base", selection: $store.customKeycodeBase) {
                        Text("0x5F80 (classic VIA)").tag(UInt16(0x5F80))
                        Text("0x7E00 (VIA v1.2)").tag(UInt16(0x7E00))
                        Text("0x7F00 (VIA v2+)").tag(UInt16(0x7F00))
                    }
                    Text("Older VIA firmware maps custom keycodes (like IM_BATQ) starting at 0x5F80. Newer firmware uses higher bases.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button("Reset keymap to defaults", role: .destructive) {
                    store.resetKeymap()
                }
                .disabled(!store.isConnected)
            }

        }
        .formStyle(.grouped)
        .padding(.bottom, 8)
    }
}
