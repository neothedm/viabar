import SwiftUI

/// Full configuration UI for one SIDE-KEYBOARD pad.
struct PadDeviceView: View {
    @ObservedObject var pad: SDPadModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Picker("", selection: $pad.tab) {
                ForEach(SDPadModel.Tab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            Divider()

            Group {
                if pad.info == nil {
                    VStack(spacing: 8) {
                        if pad.isLoading {
                            ProgressView()
                            Text("Reading the pad…").foregroundStyle(.secondary)
                        } else {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text(pad.statusMessage.isEmpty ? "The pad isn't responding." : pad.statusMessage)
                                .foregroundStyle(.secondary)
                            Button("Try Again") { Task { await pad.load() } }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else {
                    switch pad.tab {
                    case .keys: PadKeysView(pad: pad)
                    case .lighting: PadLightingView(pad: pad)
                    case .profiles: PadProfilesView(pad: pad)
                    }
                }
            }
            // Pin every tab to the top so switching tabs doesn't shift content.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: pad.isConnected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(pad.isConnected ? .green : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(pad.name).font(.headline)
                Text(pad.statusMessage.isEmpty ? pad.detailLine : pad.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if pad.isConnected {
                Picker("Profile", selection: Binding(
                    get: { pad.activeProfile },
                    set: { index in Task { await pad.selectProfile(index) } }
                )) {
                    ForEach(0..<pad.profileCount, id: \.self) { index in
                        Text(pad.profileName(index)).tag(index)
                    }
                }
                .frame(width: 200)
                .disabled(pad.isSwitchingProfile)
            }
            Button {
                Task { await pad.load() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Reload from the pad")
            .disabled(pad.isLoading)
        }
        .padding(10)
    }
}

// MARK: - Keys

struct PadKeysView: View {
    @ObservedObject var pad: SDPadModel

    private let keySize: CGFloat = 76

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 28) {
                    keyGrid
                    knobs
                }

                if !pad.spec.verified {
                    Text("Key and knob positions for this model come from the vendor's model list and may not match your pad exactly. Press a key on the pad and check which one lights up its action here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 560, alignment: .leading)
                }

                Divider()

                if let slot = pad.selectedSlot {
                    PadEntryEditor(pad: pad, slot: slot)
                        .id("\(slot)-\(pad.activeProfile)")
                } else {
                    Text("Select a key or knob action to change it. Changes are saved to the active profile on the pad.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var keyGrid: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Keys").font(.subheadline.weight(.semibold))
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(0..<pad.spec.rows, id: \.self) { row in
                    GridRow {
                        ForEach(0..<pad.spec.columns, id: \.self) { column in
                            let slot = row * pad.spec.columns + column
                            SlotButton(pad: pad, slot: slot, caption: "\(slot + 1)")
                                .frame(width: keySize, height: keySize)
                        }
                    }
                }
            }
        }
    }

    private var knobs: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(pad.spec.knobs == 1 ? "Knob" : "Knobs").font(.subheadline.weight(.semibold))
            HStack(alignment: .top, spacing: 12) {
                ForEach(0..<pad.spec.knobs, id: \.self) { knob in
                    VStack(spacing: 6) {
                        if pad.spec.knobs > 1 {
                            Text("Knob \(knob + 1)").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(SDPadKnobPart.allCases, id: \.self) { part in
                            SlotButton(pad: pad, slot: pad.spec.knobSlot(knob, part),
                                       caption: part.label, symbol: part.symbol)
                                .frame(width: 130, height: 44)
                        }
                    }
                }
            }
        }
    }
}

private struct SlotButton: View {
    @ObservedObject var pad: SDPadModel
    @ObservedObject private var actions = ActionLibrary.shared
    let slot: Int
    let caption: String
    var symbol: String?

    private var isSelected: Bool { pad.selectedSlot == slot }

    var body: some View {
        let entry = pad.entry(at: slot)
        Button {
            pad.selectedSlot = isSelected ? nil : slot
        } label: {
            VStack(spacing: 2) {
                HStack(spacing: 3) {
                    if let symbol { Image(systemName: symbol) }
                    Text(caption)
                }
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                Text(actions.action(forPad: entry).map { "⚡ " + $0.name } ?? entry.label)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color(nsColor: .controlColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(isSelected ? Color.accentColor : Color.black.opacity(0.2),
                                          lineWidth: isSelected ? 2.5 : 0.5)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Entry editor

private struct PadEntryEditor: View {
    @ObservedObject var pad: SDPadModel
    @ObservedObject private var actions = ActionLibrary.shared
    let slot: Int

    /// What the editor is set to: the pad's entry kinds plus "Action" (a keystroke ViaBar listens for).
    enum Mode: String, CaseIterable, Identifiable {
        case action = "Action"
        case keystroke = "Keystroke"
        case media = "Media"
        case mouse = "Mouse"
        case disabled = "Disabled"
        var id: String { rawValue }
    }

    @State private var kind: Mode = .keystroke
    @State private var actionID: UUID?
    @State private var modifiers: UInt8 = 0
    @State private var usage: UInt8 = 0x04
    @State private var media: UInt16 = 0xE2
    @State private var mouse: SDPadMouseAction = .leftClick
    @State private var recorder: Any?
    @State private var isSaving = false

    private var current: SDPadKeyEntry { pad.entry(at: slot) }

    private var draft: SDPadKeyEntry {
        switch kind {
        case .action:
            guard let hotkey = actionID.flatMap({ actions.action($0) })?.hotkey else { return current }
            return .keystroke(modifiers: hotkey.hidModifiers, usage: hotkey.usage)
        case .keystroke: return .keystroke(modifiers: modifiers, usage: usage)
        case .media: return .media(media)
        case .mouse: return .mouse(mouse)
        case .disabled: return .disabled
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(pad.slotName(slot)).font(.headline)
                Text("currently \(current.label)").foregroundStyle(.secondary)
            }
            if current.kind == nil {
                Text("This action was set by another app (\(current.label)). Choosing a new action here replaces it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Picker("Type", selection: $kind) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: 500)

            switch kind {
            case .action:
                if actions.actions.isEmpty {
                    Text("No actions yet. Create one under Actions in the sidebar, then assign it here.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Run action", selection: $actionID) {
                        Text("Choose…").tag(UUID?.none)
                        ForEach(actions.actions) { action in
                            Text(action.hotkey == nil ? "\(action.name) (no hotkey)" : action.name)
                                .tag(UUID?.some(action.id))
                        }
                    }
                    .frame(width: 320)
                    if let action = actionID.flatMap({ actions.action($0) }) {
                        Text(action.hotkey.map { "The pad will send \($0.display); ViaBar runs “\(action.name)” when it sees it." }
                             ?? "This action has no hotkey yet; give it one in Actions.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            case .keystroke: keystrokeEditor
            case .media:
                Picker("Media key", selection: $media) {
                    ForEach(SDPadMedia.all, id: \.usage) { Text($0.name).tag($0.usage) }
                }
                .frame(width: 300)
            case .mouse:
                Picker("Mouse action", selection: $mouse) {
                    ForEach(SDPadMouseAction.allCases) { Text($0.name).tag($0) }
                }
                .frame(width: 300)
            case .disabled:
                Text("The key will do nothing.").foregroundStyle(.secondary)
            }

            HStack {
                Button(isSaving ? "Saving…" : "Save to Pad") {
                    isSaving = true
                    Task {
                        await pad.setEntry(draft, at: slot)
                        isSaving = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft == current || isSaving)
                Button("Revert") { loadFromCurrent() }
                    .disabled(draft == current)
            }
        }
        .onAppear(perform: loadFromCurrent)
        .onDisappear(perform: stopRecording)
    }

    private var keystrokeEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                modifierToggle("⌃ Control", SDPadModifiers.control)
                modifierToggle("⌥ Option", SDPadModifiers.option)
                modifierToggle("⇧ Shift", SDPadModifiers.shift)
                modifierToggle("⌘ Command", SDPadModifiers.command)
            }
            HStack {
                Picker("Key", selection: $usage) {
                    Text("None (modifiers only)").tag(UInt8(0))
                    ForEach(HIDKeys.all, id: \.usage) { Text($0.name).tag($0.usage) }
                }
                .frame(width: 260)
                Button(recorder == nil ? "Record Shortcut" : "Press a shortcut…") {
                    recorder == nil ? startRecording() : stopRecording()
                }
            }
            Text("Shortcut: \(SDPadKeyEntry.keystroke(modifiers: modifiers, usage: usage).label)")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func modifierToggle(_ title: String, _ bit: UInt8) -> some View {
        Toggle(title, isOn: Binding(
            get: { modifiers & bit != 0 },
            set: { on in modifiers = on ? (modifiers | bit) : (modifiers & ~bit) }
        ))
        .toggleStyle(.button)
    }

    private func loadFromCurrent() {
        let entry = current
        if let action = actions.action(forPad: entry) {
            kind = .action
            actionID = action.id
            modifiers = entry.modifiers
            usage = entry.usage
            return
        }
        switch entry.kind {
        case .keystroke: kind = .keystroke
        case .media: kind = .media
        case .mouse: kind = .mouse
        case .disabled: kind = .disabled
        case nil: kind = .keystroke
        }
        switch entry.kind {
        case .keystroke:
            modifiers = entry.modifiers
            usage = entry.usage
        case .media:
            media = entry.mediaUsage
        case .mouse:
            mouse = SDPadMouseAction(entry: entry) ?? .leftClick
        default:
            break
        }
    }

    private func startRecording() {
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let hid = HIDKeys.usageForKeyCode[event.keyCode] else { return nil }
            var mods: UInt8 = 0
            let flags = event.modifierFlags
            if flags.contains(.control) { mods |= SDPadModifiers.control }
            if flags.contains(.option) { mods |= SDPadModifiers.option }
            if flags.contains(.shift) { mods |= SDPadModifiers.shift }
            if flags.contains(.command) { mods |= SDPadModifiers.command }
            kind = .keystroke
            modifiers = mods
            usage = hid
            stopRecording()
            return nil // swallow the shortcut
        }
    }

    private func stopRecording() {
        if let recorder { NSEvent.removeMonitor(recorder) }
        recorder = nil
    }
}
