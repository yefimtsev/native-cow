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

    var isTeam: Bool { accountType == "team" }
}

/// The organization's settings the UI acts on. `always_on` is not here: it is the position of the
/// switch (source `user_set`), which the status stream already reports.
struct Policy: Equatable, Sendable {
    var switchLocked = false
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
    var endsInSecs = 0
}
