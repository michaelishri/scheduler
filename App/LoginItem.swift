import ServiceManagement

/// Opening Scheduler when the user logs in.
@MainActor
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// True when macOS is waiting for the user to allow it in System Settings > General > Login Items.
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    /// Returns a message when the change could not be made.
    static func setEnabled(_ enabled: Bool) -> String? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return "Scheduler could not \(enabled ? "be added to" : "be removed from") the login items. \(error.localizedDescription)"
        }
    }
}
