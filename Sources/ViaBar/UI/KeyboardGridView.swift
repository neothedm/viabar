import SwiftUI

struct KeyboardGridView: View {
    @EnvironmentObject var store: VIADeviceModel

    /// Size of a 1u key in points; the caller scales it to the available width.
    var unit: CGFloat = 52
    private var gap: CGFloat { max(3, unit * 0.07) }

    var body: some View {
        guard let layout = store.definition?.layout else {
            return AnyView(Text("No layout loaded").foregroundStyle(.secondary))
        }
        let width = CGFloat(layout.width) * unit + gap
        let height = CGFloat(layout.height) * unit + gap

        return AnyView(
            ZStack(alignment: .topLeading) {
                // Case background
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .windowBackgroundColor))
                    .frame(width: width, height: height)

                ForEach(layout.keys) { key in
                    KeyCap(key: key, unit: unit)
                        .frame(
                            width: CGFloat(key.w) * unit - gap,
                            height: CGFloat(key.h) * unit - gap
                        )
                        .offset(x: CGFloat(key.x) * unit + gap / 2,
                                y: CGFloat(key.y) * unit + gap / 2)
                }
            }
            .frame(width: width, height: height)
            .padding(8)
        )
    }
}

struct KeyCap: View {
    @EnvironmentObject var store: VIADeviceModel
    @ObservedObject private var actions = ActionLibrary.shared
    let key: PlacedKey
    var unit: CGFloat = 52

    private var isSelected: Bool {
        store.selectedKey?.id == key.id
    }

    private var baseColor: Color {
        switch key.colorRole {
        case .alpha: return Color(nsColor: .controlColor)
        case .mod: return Color(nsColor: .systemFill).opacity(0.7)
        case .accent: return Color.accentColor.opacity(0.25)
        }
    }

    var body: some View {
        let value = store.currentKeycode(row: key.row, col: key.col)
        let label = store.keycodeLabel(value)
        VStack(spacing: 1) {
            if let legend = key.legendTop, key.col >= 0 {
                Text(abbreviate(legend))
                    .font(.system(size: max(8, unit * 0.17)))
                    .foregroundStyle(.secondary)
            }
            Text(shortLabel(label))
                .font(.system(size: unit * (label.count > 5 ? 0.2 : (label.count > 2 ? 0.25 : 0.32)), weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: unit * 0.12)
                .fill(baseColor)
                .overlay(
                    RoundedRectangle(cornerRadius: unit * 0.12)
                        .strokeBorder(isSelected ? Color.accentColor : Color.black.opacity(0.25),
                                      lineWidth: isSelected ? 2.5 : 0.5)
                )
        )
        .contentShape(Rectangle())
        .help(store.keycodeName(value))
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.1)) {
                store.selectedKey = isSelected ? nil : key
            }
        }
    }

    private func abbreviate(_ s: String) -> String {
        s.count > 4 ? String(s.prefix(4)) : s
    }

    private func shortLabel(_ label: String) -> String {
        if label.count > 12 { return String(label.prefix(11)) + "…" }
        return label
    }
}
