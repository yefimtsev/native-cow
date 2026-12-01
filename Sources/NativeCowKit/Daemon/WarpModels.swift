import Foundation

// What the app knows about the daemon, as plain values. How they are read from warp-cli is WarpParser's
// business; every field is optional or defaulted because that JSON is not a public contract.

struct WarpStatus: Equatable, Sendable {
    enum Connection: Equatable, Sendable {
        case connected, connecting, disconnected
        case unknown(String)
    }

    var connection: Connection
    /// The reason's name, e.g. "NetworkHealthy" or "SettingsChanged". Any payload is dropped.
    var reason: String?
}

struct TunnelStats: Equatable, Sendable {
    var colo: String?
    var latencyMs: Int?
    var loss: Double?
    var protocolName: String?
    var postQuantum = false
    var endpoint: String?
    var bytesSent: Int?
    var bytesReceived: Int?
    var secsSinceHandshake: Int?
}

struct Registration: Equatable, Sendable {
    var accountType: String?
    var organization: String?

    var isTeam: Bool {
        accountType == "team"
    }
}

/// The organization's settings the UI acts on. `always_on` is not here: it is the position of the
/// switch (source `user_set`), which the status stream already reports.
struct Policy: Equatable, Sendable {
    /// Whether the organization holds the switch on. Unknown until the daemon says so in as many
    /// words: a reply that leaves the key out must not read as permission to turn the tunnel off.
    enum SwitchLock: Equatable, Sendable {
        case unknown, locked, unlocked
    }

    var switchLock = SwitchLock.unknown
    var allowModeSwitch = false
    var allowedToLeave = false
    var operationMode: String?
    var organization: String?
    var splitTunnelMode: String?
    var splitTunnelIPCount = 0
    var splitTunnelHostCount = 0
}

struct VirtualNetwork: Equatable, Sendable, Identifiable {
    var id: String
    var name: String
}

struct VirtualNetworks: Equatable, Sendable {
    var activeID: String?
    var networks: [VirtualNetwork] = []
}

struct Override: Equatable, Sendable {
    var isSet = false
    /// When it runs out. The daemon reports seconds left; they become a moment as the reply is
    /// read, so the app can count down and give the switch back without asking again.
    var endsAt: Date?

    /// This reply, or `old` if it is the same override read again. Whole seconds counted from the
    /// moment of each read put its end up to a second apart; keeping the known end redraws nothing.
    func replacing(_ old: Self?) -> Self {
        guard let old, isSet == old.isSet else { return self }
        guard let endsAt, let oldEnd = old.endsAt else { return endsAt == old.endsAt ? old : self }
        return abs(endsAt.timeIntervalSince(oldEnd)) < 1.5 ? old : self
    }
}

// shortcut: assumes `operation_mode` in `settings list` uses these same tokens; only "tunnel_only" was
// seen live. Check the names once a profile that allows switching is recorded.
/// The modes `warp-cli mode` accepts, by the token it takes.
enum OperationMode: String, CaseIterable, Sendable {
    case warp
    case doh
    case warpDoh = "warp+doh"
    case dot
    case warpDot = "warp+dot"
    case proxy
    case tunnelOnly = "tunnel_only"

    var title: String {
        switch self {
        case .warp: "WARP"
        case .doh: "DNS over HTTPS only"
        case .warpDoh: "WARP with DNS over HTTPS"
        case .dot: "DNS over TLS only"
        case .warpDot: "WARP with DNS over TLS"
        case .proxy: "SOCKS5 proxy"
        case .tunnelOnly: "Tunnel only"
        }
    }
}
