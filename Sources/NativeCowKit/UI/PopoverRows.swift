import SwiftUI

// The pieces the popover is assembled from: menu-style rows and the way out of the window.

/// MenuBarExtra has no API to close its own window, and the window stays up when a click inside it
/// opens something else. The click that got us here came through that window, so close that one.
@MainActor func closePopover() {
    NSApp.currentEvent?.window?.close()
}

/// A menu-like row: title on the left, its keyboard shortcut on the right.
struct MenuRowLabel: View {
    let title: String
    let shortcut: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(shortcut).foregroundStyle(.tertiary)
        }
        .modifier(RowHighlight())
    }
}

/// The rounded highlight the system's menu bar panels show under the pointer.
struct RowHighlight: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .padding(.horizontal, 5)
    }
}

/// Opens the Settings scene and brings it forward: a menu bar app is never the active app on its own.
struct SettingsRow: View {
    private let label = MenuRowLabel(title: "Settings…", shortcut: "⌘,")

    var body: some View {
        if #available(macOS 14, *) {
            SettingsLink { label }
                .keyboardShortcut(",")
                .simultaneousGesture(TapGesture().onEnded {
                    NSApp.activate(ignoringOtherApps: true)
                    closePopover()
                })
        } else {
            Button {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                closePopover()
            } label: {
                label
            }
            .keyboardShortcut(",")
        }
    }
}
