import SwiftUI

/// One pane, no tabs: two switches and a read-only summary do not need a toolbar to navigate.
struct SettingsView: View {
    @ObservedObject var store: WarpStore
    let loginItem: LoginItem
    let cliPath: String

    @AppStorage(Preferences.closesOfficialAppKey) private var closesOfficialApp = true
    @State private var loginStatus = LoginItem.Status.disabled
    @State private var loginError: String?

    private var state: WarpState {
        store.state
    }

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(get: { loginStatus == .enabled }, set: setLaunchAtLogin))
            } footer: {
                if let loginError {
                    Text(loginError).foregroundStyle(.red)
                } else if loginStatus == .requiresApproval {
                    Text("Allow NativeCow in System Settings › General › Login Items.")
                }
            }
            Section {
                Toggle("Close Cloudflare WARP after signing in", isOn: $closesOfficialApp)
            } footer: {
                Text(
                    "Signing in goes through your browser and opens the official app for a moment. "
                        + "NativeCow closes it once the tunnel is up, unless you already had it open."
                )
            }
            // What the organization allows, read-only. `always_on` is left out: it is the switch, not a policy.
            Section("Organization") {
                row("Name", state.organization)
                row("Account", state.registration.map { $0.isTeam ? "Zero Trust" : ($0.accountType ?? "Unknown") })
                if let policy = state.policy {
                    row("Switch", switchLock(policy))
                    row("Mode", policy.operationMode.map { OperationMode(rawValue: $0)?.title ?? $0 })
                    row("Changing mode", policy.allowModeSwitch ? "Allowed" : "Not allowed")
                    row("Leaving the organization", policy.allowedToLeave ? "Allowed" : "Not allowed")
                    row("Split tunnel", splitTunnel(policy))
                }
            }
            Section {
                row("Daemon", state.daemonAvailable ? "Responding" : "Not responding")
            } header: {
                Text("Client")
            } footer: {
                Text(cliPath).textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .task { await store.refresh() }
        // The login item can be switched off in System Settings while this window is open.
        .onAppear { loginStatus = loginItem.status() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginStatus = loginItem.status()
        }
    }

    private func row(_ label: String, _ value: String?) -> some View {
        LabeledContent(label, value: value ?? "Unknown")
    }

    private func switchLock(_ policy: Policy) -> String? {
        switch policy.switchLock {
        case .locked: "Locked on"
        case .unlocked: "You can turn it off"
        case .unknown: nil
        }
    }

    private func splitTunnel(_ policy: Policy) -> String {
        let mode: String? =
            switch policy.splitTunnelMode {
            case "include": "Only listed routes"
            case "exclude": "All but listed routes"
            case let other: other
            }
        let count = "\(policy.splitTunnelIPCount) routes, \(policy.splitTunnelHostCount) hosts"
        return [mode, count].compactMap(\.self).joined(separator: " · ")
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            try loginItem.setEnabled(on)
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        // Read it back: the system, not the toggle, decides whether the login item is on.
        loginStatus = loginItem.status()
    }
}

#Preview {
    SettingsView(store: WarpStore(preview: .previewConnected), loginItem: .inert, cliPath: WarpClient.defaultPath)
}
