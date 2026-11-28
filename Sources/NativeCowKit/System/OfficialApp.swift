import AppKit

/// The official Cloudflare WARP app. `warp-cli` cannot run the browser sign-in, so the official app
/// has to wake up for a moment to hand the token to the daemon (docs/ui.md §5).
/// A value of closures for the same reason as WarpClient: the store stays free of AppKit and testable.
/// It only acts; when to close the app is the store's decision.
struct OfficialApp: Sendable {
    /// Launches the app. False when it is not installed.
    var open: @MainActor @Sendable () -> Bool
    /// Opens the organization's sign-in page in the default browser. False when there is no such page.
    var openSignIn: @MainActor @Sendable (_ organization: String) -> Bool
    var isRunning: @MainActor @Sendable () -> Bool
    /// Notes the instances running now and returns what quits exactly those. One launched later is
    /// somebody else's and stays up.
    var quitter: @MainActor @Sendable () -> @MainActor () -> Void
}

extension OfficialApp {
    static let bundleID = "com.cloudflare.1dot1dot1dot1.macos"

    static let live = OfficialApp(
        open: {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return false }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return true
        },
        openSignIn: { organization in
            guard let url = signInURL(organization: organization) else { return false }
            return NSWorkspace.shared.open(url)
        },
        isRunning: { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty },
        quitter: {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            return { running.forEach { $0.terminate() } }
        }
    )

    /// Does nothing and reports success. For previews and renders.
    static let inert = OfficialApp(open: { true }, openSignIn: { _ in true }, isRunning: { false }, quitter: { {} })

    /// The organization's name comes from the daemon and becomes a host name, so it has to be exactly
    /// one DNS label: anything else could point the browser at another site.
    static func signInURL(organization: String) -> URL? {
        let label = organization.unicodeScalars
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        guard (1 ... 63).contains(label.count), label.allSatisfy(allowed.contains),
              label.first != "-", label.last != "-"
        else { return nil }
        return URL(string: "https://\(organization).cloudflareaccess.com/warp")
    }
}
