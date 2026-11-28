import Foundation
@testable import NativeCowKit
import Testing

/// A recorded warp-cli: canned output per command line, and a record of the command lines asked for.
@MainActor
final class RecordedCLI {
    var replies: [[String]: Data] = [:]
    var statusLines: [String] = []
    private(set) var asked: [[String]] = []

    var client: WarpClient {
        .over(
            run: { [self] arguments in try await reply(to: arguments) },
            lines: { [self] arguments in
                AsyncThrowingStream { continuation in
                    Task { @MainActor in
                        self.asked.append(arguments)
                        self.statusLines.forEach { continuation.yield($0) }
                        continuation.finish()
                    }
                }
            }
        )
    }

    private func reply(to arguments: [String]) throws -> Data {
        asked.append(arguments)
        return try #require(replies[arguments], "nothing recorded for \(arguments)")
    }
}

@MainActor
struct TalkingToWarpCLI {
    let cli = RecordedCLI()

    @Test
    func everyReadAsksForJSONAndDecodesIt() async throws {
        cli.replies = try [
            ["-j", "tunnel", "stats"]: fixture("tunnel-stats"),
            ["-j", "registration", "show"]: fixture("registration-show"),
            ["-j", "settings", "list"]: fixture("settings-list"),
            ["-j", "vnet"]: fixture("vnet"),
            ["-j", "override", "show"]: fixture("override-show")
        ]
        let client = cli.client
        #expect(try await client.tunnelStats().colo == "KBP")
        #expect(try await client.registration().organization == "acme")
        #expect(try await client.policy().operationMode == "tunnel_only")
        #expect(try await client.virtualNetworks().networks.count == 1)
        #expect(try await client.override() == Override(isSet: false, endsInSecs: 0))
        #expect(cli.asked.count == 5)
    }

    @Test(arguments: [
        (WarpClient.Command.connect, ["-j", "connect"]),
        (.disconnect, ["-j", "disconnect"]),
        (.setMode(.warpDoh), ["-j", "mode", "warp+doh"]),
        (.setMode(.tunnelOnly), ["-j", "mode", "tunnel_only"]),
        (.setVirtualNetwork(id: "42"), ["-j", "vnet", "42"])
    ])
    func aCommandBecomesItsCommandLine(_ command: WarpClient.Command, _ arguments: [String]) async throws {
        cli.replies = [arguments: Data()]
        try await cli.client.send(command)
        #expect(cli.asked == [arguments])
    }

    @Test
    func theStatusStreamListensAndSkipsLinesItCannotRead() async throws {
        cli.statusLines = [
            #"{"status":"Connecting","reason":"EstablishingConnection"}"#,
            "warp-cli: something that is not JSON",
            #"{"code":"X","error":"an object that is not a status"}"#,
            #"{"status":"Connected","reason":"NetworkHealthy"}"#
        ]
        var statuses: [WarpStatus] = []
        for try await status in cli.client.statuses() {
            statuses.append(status)
        }
        #expect(statuses == [.connecting, .connected])
        #expect(cli.asked == [["-l", "-j", "status"]])
    }

    /// The real wiring, with a script in place of the binary: the daemon's refusal reaches the caller as text.
    @Test
    func aRefusalFromTheBinaryIsReportedInItsOwnWords() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let refusal = try #require(try String(bytes: fixture("error-not-connected"), encoding: .utf8))
        try Data("#!/bin/sh\ncat >&2 <<'JSON'\n\(refusal)\nJSON\nexit 1\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }

        await #expect(throws: WarpClient.Failure(errorDescription: "WARP is not connected.")) {
            try await WarpClient.live(path: script.path).tunnelStats()
        }
    }
}

struct ExplainingAFailure {
    private func message(_ failure: ChildProcess.Failure) -> String? {
        WarpClient.Failure(failure).errorDescription
    }

    private func exited(_ status: Int32 = 1, output: String = "", errorOutput: String = "") -> ChildProcess.Failure {
        .exited(status: status, output: Data(output.utf8), errorOutput: Data(errorOutput.utf8))
    }

    @Test
    func theDaemonsMessageIsUsedWhereverItWasPrinted() {
        #expect(message(exited(errorOutput: #"{"code":"X","error":"Switch is locked"}"#)) == "Switch is locked")
        #expect(message(exited(output: #"{"code":"X","error":"Switch is locked"}"#)) == "Switch is locked")
    }

    @Test
    func plainTextIsPassedOn() {
        #expect(message(exited(errorOutput: "error: unrecognized subcommand\n")) == "error: unrecognized subcommand")
    }

    @Test
    func anEmptyLineOnStderrDoesNotHideWhatStdoutSaid() {
        #expect(message(exited(output: "Daemon is busy\n", errorOutput: "\n")) == "Daemon is busy")
    }

    @Test
    func aSilentFailureStillSaysSomething() {
        #expect(message(exited(2)) == "warp-cli exited with status 2")
        #expect(message(.timedOut) == "warp-cli did not answer in time")
        #expect(message(.notStarted("No such file")) == "No such file")
    }
}

struct SignInPage {
    @Test
    func anOrganizationNameBecomesItsAccessHost() {
        #expect(OfficialApp.signInURL(organization: "acme")?.absoluteString == "https://acme.cloudflareaccess.com/warp")
        #expect(OfficialApp.signInURL(organization: "acme-2")?.host == "acme-2.cloudflareaccess.com")
    }

    /// The name comes from the daemon; anything that is not one DNS label could lead somewhere else.
    @Test(arguments: ["", "evil.example", "evil.example/", "a b", "acme?x=", "-acme", "acme-", "user@acme", "ацме"])
    func anythingElseOpensNoPage(_ name: String) {
        #expect(OfficialApp.signInURL(organization: name) == nil)
    }

    @Test
    func aNameLongerThanADNSLabelOpensNoPage() {
        #expect(OfficialApp.signInURL(organization: String(repeating: "a", count: 64)) == nil)
    }
}

/// Not run by default: `LIVE=1 swift test --filter LiveDaemon` asks the daemon on this Mac.
/// Reads only, so it is safe on a working tunnel, and it is the check that warp-cli still speaks
/// the JSON the fixtures were recorded from.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LIVE"] != nil))
struct LiveDaemon {
    let client = WarpClient.live(path: WarpClient.defaultPath)

    @Test
    func everyReadAnswersWithSomethingTheParserKnows() async throws {
        #expect(try await client.registration().accountType != nil)
        let policy = try await client.policy()
        #expect(policy.operationMode != nil)
        // Unknown here means the key was renamed: the switch would be stuck on with no reason shown.
        #expect(policy.switchLock != .unknown)
        #expect(try await client.virtualNetworks() != VirtualNetworks())
        _ = try await client.override()
    }

    @Test
    func theStatusStreamReportsWhereTheTunnelStands() async throws {
        var statuses = client.statuses().makeAsyncIterator()
        let first = try #require(try await statuses.next())
        #expect([.connected, .connecting, .disconnected].contains(first.connection))
        if first.connection == .connected {
            #expect(try await client.tunnelStats() != TunnelStats())
        }
    }
}
