import ServiceManagement
import SwiftUI

/// One pane, no tabs: two switches and a read-only summary do not need a toolbar to navigate.
struct SettingsView: View {
    @ObservedObject var store: WarpStore
    @AppStorage(OfficialApp.autoCloseKey) private var autoClose = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchError: String?

    private var state: WarpState { store.state }
    private var cliFound: Bool { FileManager.default.isExecutableFile(atPath: WarpCLI.defaultPath) }

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
            } footer: {
                if let launchError {
                    Text(launchError).foregroundStyle(.red)
                }
            }
            Section {
                Toggle("Close Cloudflare WARP after signing in", isOn: $autoClose)
            } footer: {
                Text("Signing in goes through your browser and opens the official app for a moment. NativeCow closes it once the tunnel is up.")
            }
            // What the organization allows, read-only. `always_on` is left out: it is the switch, not a policy.
            Section("Organization") {
                row("Name", state.organization)
                row("Account", state.registration.map { $0.isTeam ? "Zero Trust" : ($0.accountType ?? "Unknown") })
                if let policy = state.policy {
                    row("Switch", policy.switchLocked ? "Locked on" : "You can turn it off")
                    row("Mode", policy.operationMode)
                    row("Changing mode", policy.allowModeSwitch ? "Allowed" : "Not allowed")
                    row("Leaving the organization", policy.allowedToLeave ? "Allowed" : "Not allowed")
                    row("Split tunnel", splitTunnel(policy))
                }
            }
            Section {
                LabeledContent("warp-cli") {
                    Text(cliFound ? "Found" : "Not found").foregroundStyle(cliFound ? .secondary : Color.red)
                }
            } header: {
                Text("Client")
            } footer: {
                Text(WarpCLI.defaultPath).textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .task { await store.refresh() }
    }

    private func row(_ label: String, _ value: String?) -> some View {
        LabeledContent(label, value: value ?? "Unknown")
    }

    private func splitTunnel(_ policy: Policy) -> String {
        let mode = policy.splitTunnelMode.map { $0 == "include" ? "Only listed routes" : "All but listed routes" }
        let count = "\(policy.splitTunnelIPCount) routes, \(policy.splitTunnelHostCount) hosts"
        return [mode, count].compactMap { $0 }.joined(separator: " · ")
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchError = nil
        } catch {
            launchError = error.localizedDescription
        }
        // Read it back: the system, not the toggle, decides whether the login item is on.
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

#Preview { SettingsView(store: WarpStore(preview: .previewConnected)) }
