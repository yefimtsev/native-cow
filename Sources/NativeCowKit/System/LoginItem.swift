import ServiceManagement

/// Launch at login. A value of closures, so previews and renders neither read nor change the real
/// login item of whoever runs them.
struct LoginItem: Sendable {
    enum Status: Equatable, Sendable {
        case enabled
        case disabled
        /// Registered, but switched off in System Settings › General › Login Items.
        case requiresApproval
    }

    var status: @MainActor @Sendable () -> Status
    var setEnabled: @MainActor @Sendable (Bool) throws -> Void
}

extension LoginItem {
    static let live = LoginItem(
        status: {
            switch SMAppService.mainApp.status {
            case .enabled: .enabled
            case .requiresApproval: .requiresApproval
            default: .disabled
            }
        },
        setEnabled: { enabled in
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        }
    )

    /// Always off and changes nothing. For previews and renders.
    static let inert = LoginItem(status: { .disabled }, setEnabled: { _ in })
}
