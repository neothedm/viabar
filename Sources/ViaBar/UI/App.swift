import SwiftUI

@main
struct ViaBarApp: App {
    @StateObject private var hub = DeviceHub()

    init() {
        CommandLineTool.runIfRequested()
    }

    var body: some Scene {
        // Menu bar: per-device submenus for quick profile and lighting changes.
        MenuBarExtra {
            MenuBarContent()
                .environmentObject(hub)
        } label: {
            Image(systemName: hub.anyConnected ? "keyboard.fill" : "keyboard")
        }
        .menuBarExtraStyle(.menu)

        // Full configurator, opened on demand from the menu.
        Window("ViaBar", id: MainWindow.id) {
            MainWindowView()
                .environmentObject(hub)
        }
        .defaultSize(width: 1200, height: 860)
        .defaultLaunchBehavior(.suppressed)
    }
}

enum MainWindow {
    static let id = "main"
    /// Sidebar selection for the Actions page.
    static let actionsID = "actions"
}

/// `ViaBar state <action> <state>`: hands a state to the running app and exits.
enum CommandLineTool {
    static func runIfRequested() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first, !command.hasPrefix("-") else { return }
        switch command {
        case "login" where args.count == 2 && ["on", "off"].contains(args[1]):
            if let error = LoginItem.set(args[1] == "on") {
                FileHandle.standardError.write(Data("viabar: \(error)\n".utf8))
                exit(1)
            }
            print("Open at login: \(LoginItem.isEnabled ? "on" : "off")")
            exit(0)
        case "state" where args.count == 3:
            let running = NSRunningApplication.runningApplications(
                withBundleIdentifier: Bundle.main.bundleIdentifier ?? "local.viabar.app")
                .contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !running { FileHandle.standardError.write(Data("viabar: ViaBar isn't running\n".utf8)) }
            DistributedNotificationCenter.default().postNotificationName(
                ActionLibrary.stateNotification, object: nil,
                userInfo: ["action": args[1], "state": args[2]], deliverImmediately: true)
            exit(running ? 0 : 1)
        default:
            FileHandle.standardError.write(Data("usage: viabar state <action name> <state>\n       viabar login on|off\n".utf8))
            exit(2)
        }
    }
}
