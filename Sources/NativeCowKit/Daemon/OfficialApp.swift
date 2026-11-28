import AppKit

/// The official Cloudflare WARP app. `warp-cli` cannot run the browser sign-in, so the official app
/// has to wake up for a moment to hand the token to the daemon (docs/ui.md §5).
/// A value of closures for the same reason as WarpCLI: the store stays free of AppKit and testable.
struct OfficialApp: Sendable {
    /// Launches the app. False when it is not installed.
    var open: @MainActor @Sendable () -> Bool
    /// Opens the organization's sign-in page in the default browser. False when there is no such page.
    var openSignIn: @MainActor @Sendable (_ organization: String) -> Bool
    /// Called once the tunnel is up after a sign-in that NativeCow started.
    var closeAfterSignIn: @MainActor @Sendable () -> Void
}

extension OfficialApp {
    static let bundleID = "com.cloudflare.1dot1dot1dot1.macos"
    /// UserDefaults key of the "close the official app after signing in" setting; on unless set to false.
    static let autoCloseKey = "autoCloseOfficialApp"

    static let live = OfficialApp(
        open: {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return false }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return true
        },
        openSignIn: { organization in
            guard let url = URL(string: "https://\(organization).cloudflareaccess.com/warp") else { return false }
            return NSWorkspace.shared.open(url)
        },
        closeAfterSignIn: {
            guard UserDefaults.standard.object(forKey: autoCloseKey) as? Bool ?? true else { return }
            Task { @MainActor in
                // Give the handshake a moment before closing the app that delivered the token.
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() }
            }
        }
    )

    /// Does nothing and reports success. For previews and renders.
    static let inert = OfficialApp(open: { true }, openSignIn: { _ in true }, closeAfterSignIn: {})
}
