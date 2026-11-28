import Foundation
import Testing
@testable import NativeCowKit

/// A scripted warp-cli: canned replies per command, a hand-fed status stream, a record of what was asked.
final class FakeCLI: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [String: Result<Data, WarpCLI.Failure>] = [:]
    private var recorded: [[String]] = []
    private var continuation: AsyncThrowingStream<WarpStatus, Error>.Continuation?

    var calls: [[String]] { lock.withLock { recorded } }
    var isStreaming: Bool { lock.withLock { continuation != nil } }

    func reply(_ command: String, _ data: Data) { lock.withLock { replies[command] = .success(data) } }
    func fail(_ command: String, _ message: String) {
        lock.withLock { replies[command] = .failure(WarpCLI.Failure(errorDescription: message)) }
    }
    func send(_ status: WarpStatus) { lock.withLock { continuation }?.yield(status) }
    func endStream() { lock.withLock { continuation }?.finish() }

    /// Replies for every read, from the recorded fixtures.
    func replyWithFixtures() throws {
        reply("settings list", try fixture("settings-list"))
        reply("registration show", try fixture("registration-show"))
        reply("vnet", try fixture("vnet"))
        reply("override show", try fixture("override-show"))
        reply("tunnel stats", try fixture("tunnel-stats"))
    }

    var cli: WarpCLI {
        WarpCLI(
            run: { [self] args in
                let reply = lock.withLock {
                    recorded.append(args)
                    return replies[args.joined(separator: " ")]
                }
                return try (reply ?? .failure(WarpCLI.Failure(errorDescription: "no reply scripted"))).get()
            },
            statusStream: { [self] in
                AsyncThrowingStream { continuation in lock.withLock { self.continuation = continuation } }
            }
        )
    }
}

@MainActor
final class OfficialAppSpy {
    var installed = true
    var opened = 0
    var signIns: [String] = []
    var closes = 0

    var app: OfficialApp {
        OfficialApp(
            open: { self.opened += 1; return self.installed },
            openSignIn: { self.signIns.append($0); return true },
            closeAfterSignIn: { self.closes += 1 }
        )
    }
}

/// Waits for something the store does on its own time. Fails the test instead of hanging.
@MainActor
func eventually(
    _ what: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool
) async {
    for _ in 0..<400 where !condition() {
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    #expect(condition(), what, sourceLocation: sourceLocation)
}

private let connected = WarpStatus(connection: .connected, reason: "NetworkHealthy")
private let disconnected = WarpStatus(connection: .disconnected, reason: "SettingsChanged")

@MainActor
@Suite struct FollowingTheDaemon {
    let fake = FakeCLI()

    private func startedStore() async throws -> WarpStore {
        try fake.replyWithFixtures()
        let store = WarpStore(cli: fake.cli, officialApp: .inert)
        store.start()
        await eventually("the store opens the status stream") { fake.isStreaming }
        return store
    }

    @Test func aStatusLoadsTheDetails() async throws {
        let store = try await startedStore()
        fake.send(connected)
        await eventually("stats arrive") { store.state.stats != nil }
        #expect(store.state.phase == .connected)
        #expect(store.state.organization == "acme")
        #expect(store.state.stats?.colo == "KBP")
        #expect(store.state.vnets?.networks.count == 1)
        store.stop()
    }

    @Test func tunnelStatsAreNotAskedWhileDisconnected() async throws {
        let store = try await startedStore()
        fake.send(disconnected)
        await eventually("policy arrives") { store.state.policy != nil }
        #expect(!fake.calls.contains(["tunnel", "stats"]))
        #expect(store.state.stats == nil)
        store.stop()
    }

    @Test func disconnectingDropsTheStats() async throws {
        let store = try await startedStore()
        fake.send(connected)
        await eventually("stats arrive") { store.state.stats != nil }
        fake.send(disconnected)
        await eventually("stats are dropped") { store.state.stats == nil }
        #expect(store.state.phase == .disconnected)
        store.stop()
    }

    @Test func theStreamEndingMeansTheDaemonIsGone() async throws {
        let store = try await startedStore()
        fake.send(connected)
        await eventually("stats arrive") { store.state.stats != nil }
        fake.endStream()
        await eventually("the daemon is marked gone") { !store.state.daemonAvailable }
        #expect(store.state.phase == .daemonDown)
        #expect(store.state.stats == nil)
        store.stop()
    }

    @Test func aFailedReadKeepsWhatWasKnown() async throws {
        let store = try await startedStore()
        fake.send(connected)
        await eventually("stats arrive") { store.state.stats != nil }
        let before = store.state

        fake.fail("settings list", "boom")
        fake.fail("registration show", "boom")
        fake.fail("tunnel stats", "boom")
        await store.refresh()

        #expect(store.state == before)
        store.stop()
    }
}

@MainActor
@Suite struct Actions {
    let fake = FakeCLI()

    @Test func theSwitchRunsConnectAndDisconnect() async throws {
        let store = WarpStore(cli: fake.cli, officialApp: .inert)
        fake.reply("connect", Data())
        store.setConnected(true)
        await eventually("connect is run") { fake.calls.contains(["connect"]) }
        fake.reply("disconnect", Data())
        store.setConnected(false)
        await eventually("disconnect is run") { fake.calls.contains(["disconnect"]) }
    }

    @Test func modeNetworkAndUnlockPassTheirArguments() async throws {
        let store = WarpStore(cli: fake.cli, officialApp: .inert)
        store.setMode("warp+doh")
        store.setVnet(id: "42")
        store.unlock(code: "123456")
        await eventually("all three are run") { fake.calls.filter { $0.count > 1 && $0[0] != "settings" }.count >= 3 }
        #expect(fake.calls.contains(["mode", "warp+doh"]))
        #expect(fake.calls.contains(["vnet", "42"]))
        #expect(fake.calls.contains(["override", "unlock", "123456"]))
    }

    @Test func aFailedActionIsShownUntilOneSucceeds() async throws {
        let store = WarpStore(cli: fake.cli, officialApp: .inert)
        fake.fail("connect", "Switch is locked")
        store.setConnected(true)
        await eventually("the error is shown") { store.lastError == "Switch is locked" }

        fake.reply("connect", Data())
        store.setConnected(true)
        await eventually("the error is cleared") { store.lastError == nil }
    }

    @Test func anActionRefreshesTheDetails() async throws {
        try fake.replyWithFixtures()
        fake.reply("connect", Data())
        let store = WarpStore(cli: fake.cli, officialApp: .inert)
        store.setConnected(true)
        await eventually("policy is read after the action") { store.state.policy != nil }
    }
}

@MainActor
@Suite struct SigningIn {
    let fake = FakeCLI()
    let spy = OfficialAppSpy()

    private func startedStore(_ state: WarpState) async -> WarpStore {
        let store = WarpStore(cli: fake.cli, officialApp: spy.app, state: state)
        store.start()
        await eventually("the store opens the status stream") { fake.isStreaming }
        return store
    }

    @Test func itOpensTheOrganizationsPageAndClosesTheOfficialAppOnceConnected() async {
        let store = await startedStore(.previewReauth)
        store.signIn()
        #expect(spy.signIns == ["acme"])
        #expect(spy.closes == 0)

        fake.send(connected)
        await eventually("the official app is closed") { spy.closes == 1 }

        fake.send(connected)
        await eventually("the second status is applied") { fake.calls.filter { $0 == ["vnet"] }.count >= 2 }
        #expect(spy.closes == 1, "only the sign-in NativeCow started closes the app")
        store.stop()
    }

    @Test func connectingWithoutASignInLeavesTheOfficialAppAlone() async {
        let store = await startedStore(.previewDisconnected)
        fake.send(connected)
        await eventually("the status is applied") { store.state.phase == .connected }
        #expect(spy.closes == 0)
        store.stop()
    }

    @Test func withoutAKnownOrganizationTheOfficialAppDoesTheSignIn() {
        let store = WarpStore(cli: fake.cli, officialApp: spy.app)
        store.signIn()
        #expect(spy.signIns.isEmpty)
        #expect(spy.opened == 1)
        #expect(store.lastError == nil)
    }

    @Test func aMissingOfficialAppIsReported() {
        spy.installed = false
        let store = WarpStore(cli: fake.cli, officialApp: spy.app)
        store.openOfficialApp()
        #expect(store.lastError == "Cloudflare WARP is not installed")
    }
}
