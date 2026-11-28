import Foundation

/// The only place that knows warp-cli's JSON keys. A missing or renamed key degrades one value,
/// never the whole read: a parse throws only when the data is not a JSON object at all, or, for a
/// status, when the object does not say what the status is.
enum WarpParser {
    struct NotAnObject: Error {}
    struct NotAStatus: Error {}

    static func status(_ data: Data) throws -> WarpStatus {
        let json = try object(data)
        // Any other object on the stream (an error, say) is not news about the tunnel.
        guard let name = json["status"] as? String else { throw NotAStatus() }
        let connection: WarpStatus.Connection =
            switch name {
            case "Connected": .connected
            case "Connecting": .connecting
            case "Disconnected": .disconnected
            default: .unknown(name)
            }
        // A reason is a bare name ("NetworkHealthy") or a name with a payload ({"SettingsChanged": {…}}).
        let reason = json["reason"] as? String ?? (json["reason"] as? [String: Any])?.keys.first
        return WarpStatus(connection: connection, reason: reason)
    }

    static func tunnelStats(_ data: Data) throws -> TunnelStats {
        let json = try object(data)
        let tls = json["tls"] as? [String: Any]
        let edge = json["edge"] as? [String: Any]
        return TunnelStats(
            colo: edge?["colo"] as? String,
            latencyMs: json["estimated_latency_ms"] as? Int,
            loss: json["estimated_loss"] as? Double,
            // "MASQUE (HTTPS via UDP)" -> "MASQUE"
            protocolName: (json["protocol"] as? String)?.components(separatedBy: " (").first,
            postQuantum: tls?["post_quantum_enabled"] as? Bool ?? false,
            endpoint: json["v4_endpoint"] as? String,
            bytesSent: json["bytes_sent"] as? Int,
            bytesReceived: json["bytes_received"] as? Int,
            secsSinceHandshake: json["secs_since_last_handshake"] as? Int
        )
    }

    static func registration(_ data: Data) throws -> Registration {
        let account = try object(data)["account"] as? [String: Any]
        return Registration(
            accountType: account?["type"] as? String,
            organization: account?["organization"] as? String
        )
    }

    static func policy(_ data: Data) throws -> Policy {
        let settings = try object(data)["settings"] as? [String: Any] ?? [:]
        return Policy(
            switchLock: boolean(settings["switch_locked"]).map { $0.boolValue ? .locked : .unlocked } ?? .unknown,
            allowModeSwitch: settings["allow_mode_switch"] as? Bool ?? false,
            allowedToLeave: settings["allowed_to_leave"] as? Bool ?? false,
            operationMode: settings["operation_mode"] as? String,
            organization: settings["organization"] as? String,
            splitTunnelMode: settings["split_tunnel_mode"] as? String,
            splitTunnelIPCount: (settings["split_tunnel_ips"] as? [Any])?.count ?? 0,
            splitTunnelHostCount: (settings["split_tunnel_hosts"] as? [Any])?.count ?? 0
        )
    }

    static func virtualNetworks(_ data: Data) throws -> VirtualNetworks {
        let json = try object(data)
        let networks = (json["virtual_networks"] as? [[String: Any]] ?? []).compactMap { network -> VirtualNetwork? in
            guard let id = network["id"] as? String else { return nil }
            return VirtualNetwork(id: id, name: network["name"] as? String ?? id)
        }
        return VirtualNetworks(activeID: json["active_vnet_id"] as? String, networks: networks)
    }

    static func override(_ data: Data) throws -> Override {
        let json = try object(data)
        return Override(isSet: boolean(json["set"])?.boolValue ?? false, endsInSecs: json["ends_in_secs"] as? Int ?? 0)
    }

    /// A failed command prints `{"code": …, "error": "…"}` on stderr.
    static func errorMessage(_ data: Data) -> String? {
        (try? object(data))?["error"] as? String
    }

    /// `as? Bool` also takes the numbers 0 and 1, and 0 would read as "you may turn it off".
    /// What decides whether the switch is free has to be an actual JSON boolean.
    private static func boolean(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NotAnObject()
        }
        return json
    }
}
