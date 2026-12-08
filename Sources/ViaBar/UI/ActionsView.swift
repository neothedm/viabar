import SwiftUI
import AppKit

/// Actions: run a shell command or Shortcut when a key sends the action's hotkey.
struct ActionsView: View {
    @ObservedObject private var library = ActionLibrary.shared
    @State private var selection: UUID?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 260)
            Divider()
            Group {
                if let id = selection ?? library.actions.first?.id, library.action(id) != nil {
                    ActionEditor(actionID: id)
                        .id(id)
                } else {
                    ContentUnavailableView {
                        Label("No actions yet", systemImage: "bolt")
                    } description: {
                        Text("An action runs a shell command or a Shortcut when you press a key. ViaBar gives it a hotkey and programs that into the key for you.")
                    } actions: {
                        Button("New Action") { selection = library.create().id }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear { library.refreshShortcuts() }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { selection ?? library.actions.first?.id }, set: { selection = $0 })) {
                ForEach(library.actions) { action in
                    HStack(spacing: 8) {
                        Image(systemName: action.run.isShortcut ? "square.stack.3d.up.fill" : "terminal")
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(action.name).lineLimit(1)
                            Text(action.hotkey?.display ?? "No hotkey")
                                .font(.caption)
                                .foregroundStyle(library.hotkeyProblems[action.id] == nil ? Color.secondary : Color.orange)
                        }
                        Spacer()
                        if library.runningCount[action.id, default: 0] > 0 {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .padding(.vertical, 2)
                    .tag(action.id)
                }
            }
            Divider()
            HStack {
                Button {
                    selection = library.create().id
                } label: {
                    Label("New Action", systemImage: "plus")
                }
                Spacer()
                Button {
                    try? FileManager.default.createDirectory(at: ActionLibrary.directory, withIntermediateDirectories: true)
                    NSWorkspace.shared.activateFileViewerSelecting([ActionLibrary.directory])
                } label: {
                    Image(systemName: "folder")
                }
                .help("Show the actions folder in Finder")
            }
            .buttonStyle(.borderless)
            .padding(10)
        }
    }
}

private extension Action.Run {
    var isShortcut: Bool {
        if case .shortcut = self { return true }
        return false
    }
}

// MARK: - Editor

private struct ActionEditor: View {
    @EnvironmentObject var hub: DeviceHub
    @ObservedObject private var library = ActionLibrary.shared
    let actionID: UUID

    @State private var draft: Action?
    @State private var saveTask: Task<Void, Never>?
    @State private var recorder: Any?
    @State private var confirmDelete = false
    /// The run setting of the kind not shown, kept while switching kinds.
    @State private var otherRun: [RunKind: Action.Run] = [:]

    private enum RunKind: String, CaseIterable, Identifiable {
        case shell = "Shell command"
        case shortcut = "Shortcut"
        var id: String { rawValue }
    }

    var body: some View {
        if let draft {
            Form {
                general(draft)
                trigger(draft)
                hud(draft)
                keyLight(draft)
                lastRun
            }
            .formStyle(.grouped)
            .onChange(of: library.actions) { _, _ in pickUpExternalChanges() }
            .onDisappear {
                stopRecording()
                commitNow(final: true)
            }
            .confirmationDialog("Delete “\(draft.name)”?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) { library.delete(actionID) }
            } message: {
                Text("Keys programmed with its hotkey will do nothing until you assign something else.")
            }
        } else {
            Color.clear.onAppear { draft = library.action(actionID) }
        }
    }

    // MARK: Sections

    private func general(_ action: Action) -> some View {
        Section {
            TextField("Name", text: binding(\.name))

            Picker("Runs", selection: Binding<RunKind>(
                get: { action.run.isShortcut ? .shortcut : .shell },
                set: { kind in
                    // Clicking the selected segment again must not wipe the command.
                    guard kind != (action.run.isShortcut ? .shortcut : .shell) else { return }
                    update {
                        // Keep what was there, so switching back restores it.
                        let previous = $0.run
                        $0.run = otherRun[kind] ?? {
                            switch kind {
                            case .shell: return .shell(command: "")
                            case .shortcut: return .shortcut(name: library.shortcutNames.first ?? "", input: nil)
                            }
                        }()
                        otherRun[previous.isShortcut ? .shortcut : .shell] = previous
                    }
                }
            )) {
                ForEach(RunKind.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            switch action.run {
            case .shell(let command):
                TextField("Command", text: Binding(
                    get: { command },
                    set: { value in update { $0.run = .shell(command: value) } }
                ), prompt: Text("~/bin/volume.sh up"), axis: .vertical)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1...4)
                Text("Runs with zsh from your home folder. ~/.bin and Homebrew are on the PATH.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .shortcut(let name, let input):
                Picker("Shortcut", selection: Binding(
                    get: { name },
                    set: { value in update { $0.run = .shortcut(name: value, input: input) } }
                )) {
                    if !library.shortcutNames.contains(name) {
                        Text(name.isEmpty ? "Choose…" : "\(name) (not found)").tag(name)
                    }
                    ForEach(library.shortcutNames, id: \.self) { Text($0).tag($0) }
                }
                TextField("Input (optional)", text: Binding(
                    get: { input ?? "" },
                    set: { value in update { $0.run = .shortcut(name: name, input: value.isEmpty ? nil : value) } }
                ))
                Text("The shortcut's output text can be shown in the HUD.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Picker("If pressed while still running", selection: binding(\.whileRunning)) {
                ForEach(Action.Overlap.allCases) { Text($0.title).tag($0) }
            }
        } header: {
            HStack {
                Text("Action")
                Spacer()
                Button("Run Now") {
                    commitNow()
                    library.trigger(actionID)
                }
                Button("Delete…", role: .destructive) { confirmDelete = true }
            }
        }
    }

    private func trigger(_ action: Action) -> some View {
        Section("Trigger") {
            LabeledContent("Hotkey") {
                HStack {
                    Text(recorder != nil ? "Press a key combination…" : (action.hotkey?.display ?? "None"))
                        .font(.system(.body, design: .monospaced))
                    Spacer()
                    Button(recorder == nil ? "Record…" : "Cancel") {
                        recorder == nil ? startRecording() : stopRecording()
                    }
                    Button("Pick Free One") {
                        update { $0.hotkey = library.nextFreeHotkey(excluding: actionID) }
                    }
                    .help("Choose an unused combination of F13–F20 with modifiers")
                }
            }
            if let problem = library.hotkeyProblems[actionID] {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }

            let uses = boundKeys(action)
            LabeledContent("Assigned to") {
                if uses.isEmpty {
                    Text("No keys yet").foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .trailing, spacing: 2) {
                        ForEach(uses, id: \.self) { Text($0) }
                    }
                }
            }
            Text("To assign it, select a key in a keyboard's Keymap and pick it from the Actions tab, or choose Action for a pad key or knob. The key then sends the hotkey and ViaBar runs the action. Hotkeys work while ViaBar is running.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func hud(_ action: Action) -> some View {
        Section("HUD") {
            Toggle("Show a HUD when it runs", isOn: binding(\.hud.enabled))
            if action.hud.enabled {
                TextField("Heading", text: binding(\.hud.title), prompt: Text("AC"))
                Picker("Text", selection: binding(\.hud.source)) {
                    Text("From the command's output").tag(Action.HUDSettings.Source.output)
                    Text("Fixed").tag(Action.HUDSettings.Source.fixed)
                }
                .pickerStyle(.radioGroup)
                if action.hud.source == .fixed {
                    TextField("Fixed text", text: binding(\.hud.text), prompt: Text("On|Desk lamp"))
                }
                Text(action.hud.source == .output
                     ? "Each line the command prints updates the HUD at once: “24°|Temperature” shows 24° large with Temperature below. A failure shows ⚠︎."
                     : "Shown when the action starts: “big|small”. A failure shows ⚠︎.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func keyLight(_ action: Action) -> some View {
        let state = library.states[actionID]
        if action.colors != nil || action.status != nil || state != nil {
            Section("Key light") {
                LabeledContent("State", value: state ?? "Not known yet")
                if let colors = action.colors, !colors.isEmpty {
                    LabeledContent("Colours") {
                        HStack(spacing: 10) {
                            ForEach(colors.keys.sorted(), id: \.self) { key in
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill((PadSnapshot.colour(colors[key] ?? "") ?? SDPadRGB(r: 0, g: 0, b: 0)).color)
                                        .frame(width: 12, height: 12)
                                    Text(key)
                                }
                            }
                            Text("others: dark").foregroundStyle(.secondary)
                        }
                    }
                }
                if let status = action.status {
                    LabeledContent("Status check", value: "\(status.shell)  ·  every \(Int(status.interval)) s")
                }
                Text("Set “colors” and “status” in the action's file. A line printed as “@state on” sets the state; `viabar state \"\(action.name)\" on` sets it from anywhere.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var lastRun: some View {
        if let run = library.lastRuns[actionID] {
            Section("Last run") {
                LabeledContent("Result") {
                    if run.finished == nil {
                        HStack { ProgressView().controlSize(.small); Text("Running…") }
                    } else {
                        Text(run.succeeded ? "Succeeded" : "Failed (exit \(run.exitCode ?? -1))")
                            .foregroundStyle(run.succeeded ? Color.green : Color.orange)
                    }
                }
                LabeledContent("Started", value: run.started.formatted(date: .omitted, time: .standard))
                if let finished = run.finished {
                    LabeledContent("Took", value: String(format: "%.2f s", finished.timeIntervalSince(run.started)))
                }
                if !run.output.isEmpty {
                    ScrollView {
                        Text(run.output)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                }
            }
        }
    }

    // MARK: Where it's assigned

    private func boundKeys(_ action: Action) -> [String] {
        guard let hotkey = action.hotkey else { return [] }
        var uses: [String] = []
        for keyboard in hub.keyboards where !keyboard.layers.isEmpty {
            let cols = keyboard.definition?.matrixCols ?? 1
            for (layer, keys) in keyboard.layers.enumerated() {
                for (index, value) in keys.enumerated() where value == hotkey.qmkKeycode {
                    let source = keyboard.fnSourceLayer(of: layer) ?? layer
                    let base = source < keyboard.layers.count && index < keyboard.layers[source].count
                        ? keyboard.keycodeLabel(keyboard.layers[source][index]) : "key \(index / cols),\(index % cols)"
                    let combo = keyboard.fnSourceLayer(of: layer) != nil
                        ? "\(keyboard.fnKeyLabel(opening: layer, from: source)) + \(base)"
                        : "\(base) (\(keyboard.layerName(layer)) layer)"
                    uses.append("\(keyboard.deviceName): \(combo)")
                }
            }
        }
        for pad in hub.pads {
            for (slot, entry) in pad.entries.enumerated()
            where Hotkey(hidModifiers: entry.modifiers, usage: entry.usage) == hotkey && entry.kind == .keystroke {
                uses.append("\(pad.name): \(pad.slotName(slot)) (\(pad.profileName(pad.activeProfile)))")
            }
        }
        return uses
    }

    // MARK: Editing

    private func binding<T>(_ path: WritableKeyPath<Action, T>) -> Binding<T> {
        Binding(
            get: { draft?[keyPath: path] ?? library.action(actionID)![keyPath: path] },
            set: { value in update { $0[keyPath: path] = value } }
        )
    }

    /// Change the draft and save it shortly after typing stops.
    private func update(_ change: (inout Action) -> Void) {
        guard var action = draft else { return }
        change(&action)
        guard action != draft else { return }
        draft = action
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            commitNow()
        }
    }

    /// Save the draft. While typing, keep the name as typed; tidy it when leaving.
    private func commitNow(final: Bool = false) {
        saveTask?.cancel()
        guard var action = draft else { return }
        if final || action.name.trimmingCharacters(in: .whitespaces).isEmpty {
            action.name = action.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if action.name.isEmpty { action.name = "Untitled Action" }
        }
        library.update(action)
    }

    /// The file was edited outside the app: take its version unless we have unsaved edits.
    private func pickUpExternalChanges() {
        guard saveTask == nil || saveTask?.isCancelled == true,
              let stored = library.action(actionID), stored != draft else { return }
        draft = stored
    }

    private func startRecording() {
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 0x35, event.modifierFlags.intersection([.control, .option, .shift, .command]).isEmpty {
                stopRecording()  // plain Esc cancels
                return nil
            }
            guard let usage = HIDKeys.usageForKeyCode[event.keyCode] else { return nil }
            let flags = event.modifierFlags
            let hotkey = Hotkey(control: flags.contains(.control), option: flags.contains(.option),
                                shift: flags.contains(.shift), command: flags.contains(.command), usage: usage)
            update { $0.hotkey = hotkey }
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let recorder { NSEvent.removeMonitor(recorder) }
        recorder = nil
    }
}
