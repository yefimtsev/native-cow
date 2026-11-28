import Foundation

/// The app's own settings, kept in UserDefaults. One place for each key and its default: the settings
/// pane binds to the key with `@AppStorage`, the app reads the value when it wires up the store.
enum Preferences {
    /// "Close Cloudflare WARP after signing in". On unless the user turned it off.
    static let closesOfficialAppKey = "autoCloseOfficialApp"

    static var closesOfficialApp: Bool {
        UserDefaults.standard.object(forKey: closesOfficialAppKey) as? Bool ?? true
    }
}
