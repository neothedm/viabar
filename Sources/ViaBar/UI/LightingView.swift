import SwiftUI

struct LightingView: View {
    @EnvironmentObject var store: VIADeviceModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !store.isConnected {
                    Text(store.isConnected ? "" : "Connect the keyboard to control lighting.")
                        .foregroundStyle(.secondary)
                        .padding()
                }
                ForEach(Array(store.visibleLightingLeaves().enumerated()), id: \.offset) { _, leaf in
                    LightingControl(leaf: leaf)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct LightingControl: View {
    @EnvironmentObject var store: VIADeviceModel
    let leaf: MenuSection

    var body: some View {
        switch leaf.kind {
        case .leaf(let label, let type, let id, _, _, let range, let dropdown, _):
            HStack {
                Text(label)
                    .frame(width: 130, alignment: .leading)
                control(type: type, id: id, range: range, dropdown: dropdown)
                Spacer()
            }
        case .group:
            EmptyView()
        }
    }

    @ViewBuilder
    private func control(type: String, id: String?, range: (min: Int, max: Int)?,
                         dropdown: [(name: String, value: Int)]?) -> some View {
        switch type {
        case "range":
            if let range, let id {
                let value = store.lightingValues[id]?.first ?? UInt8(range.min)
                HStack {
                    Slider(
                        value: Binding(
                            get: { Double(value) },
                            set: { newValue in
                                let clamped = UInt8(max(Double(range.min), min(Double(range.max), newValue)))
                                store.setLightingValue(leaf, bytes: [clamped])
                            }
                        ),
                        in: Double(range.min)...Double(range.max)
                    )
                    .frame(width: 220)
                    Text("\(value)")
                        .font(.system(.caption, design: .monospaced))
                        .frame(width: 32)
                }
            }
        case "dropdown":
            if let dropdown, let id {
                let value = Int(store.lightingValues[id]?.first ?? 255)
                Picker("", selection: Binding(
                    get: { value },
                    set: { newValue in
                        store.setLightingValue(leaf, bytes: [UInt8(clamping: newValue)])
                    }
                )) {
                    ForEach(dropdown, id: \.value) { option in
                        Text(option.name).tag(option.value)
                    }
                }
                .labelsHidden()
                .frame(width: 220)
            }
        case "color", "palette":
            if let id {
                let bytes = store.lightingValues[id] ?? [255, 0]
                let hue = Double(bytes[0]) / 255.0
                let sat = bytes.count > 1 ? Double(bytes[1]) / 255.0 : 1.0
                ColorPicker("", selection: Binding(
                    get: { Color(hue: hue, saturation: sat, brightness: 1) },
                    set: { newColor in
                        let ns = NSColor(newColor).usingColorSpace(.sRGB) ?? .red
                        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
                        store.setLightingValue(leaf, bytes: [UInt8(round(h * 255)), UInt8(round(s * 255))])
                    }
                ))
                .labelsHidden()
            }
        default:
            Text("Unsupported control type: \(type)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
