import ServiceManagement

/// Launch at login (spec F5), backed by `SMAppService.mainApp`. The user can also switch it off — or have to approve
/// it — in System Settings → General → Login Items & Extensions, so the state is always read back from the system, never stored.
enum LaunchAtLogin {
    enum State: Equatable {
        case enabled
        case disabled
        /// Registered, but the user has to allow it in System Settings → Login Items.
        case requiresApproval
    }

    @MainActor static var state: State {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        default: .disabled   // .notRegistered, .notFound
        }
    }

    @MainActor static func set(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    @MainActor static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
