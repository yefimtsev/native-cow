import SwiftUI

// The pieces the popover is assembled from: menu-style rows and the way out of the window.

/// MenuBarExtra has no API to close its own window, and the window stays up when a click inside it
/// opens something else. The click or key press that got us here came through that window, so close that one.
@MainActor
func closePopover() {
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
            // The button's own keyboard shortcut is already announced.
            Text(shortcut).foregroundStyle(.tertiary).accessibilityHidden(true)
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
/// A plain button, so a click, ⌘, and VoiceOver all take the same path.
struct SettingsRow: View {
    var body: some View {
        if #available(macOS 14, *) {
            OpenSettingsRow()
        } else {
            SettingsButton { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
        }
    }
}

@available(macOS 14, *)
private struct OpenSettingsRow: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        SettingsButton { openSettings() }
    }
}

private struct SettingsButton: View {
    let open: () -> Void

    var body: some View {
        Button {
            NSApp.activate(ignoringOtherApps: true)
            open()
            closePopover()
        } label: {
            MenuRowLabel(title: "Settings…", shortcut: "⌘,")
        }
        .keyboardShortcut(",")
    }
}
