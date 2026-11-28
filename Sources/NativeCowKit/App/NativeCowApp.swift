import SwiftUI

public struct NativeCowApp: App {
    @StateObject private var store: WarpStore

    public init() {
        // Started here, not in a view: the status stream must run before the popover is ever opened.
        let store = WarpStore()
        store.start()
        _store = StateObject(wrappedValue: store)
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
            Image(nsImage: MenuBarIcon.image(for: store.state.phase))
                .accessibilityLabel("NativeCow, \(store.state.title)")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(store: store)
        }
    }
}

@MainActor private var signalSources: [any DispatchSourceSignal] = []

/// `kill` and Ctrl-C end the process without willTerminate; turn them into a normal quit.
/// shortcut: SIGKILL and crashes still leave warp-cli behind until its next status line.
@MainActor private func quitOnSignals() {
    for number in [SIGTERM, SIGINT] {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        source.resume()
        signalSources.append(source)
    }
}
