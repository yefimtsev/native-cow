import Foundation
@testable import NativeCowKit
import Testing

private func json(_ text: String) -> Data {
    Data(text.utf8)
}

struct RecordedFixtures {
    @Test
    func status() throws {
        let status = try WarpParser.status(fixture("status-connected"))
        #expect(status == WarpStatus(connection: .connected, reason: "NetworkHealthy"))
    }

    /// Recorded after the switch was turned off: the reason carries the old and new settings as a payload.
    @Test
    func statusDisconnected() throws {
        let status = try WarpParser.status(fixture("status-disconnected"))
        #expect(status == WarpStatus(connection: .disconnected, reason: "SettingsChanged"))
    }

    /// stderr of `tunnel stats` while disconnected (exit code 1).
    @Test
    func errorMessage() throws {
        #expect(try WarpParser.errorMessage(fixture("error-not-connected")) == "WARP is not connected.")
        #expect(WarpParser.errorMessage(Data("error: unrecognized subcommand".utf8)) == nil)
    }

    @Test
    func tunnelStats() throws {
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

    @Test
    func registration() throws {
        let registration = try WarpParser.registration(fixture("registration-show"))
        #expect(registration == Registration(accountType: "team", organization: "acme"))
        #expect(registration.isTeam)
    }

    @Test
    func policy() throws {
        let policy = try WarpParser.policy(fixture("settings-list"))
        #expect(policy == Policy(
            switchLock: .unlocked, allowModeSwitch: false, allowedToLeave: true,
            operationMode: "tunnel_only", organization: "acme", splitTunnelMode: "include",
            splitTunnelIPCount: 2, splitTunnelHostCount: 0
        ))
    }

    @Test
    func virtualNetworks() throws {
        let vnets = try WarpParser.virtualNetworks(fixture("vnet"))
        #expect(vnets.activeID == "00000000-0000-0000-0000-000000000000")
        #expect(vnets.networks == [
            VirtualNetwork(id: "00000000-0000-0000-0000-000000000000", name: "default")
        ])
    }

    @Test
    func override() throws {
        #expect(try WarpParser.override(fixture("override-show")) == Override())
        let now = Date()
        #expect(
            try WarpParser.override(fixture("override-running"), now: now)
                == Override(isSet: true, endsAt: now.addingTimeInterval(3596))
        )
    }
}

/// warp-cli JSON is not a contract: shapes we have not seen must degrade, not fail.
struct ParserTolerance {
    @Test
    func unknownStatusIsKept() throws {
        let status = try WarpParser.status(json(#"{"status":"Hibernating","reason":"Moo","extra":[1,2]}"#))
        #expect(status == WarpStatus(connection: .unknown("Hibernating"), reason: "Moo"))
    }

    @Test
    func knownStatuses() throws {
        #expect(try WarpParser.status(json(#"{"status":"Connecting"}"#)).connection == .connecting)
        #expect(try WarpParser.status(json(#"{"status":"Disconnected"}"#)).connection == .disconnected)
    }

    @Test
    func reasonWithPayloadUsesItsName() throws {
        let status = try WarpParser.status(json(#"{"status":"Disconnected","reason":{"Paused":{"secs":60}}}"#))
        #expect(status.reason == "Paused")
    }

    @Test
    func emptyObjectParsesEverywhere() throws {
        let empty = json("{}")
        #expect(try WarpParser.tunnelStats(empty) == TunnelStats())
        #expect(try WarpParser.registration(empty) == Registration())
        #expect(try WarpParser.policy(empty) == Policy())
        #expect(try WarpParser.virtualNetworks(empty) == VirtualNetworks())
        #expect(try WarpParser.override(empty) == Override())
    }

    /// An error object on the status stream must not pass for "the daemon is there and disconnected".
    @Test(arguments: ["{}", #"{"code":"X","error":"no"}"#, #"{"status":7}"#])
    func anObjectWithoutAStatusIsNotAStatus(_ text: String) {
        #expect(throws: WarpParser.NotAStatus.self) { try WarpParser.status(json(text)) }
    }

    @Test
    func aMissingLockIsUnknownNotUnlocked() throws {
        #expect(try WarpParser.policy(json(#"{"settings":{}}"#)).switchLock == .unknown)
        #expect(try WarpParser.policy(json(#"{"settings":{"switch_locked":true}}"#)).switchLock == .locked)
        // Foundation would read the number 0 as `false`, which here means "you may turn it off".
        #expect(try WarpParser.policy(json(#"{"settings":{"switch_locked":0}}"#)).switchLock == .unknown)
        // An override frees the switch too, so the same goes for it.
        #expect(try WarpParser.override(json(#"{"set":1,"ends_in_secs":60}"#)) == Override())
    }

    /// The seconds left count from the moment the reply is read.
    @Test
    func anOverrideEndsThatManySecondsAfterItWasRead() throws {
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        let running = try WarpParser.override(json(#"{"set":true,"ends_in_secs":60}"#), now: now)
        #expect(running == Override(isSet: true, endsAt: now.addingTimeInterval(60)))
        #expect(try WarpParser.override(json(#"{"set":true}"#), now: now) == Override(isSet: true, endsAt: nil))
        #expect(try WarpParser.override(json(#"{"set":false,"ends_in_secs":60}"#), now: now) == Override())
    }

    @Test
    func wrongTypesAreIgnored() throws {
        let stats = try WarpParser.tunnelStats(json(#"{"estimated_latency_ms":"fast","edge":"KBP","tls":null}"#))
        #expect(stats == TunnelStats())
    }

    @Test(arguments: ["[]", "\"Connected\"", "", "not json"])
    func nonObjectThrows(_ text: String) {
        #expect(throws: WarpParser.NotAnObject.self) { try WarpParser.status(json(text)) }
    }
}
