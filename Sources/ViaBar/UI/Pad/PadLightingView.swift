import SwiftUI

/// Lighting for a pad. Changes are written after a short pause, so dragging a
/// slider or colour wheel costs one flash write rather than many.
struct PadLightingView: View {
    @ObservedObject var pad: SDPadModel

    var body: some View {
        if let light = pad.light {
            let mode = SDPadLight.Mode(rawValue: light.mode) ?? .tide
            Form {
                Section {
                    Picker("Effect", selection: Binding(
                        get: { light.mode },
                        set: { value in pad.updateLight { $0.mode = value } }
                    )) {
                        ForEach(SDPadLight.Mode.allCases) { Text($0.name).tag($0.rawValue) }
                    }

                    if mode != .off {
                        LevelSlider(title: "Brightness", value: light.brightness) { value in
                            pad.updateLight { $0.brightness = value }
                        }
                    }
                    if mode.usesSpeed {
                        LevelSlider(title: "Speed", value: light.speed) { value in
                            pad.updateLight { $0.speed = value }
                        }
                    }
                }

                if mode.usesColour {
                    Section("Colour") {
                        Picker("Colour", selection: Binding(
                            get: { light.customColour },
                            set: { value in pad.updateLight { $0.customColour = value } }
                        )) {
                            Text("Cycle built-in colours").tag(false)
                            Text("Custom colour").tag(true)
                        }
                        .pickerStyle(.radioGroup)

                        if light.customColour {
                            ColorPicker("Custom colour", selection: Binding(
                                get: { light.color },
                                set: { color in pad.updateLight { $0.setColor(color) } }
                            ), supportsOpacity: false)
                        }
                    }
                }

                if mode == .perKey {
                    Section("Key colours") {
                        perKeyColours
                    }
                }

                Section {
                    Text("Lighting is stored on the pad. Brightness and speed may have little visible effect on some models.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
    }

    private var perKeyColours: some View {
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            ForEach(0..<pad.spec.rows, id: \.self) { row in
                GridRow {
                    ForEach(0..<pad.spec.columns, id: \.self) { column in
                        let index = row * pad.spec.columns + column
                        if index < pad.keyColours.count {
                            VStack(spacing: 2) {
                                ColorPicker("", selection: Binding(
                                    get: { pad.keyColours[index].color },
                                    set: { pad.setKeyColour(SDPadRGB($0), at: index) }
                                ), supportsOpacity: false)
                                .labelsHidden()
                                Text("Key \(index + 1)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// A 1–5 slider over the pad's 0–4 level byte.
private struct LevelSlider: View {
    let title: String
    let value: UInt8
    let onChange: (UInt8) -> Void

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: Binding(
                    get: { Double(min(value, 4)) },
                    set: { onChange(UInt8($0.rounded())) }
                ), in: 0...4, step: 1)
                .frame(width: 220)
                Text("\(Int(min(value, 4)) + 1) / 5")
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 40)
            }
        }
    }
}

// MARK: - Profiles

/// The pad's six onboard profiles: switch between them and give them names.
struct PadProfilesView: View {
    @ObservedObject var pad: SDPadModel

    var body: some View {
        Form {
            Section {
                ForEach(0..<pad.profileCount, id: \.self) { index in
                    PadProfileRow(pad: pad, index: index)
                }
            } footer: {
                Text("Profiles live on the pad itself, so they keep working on any computer. Each has its own key assignments. Names are stored on this Mac only. The pad blinks once per profile number when you switch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                if pad.snapshots.isEmpty {
                    Text("No backups yet.").foregroundStyle(.secondary)
                }
                ForEach(pad.snapshots) { snapshot in
                    PadSnapshotRow(pad: pad, snapshot: snapshot)
                }
            } header: {
                HStack {
                    Text("Backups on this Mac")
                    Spacer()
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([pad.folder.url])
                    } label: {
                        Label("Show in Finder", systemImage: "folder")
                    }
                    .help(relativePath(pad.folder.profilesDirectory))
                    Button("Back Up Now…") { pad.promptSaveSnapshot() }
                        .disabled(!pad.isConnected || pad.isBusy)
                }
            } footer: {
                Text("A backup holds all \(pad.profileCount) profiles, their names, the lighting and the key colours. Restoring writes back only what differs. The pad's macro table isn't included.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct PadSnapshotRow: View {
    @ObservedObject var pad: SDPadModel
    let snapshot: PadSnapshot
    @State private var name = ""
    @State private var confirmRestore = false
    @State private var confirmDelete = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "externaldrive")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                TextField("Name", text: $name)
                    .textFieldStyle(.plain)
                    .onSubmit { pad.renameSnapshot(snapshot.id, to: name) }
                Text(snapshot.updatedAt == .distantPast ? "\(snapshot.profiles.count) profiles"
                     : "\(snapshot.profiles.count) profiles · \(snapshot.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Restore…") { confirmRestore = true }
                .disabled(!pad.isConnected || pad.isBusy)
            Menu {
                Button("Update from Pad") {
                    Task { await pad.saveSnapshot(named: snapshot.name, replacing: snapshot.id) }
                }
                .disabled(!pad.isConnected || pad.isBusy)
                Divider()
                Button("Delete…", role: .destructive) { confirmDelete = true }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .onAppear { name = snapshot.name }
        .onChange(of: snapshot.name) { _, new in name = new }
        .onDisappear { pad.renameSnapshot(snapshot.id, to: name) }
        .confirmationDialog("Restore “\(snapshot.name)” to the pad?", isPresented: $confirmRestore) {
            Button("Restore") { Task { await pad.restoreSnapshot(snapshot) } }
        } message: {
            Text("This replaces the keys in all \(min(snapshot.profiles.count, pad.profileCount)) profiles, the lighting and the key colours with the backup. The pad switches through each profile while writing.")
        }
        .confirmationDialog("Delete “\(snapshot.name)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { pad.deleteSnapshot(snapshot.id) }
        } message: {
            Text("The backup file is deleted from this Mac. The pad isn't changed.")
        }
    }
}

private struct PadProfileRow: View {
    @ObservedObject var pad: SDPadModel
    let index: Int
    @State private var name = ""

    private var isActive: Bool { pad.activeProfile == index }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
            Text("\(index + 1)")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
            TextField("Profile \(index + 1)", text: $name)
                .textFieldStyle(.plain)
                .font(.body.weight(isActive ? .semibold : .regular))
                .onSubmit { pad.renameProfile(index, to: name) }
            Spacer()
            Button(isActive ? "Active" : "Activate") {
                Task { await pad.selectProfile(index) }
            }
            .disabled(isActive || pad.isSwitchingProfile)
        }
        .onAppear { name = pad.profileNames.indices.contains(index) ? pad.profileNames[index] : "" }
        .onDisappear { pad.renameProfile(index, to: name) }
    }
}
