import Foundation

/// Everything the UI shows, and the rules that turn daemon facts into what is on screen.
/// Pure values: the store fills it, views and tests read it.
struct WarpState: Equatable, Sendable {
    var daemonAvailable = true
    var status: WarpStatus?
    var stats: TunnelStats?
    var registration: Registration?
    var policy: Policy?
    var vnets: VirtualNetworks?
    var override: Override?
    /// What the user picked in a picker and the daemon has not confirmed yet. Kept apart from
    /// `policy` and `vnets`, which only ever hold what the daemon said.
    var pendingMode: String?
    var pendingNetworkID: String?

    enum Phase: Equatable, Sendable {
        case daemonDown, reauthRequired, connected, connecting, paused, disconnected
    }

    enum Banner: Equatable, Sendable {
        case daemonDown
        case reauth
        case override(endsInSecs: Int)
        case locked
        case paused
        case connecting(canCancel: Bool)
    }

    var phase: Phase {
        guard daemonAvailable else { return .daemonDown }
        // shortcut: "RegistrationMissing" and "Paused" are reason names read out of the warp-cli binary,
        // never seen live; check them against a recorded fixture once those states are captured.
        // The org's auto-reconnect timer is `auto_connect` in the SettingsChanged payload, not read yet.
        if status?.reason == "RegistrationMissing" {
            return .reauthRequired
        }
        switch status?.connection {
        case .connected: return .connected
        case .connecting: return .connecting
        case .disconnected where status?.reason == "Paused": return .paused
        default: return .disconnected
        }
    }

    /// At most one banner, in the priority order of docs/ui.md §3.
    var banner: Banner? {
        switch phase {
        case .daemonDown: .daemonDown
        case .reauthRequired: .reauth
        // A running override is why the switch is free and for how long: worth seeing in any phase,
        // whatever the daemon reports for the lock meanwhile.
        case _ where override?.isSet == true: .override(endsInSecs: override?.endsInSecs ?? 0)
        case .connected where isLocked: .locked
        case .paused: .paused
        case .connecting: .connecting(canCancel: canTurnOff)
        case .connected, .disconnected: nil
        }
    }

    /// What the pickers show: the user's choice while it is on its way, the daemon's word otherwise.
    var selectedMode: String? {
        pendingMode ?? policy?.operationMode
    }

    var selectedNetworkID: String? {
        pendingNetworkID ?? vnets?.activeID
    }

    var title: String {
        switch phase {
        case .daemonDown: "Daemon Stopped"
        case .reauthRequired: "Sign-In Required"
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case .paused: "Paused"
        case .disconnected: "Disconnected"
        }
    }

    /// `registration show` is the authority; `settings list` repeats the name and survives longer.
    var organization: String? {
        registration?.organization ?? policy?.organization
    }

    var subtitle: String? {
        guard let organization else { return nil }
        return registration?.isTeam == false ? organization : "\(organization) · Zero Trust"
    }

    var toggleIsOn: Bool {
        phase == .connected || phase == .connecting
    }

    var toggleEnabled: Bool {
        switch phase {
        case .daemonDown, .reauthRequired: false
        case .connected, .connecting: canTurnOff
        // Nothing is offered before the daemon has said where the tunnel stands.
        case .paused, .disconnected: status != nil
        }
    }

    /// Stats with nothing in them (a shape the parser did not recognise) would draw an empty row.
    var showsTelemetry: Bool {
        phase == .connected && stats != nil && stats != TunnelStats()
    }

    var showsModePicker: Bool {
        canChangeSettings && policy?.allowModeSwitch == true
    }

    var showsVnetPicker: Bool {
        canChangeSettings && (vnets?.networks.count ?? 0) > 1
    }

    /// The policy and the networks are kept while the daemon is away or signed out, but there is
    /// nobody to send a change to, so their controls are hidden like any other that does not apply.
    private var canChangeSettings: Bool {
        phase != .daemonDown && phase != .reauthRequired
    }

    /// Turning the tunnel off is the organization's call: it waits until the daemon has said the
    /// switch is free, or an override is running.
    private var canTurnOff: Bool {
        policy?.switchLock == .unlocked || overrideActive
    }

    private var isLocked: Bool {
        policy?.switchLock == .locked
    }

    private var overrideActive: Bool {
        override?.isSet == true
    }
}

/// One state per row of the states matrix in docs/ui.md §4, for previews and tests.
extension WarpState {
    static let previewConnected = WarpState(
        status: WarpStatus(connection: .connected, reason: "NetworkHealthy"),
        stats: TunnelStats(
            colo: "KBP", latencyMs: 11, loss: 0.0004, protocolName: "MASQUE", postQuantum: true,
            endpoint: "192.0.2.1", bytesSent: 1_072_846, bytesReceived: 455_292, secsSinceHandshake: 42
        ),
        registration: Registration(accountType: "team", organization: "acme"),
        policy: Policy(switchLock: .unlocked, operationMode: "tunnel_only", organization: "acme"),
        vnets: VirtualNetworks(activeID: "1", networks: [VirtualNetwork(id: "1", name: "default")]),
        override: Override()
    )

    static let previewConnecting = previewConnected.with {
        $0.status = WarpStatus(connection: .connecting, reason: "EstablishingConnection")
        $0.stats = nil
    }

    static let previewDisconnected = previewConnected.with {
        $0.status = WarpStatus(connection: .disconnected, reason: "Manual")
        $0.stats = nil
    }

    static let previewDaemonDown = previewDisconnected.with { $0.daemonAvailable = false }

    static let previewLocked = previewConnected.with { $0.policy?.switchLock = .locked }

    static let previewReauth = previewDisconnected.with {
        $0.status = WarpStatus(connection: .disconnected, reason: "RegistrationMissing")
    }

    static let previewPaused = previewDisconnected.with {
        $0.status = WarpStatus(connection: .disconnected, reason: "Paused")
    }

    /// The full control set: a profile that allows mode switching and has two networks.
    static let previewAllControls = previewConnected.with {
        $0.policy?.allowModeSwitch = true
        $0.vnets?.networks.append(VirtualNetwork(id: "2", name: "staging"))
    }

    func with(_ change: (inout WarpState) -> Void) -> WarpState {
        var copy = self
        change(&copy)
        return copy
    }
}
