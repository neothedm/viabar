import Foundation
import ServiceManagement

/// "Open at Login", via the system's login items (SMAppService).
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// Returns an error message, or nil on success.
    @discardableResult
    static func set(_ enabled: Bool) -> String? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            NSLog("[ViaBar] open at login: %@", error.localizedDescription)
            return error.localizedDescription
        }
    }
}
