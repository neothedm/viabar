import SwiftUI

/// The status-bar dropdown: one submenu per device with its profiles, a quick
/// lighting-effect picker, and shortcuts into the full window.
struct MenuBarContent: View {
    @EnvironmentObject var hub: DeviceHub
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if hub.devices.isEmpty {
            Text("No keyboards found")
        }

        ForEach(hub.devices) { device in
            switch device {
            case .via(let keyboard):
                VIADeviceMenu(keyboard: keyboard, open: { tab in
                    keyboard.tab = tab
                    open(device)
                })
            case .pad(let pad):
                PadDeviceMenu(pad: pad, open: { tab in
                    pad.tab = tab
                    open(device)
                })
            }
        }

        ActionsMenu(open: {
            hub.selectedDeviceID = MainWindow.actionsID
            openWindow(id: MainWindow.id)
            NSApp.activate(ignoringOtherApps: true)
        })

        Divider()

        Button("Open ViaBar…") {
            openWindow(id: MainWindow.id)
            NSApp.activate(ignoringOtherApps: true)
        }
        .keyboardShortcut("o")

        Button("Add VIA Keyboard…") {
            hub.importDefinition()
        }

        Button("Show Config Folder") {
            hub.revealConfigFolder()
        }

        Divider()

        Toggle("Open at Login", isOn: Binding(
            get: { LoginItem.isEnabled },
            set: { LoginItem.set($0) }
        ))

        Button("Quit ViaBar") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private func open(_ device: AnyDevice) {
        hub.show(device)
        openWindow(id: MainWindow.id)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private func menuTitle(_ name: String, connected: Bool) -> String {
    connected ? name : "\(name) (not connected)"
}

// MARK: - VIA keyboard

private struct VIADeviceMenu: View {
    @ObservedObject var keyboard: VIADeviceModel
    let open: (VIADeviceModel.Tab) -> Void

    var body: some View {
        Menu(menuTitle(keyboard.deviceName, connected: keyboard.isConnected)) {
            if keyboard.isConnected {
                Section("Profiles") {
                    if keyboard.keyboardProfiles.isEmpty {
                        Text("No saved profiles")
                    }
                    ForEach(keyboard.keyboardProfiles) { profile in
                        Toggle(profile.name, isOn: Binding(
                            get: { keyboard.activeProfileID == profile.id },
                            set: { _ in Task { await keyboard.applyProfile(profile) } }
                        ))
                        .disabled(keyboard.isApplyingProfile)
                    }
                    Button("Save Current as Profile…") {
                        keyboard.promptSaveProfile()
                    }
                    .disabled(!keyboard.canSnapshot)
                }

                if let effect = keyboard.effectLeaf,
                   case .leaf(_, _, let id?, _, _, _, let options?, _) = effect.kind {
                    Divider()
                    Picker("Lighting Effect", selection: Binding(
                        get: { Int(keyboard.lightingValues[id]?.first ?? 255) },
                        set: { keyboard.setLightingValue(effect, bytes: [UInt8(clamping: $0)]) }
                    )) {
                        ForEach(options, id: \.value) { option in
                            Text(option.name).tag(option.value)
                        }
                    }
                }
            } else {
                Text("Plug in the keyboard to configure it")
            }

            Divider()
            Button("Keymap…") { open(.configure) }
            Button("Lighting…") { open(.lighting) }
            Button("Profiles…") { open(.profiles) }
            Button("Settings…") { open(.settings) }
        }
    }
}

// MARK: - SIDE-KEYBOARD pad

private struct PadDeviceMenu: View {
    @ObservedObject var pad: SDPadModel
    let open: (SDPadModel.Tab) -> Void

    var body: some View {
        Menu(menuTitle(pad.name, connected: pad.isConnected)) {
            if pad.isConnected {
                Section("Profiles (stored on the pad)") {
                    ForEach(0..<pad.profileCount, id: \.self) { index in
                        Toggle(pad.profileName(index), isOn: Binding(
                            get: { pad.activeProfile == index },
                            set: { _ in Task { await pad.selectProfile(index) } }
                        ))
                        .disabled(pad.isSwitchingProfile)
                    }
                }

                if let light = pad.light {
                    Divider()
                    Picker("Lighting Effect", selection: Binding(
                        get: { light.mode },
                        set: { mode in pad.updateLight { $0.mode = mode } }
                    )) {
                        ForEach(SDPadLight.Mode.allCases) { mode in
                            Text(mode.name).tag(mode.rawValue)
                        }
                    }
                }
            } else {
                Text(pad.isLoading ? "Connecting…" : (pad.statusMessage.isEmpty ? "Not responding" : pad.statusMessage))
            }

            if pad.isConnected {
                Divider()
                Button("Save Pad Backup…") { pad.promptSaveSnapshot() }
                    .disabled(pad.isBusy)
            }

            Divider()
            Button("Keys…") { open(.keys) }
            Button("Lighting…") { open(.lighting) }
            Button("Profiles…") { open(.profiles) }
        }
    }
}

/// Run any action by hand; useful for testing.
private struct ActionsMenu: View {
    @ObservedObject private var library = ActionLibrary.shared
    let open: () -> Void

    var body: some View {
        Menu("Actions") {
            ForEach(library.actions) { action in
                Button(action.hotkey.map { "\(action.name)  \($0.display)" } ?? action.name) {
                    library.trigger(action.id)
                }
            }
            if !library.actions.isEmpty { Divider() }
            Button("Edit Actions…", action: open)
        }
    }
}
