import SwiftUI

/// Full configuration UI for one VIA keyboard (shown in the main window).
struct VIADeviceView: View {
    @EnvironmentObject var store: VIADeviceModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Picker("", selection: $store.tab) {
                ForEach(VIADeviceModel.Tab.allCases, id: \.self) { t in
                    Text(t.rawValue).tag(t)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)

            Divider()

            // Pin every tab to the top so switching tabs doesn't shift content.
            Group {
                switch store.tab {
                case .configure:
                    ConfigureView()
                case .lighting:
                    LightingView()
                case .profiles:
                    ProfilesView()
                case .settings:
                    SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: statusIcon)
                .foregroundStyle(statusColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(store.deviceName)
                    .font(.headline)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await store.loadKeymap() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Reload keymap from keyboard")
            .disabled(!store.isConnected)
        }
        .padding(10)
    }

    private var statusIcon: String {
        switch store.connectionState {
        case .connected: return "checkmark.circle.fill"
        case .connecting, .searching: return "magnifyingglass.circle"
        case .failed: return "exclamationmark.triangle.fill"
        case .disconnected: return "circle"
        }
    }

    private var statusColor: Color {
        switch store.connectionState {
        case .connected: return .green
        case .connecting, .searching: return .secondary
        case .failed: return .orange
        case .disconnected: return .secondary
        }
    }

    private var statusText: String {
        if !store.statusMessage.isEmpty { return store.statusMessage }
        switch store.connectionState {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .searching: return "Searching for keyboard…"
        case .failed: return "Connection problem"
        case .disconnected: return "Stopped"
        }
    }
}
