import AppKit
@testable import NativeCowKit
import SwiftUI
import Testing

/// Not a check: `RENDER_DIR=/some/dir swift test --filter Render` writes a PNG of the popover and the
/// menu bar icon for every preview state, so the UI can be looked at without opening Xcode.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RENDER_DIR"] != nil))
struct Render {
    static let states: [(String, WarpState)] = [
        ("1-connected", .previewConnected), ("2-connecting", .previewConnecting),
        ("3-disconnected", .previewDisconnected), ("4-daemon-down", .previewDaemonDown),
        ("5-locked", .previewLocked), ("6-reauth", .previewReauth), ("7-paused", .previewPaused),
        ("8-all-controls", .previewAllControls),
        ("9-override-active", .previewLocked.with { $0.override = Override(isSet: true, endsAt: Date(timeIntervalSinceNow: 600)) })
    ]

    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func popoversAndIcons(_ appearance: NSAppearance.Name) throws {
        let directory = try URL(fileURLWithPath: #require(ProcessInfo.processInfo.environment["RENDER_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suffix = appearance == .darkAqua ? "dark" : "light"
        try write(
            SettingsView(
                store: WarpStore(preview: .previewConnected), loginItem: .inert, cliPath: WarpClient.defaultPath
            ),
            appearance, to: directory.appendingPathComponent("settings-\(suffix).png")
        )
        for (name, state) in Self.states {
            try write(
                PopoverView(store: WarpStore(preview: state)), appearance,
                to: directory.appendingPathComponent("popover-\(name)-\(suffix).png")
            )
            try write(
                Image(nsImage: MenuBarIcon.image(for: state.phase)).resizable().frame(width: 90, height: 90)
                    .padding(8),
                appearance, to: directory.appendingPathComponent("icon-\(name)-\(suffix).png")
            )
        }
    }

    private func write(_ content: some View, _ appearance: NSAppearance.Name, to url: URL) throws {
        // An opaque background: the PNG would otherwise be transparent under light-on-dark text.
        let view = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = view
        window.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }
}
