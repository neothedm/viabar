import SwiftUI

struct ConfigureView: View {
    @EnvironmentObject var store: VIADeviceModel

    var body: some View {
        VStack(spacing: 8) {
            if !store.isConnected {
                Spacer()
                notConnectedView
                Spacer()
            } else {
                layerPicker
                KeyboardGridView(unit: keyUnit)
                    .frame(maxWidth: .infinity)
                if let error = store.keymapError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                }
                if store.selectedKey != nil {
                    Divider()
                    KeyEditorView()
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
    }

    @State private var availableWidth: CGFloat = 800

    /// 1u key size that fits the window width, between 40 and 72 points.
    private var keyUnit: CGFloat {
        let layoutWidth = store.definition?.layout.width ?? 15
        let unit = (availableWidth - 40) / CGFloat(max(layoutWidth, 1))
        return min(72, max(40, unit.rounded(.down)))
    }

    private var notConnectedView: some View {
        VStack(spacing: 8) {
            Image(systemName: "keyboard.badge.ellipsis")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("No keyboard connected")
                .font(.headline)
            Text(connectionHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
        }
        .padding()
    }

    private var connectionHint: String {
        switch store.connectionState {
        case .failed(let message):
            return message
        default:
            return "Looking for \(store.definition?.name ?? "keyboard") (VID \(String(format: "0x%04X", store.vendorID)) / PID \(String(format: "0x%04X", store.productID))). Make sure it is plugged in via USB cable — 2.4G dongles do not always expose the configuration channel."
        }
    }

    private var layerPicker: some View {
        HStack {
            Text("Layer")
                .font(.subheadline)
            Picker("", selection: $store.selectedLayer) {
                ForEach(0..<max(store.layerCount, 1), id: \.self) { layer in
                    Text("\(layer) · \(store.layerName(layer))").tag(layer)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.large)
            .frame(maxWidth: 520)
            .labelsHidden()
            Spacer()
            if store.isLoadingKeymap {
                ProgressView()
                    .controlSize(.small)
                Text("Reading keymap…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
    }
}
