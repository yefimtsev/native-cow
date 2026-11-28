import Foundation
import Testing
@testable import NativeCowKit

/// Fixtures were recorded from WARP 2026.8.2115.0 on a `team` account and redacted.
func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private func json(_ text: String) -> Data { Data(text.utf8) }

@Suite struct RecordedFixtures {
    @Test func status() throws {
        let status = try WarpParser.status(fixture("status-connected"))
        #expect(status == WarpStatus(connection: .connected, reason: "NetworkHealthy"))
    }

    /// Recorded after the switch was turned off: the reason carries the old and new settings as a payload.
    @Test func statusDisconnected() throws {
        let status = try WarpParser.status(fixture("status-disconnected"))
        #expect(status == WarpStatus(connection: .disconnected, reason: "SettingsChanged"))
    }

    /// stderr of `tunnel stats` while disconnected (exit code 1).
    @Test func errorMessage() throws {
        #expect(try WarpParser.errorMessage(fixture("error-not-connected")) == "WARP is not connected.")
        #expect(WarpParser.errorMessage(Data("error: unrecognized subcommand".utf8)) == nil)
    }

    @Test func tunnelStats() throws {
        let stats = try WarpParser.tunnelStats(fixture("tunnel-stats"))
        #expect(stats.colo == "KBP")
        #expect(stats.latencyMs == 15)
        #expect(stats.loss == 0.00036580465)
        #expect(stats.protocolName == "MASQUE")
        #expect(stats.postQuantum)
        #expect(stats.endpoint == "192.0.2.1")
        #expect(stats.bytesSent == 1_072_846)
        #expect(stats.bytesReceived == 455_292)
        #expect(stats.secsSinceHandshake == 2851)
    }

    @Test func registration() throws {
        let registration = try WarpParser.registration(fixture("registration-show"))
        #expect(registration == Registration(accountType: "team", organization: "acme"))
        #expect(registration.isTeam)
    }

    @Test func policy() throws {
        let policy = try WarpParser.policy(fixture("settings-list"))
        #expect(policy == Policy(
            switchLocked: false, allowModeSwitch: false, allowedToLeave: true,
            operationMode: "tunnel_only", organization: "acme", splitTunnelMode: "include",
            splitTunnelIPCount: 2, splitTunnelHostCount: 0
        ))
    }

    @Test func virtualNetworks() throws {
        let vnets = try WarpParser.virtualNetworks(fixture("vnet"))
        #expect(vnets.activeID == "00000000-0000-0000-0000-000000000000")
        #expect(vnets.networks == [
            VirtualNetwork(id: "00000000-0000-0000-0000-000000000000", name: "default"),
        ])
    }

    @Test func override() throws {
        #expect(try WarpParser.override(fixture("override-show")) == Override(isSet: false, endsInSecs: 0))
    }
}

/// warp-cli JSON is not a contract: shapes we have not seen must degrade, not fail.
@Suite struct ParserTolerance {
    @Test func unknownStatusIsKept() throws {
        let status = try WarpParser.status(json(#"{"status":"Hibernating","reason":"Moo","extra":[1,2]}"#))
        #expect(status == WarpStatus(connection: .unknown("Hibernating"), reason: "Moo"))
    }

    @Test func knownStatuses() throws {
        #expect(try WarpParser.status(json(#"{"status":"Connecting"}"#)).connection == .connecting)
        #expect(try WarpParser.status(json(#"{"status":"Disconnected"}"#)).connection == .disconnected)
    }

    @Test func reasonWithPayloadUsesItsName() throws {
        let status = try WarpParser.status(json(#"{"status":"Disconnected","reason":{"Paused":{"secs":60}}}"#))
        #expect(status.reason == "Paused")
    }

    @Test func emptyObjectParsesEverywhere() throws {
        let empty = json("{}")
        #expect(try WarpParser.status(empty) == WarpStatus(connection: .unknown(""), reason: nil))
        #expect(try WarpParser.tunnelStats(empty) == TunnelStats())
        #expect(try WarpParser.registration(empty) == Registration())
        #expect(try WarpParser.policy(empty) == Policy())
        #expect(try WarpParser.virtualNetworks(empty) == VirtualNetworks())
        #expect(try WarpParser.override(empty) == Override())
    }

    @Test func wrongTypesAreIgnored() throws {
        let stats = try WarpParser.tunnelStats(json(#"{"estimated_latency_ms":"fast","edge":"KBP","tls":null}"#))
        #expect(stats == TunnelStats())
    }

    @Test(arguments: ["[]", "\"Connected\"", "", "not json"])
    func nonObjectThrows(_ text: String) {
        #expect(throws: WarpParser.NotAnObject.self) { try WarpParser.status(json(text)) }
    }
}
