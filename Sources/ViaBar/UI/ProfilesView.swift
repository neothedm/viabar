import SwiftUI

/// Manage saved profiles: apply, rename, overwrite from the keyboard, delete.
struct ProfilesView: View {
    @EnvironmentObject var store: VIADeviceModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                Text("A profile stores the full keymap and lighting. Switch between them here or from the menu bar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([store.folder.profilesDirectory.deletingLastPathComponent()])
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .help(relativePath(store.folder.profilesDirectory))
                Button("Save Current as New…") {
                    store.promptSaveProfile()
                }
                .disabled(!store.canSnapshot)
            }
            .padding(10)

            Divider()

            if store.keyboardProfiles.isEmpty {
                ContentUnavailableView(
                    "No profiles yet",
                    systemImage: "square.stack.3d.up",
                    description: Text("Set up the keymap and lighting, then save it as your first profile.")
                )
            } else {
                List {
                    ForEach(store.keyboardProfiles) { profile in
                        ProfileRow(profile: profile)
                    }
                }
            }
        }
    }
}

private struct ProfileRow: View {
    @EnvironmentObject var store: VIADeviceModel
    let profile: KeyboardProfile
    @State private var name = ""
    @State private var confirmDelete = false

    private var isActive: Bool { store.activeProfileID == profile.id }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                .help(isActive ? "Last applied profile" : "")

            TextField("Name", text: $name)
                .textFieldStyle(.plain)
                .font(.body.weight(isActive ? .semibold : .regular))
                .onSubmit { store.renameProfile(profile.id, to: name) }

            Text(profile.updatedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption)
                .foregroundStyle(.secondary)

            Button("Apply") {
                Task { await store.applyProfile(profile) }
            }
            .disabled(!store.isConnected || store.isApplyingProfile)

            Button("Update") {
                store.updateProfileFromCurrent(profile.id)
            }
            .help("Overwrite this profile with the keyboard's current keymap and lighting")
            .disabled(!store.canSnapshot)

            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete profile")
        }
        .padding(.vertical, 2)
        .onAppear { name = profile.name }
        .onChange(of: profile.name) { _, newValue in name = newValue }
        .onDisappear { store.renameProfile(profile.id, to: name) }
        .confirmationDialog("Delete “\(profile.name)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { store.deleteProfile(profile.id) }
        } message: {
            Text("This removes the saved profile. The keyboard itself is not changed.")
        }
    }
}
