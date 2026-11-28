import SwiftUI

/// Variant B of docs/ui.md, laid out like the system's own menu bar panels (Wi-Fi, Focus):
/// a header with the switch, inset separators, rows that highlight under the pointer.
/// No custom materials: the window supplies the glass, and stacking more on top fights it.
struct PopoverView: View {
    @ObservedObject var store: WarpStore
    @State private var detailsExpanded = false

    private static let inset: CGFloat = 14

    private var state: WarpState {
        store.state
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let banner = state.banner {
                bannerView(banner)
            }
            if state.showsTelemetry, let stats = state.stats {
                separator
                telemetry(stats)
            }
            if state.showsModePicker || state.showsVnetPicker {
                separator
                controls
            }
            separator
            footer
        }
        .padding(.vertical, 6)
        .frame(width: 300)
        .task { await store.refresh() }
    }

    private var separator: some View {
        Divider().padding(.horizontal, Self.inset).padding(.vertical, 5)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(nsImage: MenuBarIcon.glyph)
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(statusColor.gradient, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.title).font(.headline)
                    if let subtitle = state.subtitle {
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Toggle("Connection", isOn: Binding(get: { state.toggleIsOn }, set: store.setConnected))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(!state.toggleEnabled)
            }
            if let error = store.lastError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(.horizontal, Self.inset)
        .padding(.vertical, 8)
    }

    private var statusColor: Color {
        switch state.phase {
        case .connected: .green
        case .connecting, .reauthRequired: .orange
        case .daemonDown: .red
        case .paused: .blue
        case .disconnected: Color(nsColor: .systemGray)
        }
    }

    @ViewBuilder
    private func bannerView(_ banner: WarpState.Banner) -> some View {
        switch banner {
        case .daemonDown:
            card("WARP daemon isn't running", symbol: "exclamationmark.octagon.fill", tint: .red) {
                HStack {
                    Button("Retry", action: store.retry)
                    Button("Open Cloudflare WARP", action: leaving(store.openOfficialApp))
                }
            }
        case .reauth:
            card("Access session expired", symbol: "person.crop.circle.badge.exclamationmark", tint: .orange) {
                HStack {
                    Button("Sign In…", action: leaving(store.signIn)).buttonStyle(.borderedProminent)
                    Button("Open Cloudflare WARP", action: leaving(store.openOfficialApp))
                }
            }
        case let .override(endsAt?):
            // A relative date counts down on its own; the daemon is not asked again for it.
            card("Override active, ends in \(Text(endsAt, style: .relative))", symbol: "lock.open.fill", tint: .secondary)
        case .override(nil):
            card("Override active", symbol: "lock.open.fill", tint: .secondary)
        case .locked:
            // The override code is entered in the official app: warp-cli takes it only as an
            // argument, which any local user can read from the process list.
            card("Locked by organization", symbol: "lock.fill", tint: .secondary) {
                Button("Open Cloudflare WARP", action: leaving(store.openOfficialApp))
            }
        case .paused:
            // docs/ui.md says "Org policy will reconnect"; the pause may also be the user's own, so no blame.
            card("Will reconnect automatically", symbol: "clock.fill", tint: .blue) {
                Button("Connect Now") { store.setConnected(true) }
            }
        case let .connecting(canCancel):
            card("Connecting to tunnel…", symbol: "arrow.triangle.2.circlepath", tint: .orange) {
                if canCancel {
                    Button("Cancel") { store.setConnected(false) }
                }
            }
        }
    }

    /// A tinted card: what is wrong, then what the user can do about it. Without actions it is one line:
    /// a stack leaves no gap for content that is not there.
    private func card(
        _ text: LocalizedStringKey, symbol: String, tint: Color,
        @ViewBuilder actions: () -> some View = { EmptyView() }
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(text)
            } icon: {
                Image(systemName: symbol).foregroundStyle(tint)
            }
            actions().controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }

    /// For actions that take the user somewhere else: the popover must not stay behind. When the
    /// action could not go anywhere, the popover stays to show why.
    private func leaving(_ action: @escaping @MainActor () -> Bool) -> () -> Void {
        {
            if action() {
                closePopover()
            }
        }
    }

    private func telemetry(_ stats: TunnelStats) -> some View {
        VStack(spacing: 4) {
            Button {
                detailsExpanded.toggle()
            } label: {
                HStack {
                    Text(Self.joined(stats.colo, stats.latencyMs.map { "\($0) ms" })).monospacedDigit()
                    Spacer()
                    Text(Self.joined(stats.protocolName, stats.postQuantum ? "PQ" : nil)).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(detailsExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .modifier(RowHighlight())
            }
            .buttonStyle(.plain)
            .accessibilityHint(detailsExpanded ? "Hides tunnel details" : "Shows tunnel details")

            if detailsExpanded {
                VStack(spacing: 4) {
                    detail("Endpoint", stats.endpoint)
                    detail("Packet loss", stats.loss?.formatted(.percent.precision(.fractionLength(2))))
                    detail("Sent", stats.bytesSent.map(Self.bytes))
                    detail("Received", stats.bytesReceived.map(Self.bytes))
                    detail("Last handshake", stats.secsSinceHandshake.map { "\(Self.duration($0)) ago" })
                }
                .font(.subheadline)
                .padding(.horizontal, Self.inset)
                .padding(.bottom, 3)
            }
        }
    }

    @ViewBuilder
    private func detail(_ label: String, _ value: String?) -> some View {
        if let value {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer()
                Text(value).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var controls: some View {
        VStack(spacing: 6) {
            if state.showsModePicker {
                let current = state.selectedMode
                control("Mode", selection: Binding(get: { current }, set: setMode)) {
                    ForEach(OperationMode.allCases, id: \.self) { Text($0.title).tag(String?.some($0.rawValue)) }
                    // A value this build does not know is still what is selected, so it needs a row.
                    if current.flatMap(OperationMode.init) == nil {
                        Text(current ?? "Unknown").tag(current)
                    }
                }
            }
            if state.showsVnetPicker {
                let networks = state.vnets?.networks ?? []
                let active = state.selectedNetworkID
                control("Virtual Network", selection: Binding(get: { active }, set: setVirtualNetwork)) {
                    ForEach(networks) { Text($0.name).tag(String?.some($0.id)) }
                    if !networks.contains(where: { $0.id == active }) {
                        Text(active ?? "Unknown").tag(active)
                    }
                }
            }
        }
        .padding(.horizontal, Self.inset)
        .padding(.vertical, 2)
    }

    private func setMode(_ token: String?) {
        if let mode = token.flatMap(OperationMode.init) {
            store.setMode(mode)
        }
    }

    private func setVirtualNetwork(_ id: String?) {
        if let id {
            store.setVirtualNetwork(id: id)
        }
    }

    /// Label on the left, menu on the right; a bare Picker centres its label against the menu.
    private func control(
        _ title: String, selection: Binding<String?>, @ViewBuilder options: () -> some View
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            Picker(title, selection: selection, content: options)
                .labelsHidden()
                .fixedSize()
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            SettingsRow()
            Button {
                NSApp.terminate(nil)
            } label: {
                MenuRowLabel(title: "Quit NativeCow", shortcut: "⌘Q")
            }
            .keyboardShortcut("q")
        }
        .buttonStyle(.plain)
    }

    private static func joined(_ parts: String?...) -> String {
        parts.compactMap(\.self).joined(separator: " · ")
    }

    private static func bytes(_ count: Int) -> String {
        Int64(count).formatted(.byteCount(style: .binary))
    }

    private static func duration(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
    }
}

#Preview("Connected") { PopoverView(store: WarpStore(preview: .previewConnected)) }
#Preview("Connecting") { PopoverView(store: WarpStore(preview: .previewConnecting)) }
#Preview("Disconnected") { PopoverView(store: WarpStore(preview: .previewDisconnected)) }
#Preview("Daemon down") { PopoverView(store: WarpStore(preview: .previewDaemonDown)) }
#Preview("Locked") { PopoverView(store: WarpStore(preview: .previewLocked)) }
#Preview("Re-auth") { PopoverView(store: WarpStore(preview: .previewReauth)) }
#Preview("Paused") { PopoverView(store: WarpStore(preview: .previewPaused)) }
#Preview("All controls") { PopoverView(store: WarpStore(preview: .previewAllControls)) }
