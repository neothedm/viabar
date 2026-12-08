import SwiftUI

struct KeyEditorView: View {
    @EnvironmentObject var store: VIADeviceModel
    @State private var search = ""
    @State private var customHex = ""
    @State private var category: KeycodeCatalog.Category = .letters

    private var selectedKey: PlacedKey? { store.selectedKey }

    private var currentValue: UInt16 {
        guard let key = selectedKey else { return 0 }
        return store.currentKeycode(row: key.row, col: key.col)
    }

    /// The key's label on the base layer, e.g. "Space", to describe Fn combinations.
    private func baseLabel(_ key: PlacedKey, on layer: Int) -> String {
        guard layer < store.layers.count else { return "this key" }
        let cols = store.definition?.matrixCols ?? 8
        let idx = key.row * cols + key.col
        guard idx < store.layers[layer].count else { return "this key" }
        let label = store.keycodeLabel(store.layers[layer][idx])
        return label.isEmpty ? "this key" : label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let key = selectedKey {
                header(for: key)

                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search all keycodes (e.g. play, volume, F5)", text: $search)
                        .textFieldStyle(.roundedBorder)
                    TextField("0x7700", text: $customHex)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .onSubmit { applyHex() }
                        .help("Enter a raw keycode value")
                    Button("Set") { applyHex() }
                        .disabled(customHex.isEmpty)
                }
                .controlSize(.large)

                if search.isEmpty {
                    categoryBar
                }

                KeyCodeGrid(search: search, category: category)
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 10)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func header(for key: PlacedKey) -> some View {
        let layer = store.selectedLayer
        let label = store.keycodeLabel(currentValue)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let source = store.fnSourceLayer(of: layer) {
                // On a Fn layer: describe the combination being edited.
                Text("\(store.fnKeyLabel(opening: layer, from: source)) + \(baseLabel(key, on: source))")
                    .font(.title3.weight(.semibold))
            } else {
                Text("\(store.layerName(layer)) layer key")
                    .font(.title3.weight(.semibold))
            }
            Text("→").foregroundStyle(.secondary)
            Text(currentValue == 1 ? "Same as \(store.layerName(store.fnSourceLayer(of: layer) ?? 0)) layer"
                 : (label.isEmpty ? "Nothing" : label))
                .font(.title3)
            Text(store.keycodeName(currentValue))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer()
            if store.fnSourceLayer(of: layer) != nil {
                Button("Same as Base") {
                    store.setKey(row: key.row, col: key.col, value: 1)
                }
                .help("Fall through to the base layer (KC_TRNS)")
            }
            Button("Disable") {
                store.setKey(row: key.row, col: key.col, value: 0)
            }
        }
        .controlSize(.large)

        if store.fnSourceLayer(of: layer) == nil, store.layerNames.contains(where: { $0.hasPrefix("Fn") }) {
            Text("To change what this key does together with Fn, pick an Fn layer above, then select the key again.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(KeycodeCatalog.Category.allCases) { cat in
                    Button {
                        category = cat
                    } label: {
                        Text(cat.rawValue)
                            .font(.callout.weight(category == cat ? .semibold : .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(category == cat ? Color.accentColor.opacity(0.25)
                                                                : Color(nsColor: .controlColor))
                            )
                            .overlay(Capsule().strokeBorder(Color.black.opacity(0.15), lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func applyHex() {
        var text = customHex.trimmingCharacters(in: .whitespaces)
        if text.lowercased().hasPrefix("0x") { text = String(text.dropFirst(2)) }
        if let value = UInt16(text, radix: 16), let key = selectedKey {
            store.setKey(row: key.row, col: key.col, value: value)
            customHex = ""
        }
    }
}

struct KeyCodeGrid: View {
    @EnvironmentObject var store: VIADeviceModel
    @ObservedObject private var actions = ActionLibrary.shared
    let search: String
    let category: KeycodeCatalog.Category

    private struct Item: Identifiable {
        let name: String     // QMK identifier, shown as a tooltip
        let title: String    // keycap text
        let value: UInt16
        let category: KeycodeCatalog.Category
        var id: UInt16 { value }
    }

    private var allItems: [Item] {
        let table = store.keycodeTable
        var result: [Item] = []
        for (value, name) in table.byteToName {
            let title = KeycodeCatalog.displayName(forName: name)
            result.append(Item(name: name, title: title.isEmpty ? "None" : title, value: value,
                               category: KeycodeCatalog.category(forName: name, value: value)))
        }
        // Layer keys for every layer the keyboard has.
        for layer in 0..<max(store.layerCount, 1) {
            for op in KeycodeCatalog.LayerOp.allCases {
                let value = table.encode(op, layer: layer)
                result.append(Item(name: "\(op.rawValue)(\(layer))",
                                   title: KeycodeCatalog.displayName(for: op, layer: layer),
                                   value: value, category: .layers))
            }
        }
        // Actions: the key sends the action's hotkey.
        for action in actions.actions {
            guard let hotkey = action.hotkey else { continue }
            result.append(Item(name: "\(action.name) (\(hotkey.display))", title: "⚡ " + action.name,
                               value: hotkey.qmkKeycode, category: .actions))
        }
        // Keyboard-specific keycodes from the definition.
        for (idx, custom) in (store.definition?.customKeycodes ?? []).enumerated() {
            result.append(Item(name: custom.name, title: custom.display,
                               value: table.customKeycodeBase + UInt16(idx), category: .special))
        }
        var seen = Set<UInt16>()
        return result.filter { seen.insert($0.value).inserted }
    }

    private var items: [Item] {
        let all = allItems
        if search.isEmpty, category == .actions, all.allSatisfy({ $0.category != .actions }) {
            return []
        }
        if search.isEmpty {
            return all.filter { $0.category == category }.sorted { isOrderedBefore($0, $1) }
        }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(search)
                || $0.title.localizedCaseInsensitiveContains(search)
        }
        .sorted { isOrderedBefore($0, $1) }
    }

    private func isOrderedBefore(_ a: Item, _ b: Item) -> Bool {
        if a.category != b.category {
            let cats = KeycodeCatalog.Category.allCases
            return cats.firstIndex(of: a.category)! < cats.firstIndex(of: b.category)!
        }
        if a.category == .layers || a.category == .actions { return a.name < b.name }
        return a.value < b.value
    }

    private var currentValue: UInt16? {
        guard let key = store.selectedKey else { return nil }
        return store.currentKeycode(row: key.row, col: key.col)
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 6)], spacing: 6) {
                ForEach(items) { item in
                    let isCurrent = item.value == currentValue
                    Button {
                        if let key = store.selectedKey {
                            store.setKey(row: key.row, col: key.col, value: item.value)
                        }
                    } label: {
                        Text(item.title)
                            .font(.system(size: 14, weight: .medium))
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .padding(.horizontal, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(isCurrent ? Color.accentColor.opacity(0.25)
                                                    : Color(nsColor: .controlColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(isCurrent ? Color.accentColor : Color.black.opacity(0.2),
                                                  lineWidth: isCurrent ? 2 : 0.5)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(item.name)
                }
            }
            .padding(.vertical, 4)
            if items.isEmpty {
                Text(search.isEmpty && category == .actions
                     ? "No actions yet. Create one under Actions in the sidebar, then assign it here."
                     : "No keycodes match “\(search)”.")
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
        .frame(minHeight: 200, maxHeight: .infinity)
    }
}
