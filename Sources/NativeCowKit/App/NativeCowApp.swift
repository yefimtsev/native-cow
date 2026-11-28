import SwiftUI

/// The scenes, and the one place where the app is wired to the real daemon, the real official app
/// and the real login item. Everything below takes them as arguments.
public struct NativeCowApp: App {
    private static let cliPath = WarpClient.defaultPath

    @State private var store: WarpStore

    public init() {
        // Started here, not in a view: the status stream must run before the popover is ever opened.
        let store = WarpStore(
            client: .live(path: Self.cliPath),
            officialApp: .live,
            closesOfficialApp: { Preferences.closesOfficialApp }
        )
        store.start()
        _store = State(initialValue: store)
        // warp-cli would otherwise outlive the app until its next write to the closed pipe.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { store.stop() }
        }
        quitOnSignals()
    }

    public var body: some Scene {
        MenuBarExtra {
            PopoverView(store: store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(store: store, loginItem: .live, cliPath: Self.cliPath)
        }
    }
}

/// A view of its own, so that it reads the store in a view body: that is where a change to the
/// store is sure to redraw it. Read in the scene's body, the icon could miss an update.
private struct MenuBarLabel: View {
    let store: WarpStore

    var body: some View {
        Image(nsImage: MenuBarIcon.image(for: store.state.phase))
            .accessibilityLabel("NativeCow, \(store.state.title)")
    }
}

@MainActor
private var signalSources: [any DispatchSourceSignal] = []

/// `kill` and Ctrl-C end the process without willTerminate; turn them into a normal quit.
/// shortcut: SIGKILL and crashes still leave warp-cli behind until its next status line.
@MainActor
private func quitOnSignals() {
    for number in [SIGTERM, SIGINT] {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        source.resume()
        signalSources.append(source)
    }
}
