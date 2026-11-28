import Foundation
@testable import NativeCowKit
import Testing

@MainActor
struct SigningIn {
    let daemon = FakeDaemon()
    let officialApp = OfficialAppSpy()

    private func followingStore(
        _ state: WarpState, closesOfficialApp: Bool = true, timing: WarpStore.Timing = .instant
    ) async -> WarpStore {
        let store = WarpStore(
            client: daemon.client, officialApp: officialApp.app, closesOfficialApp: { closesOfficialApp },
            timing: timing, state: state
        )
        store.start()
        await eventually("the store opens the status stream") { daemon.isStreaming }
        return store
    }

    /// Waits until the store has acted on a status reported after everything the test cares about.
    private func settle(_ store: WarpStore) async {
        daemon.report(WarpStatus(connection: .connected, reason: "Settled"))
        await eventually("the store has caught up") { store.state.status?.reason == "Settled" }
        try? await Task.sleep(for: .milliseconds(20))
    }

    @Test
    func itOpensTheOrganizationsPageAndClosesTheOfficialAppOnceConnected() async {
        let store = await followingStore(.previewReauth)
        store.signIn()
        #expect(officialApp.signIns == ["acme"])
        #expect(officialApp.quits == 0)

        daemon.report(.connecting)
        daemon.report(.connected)
        await eventually("the official app is closed") { officialApp.quits == 1 }

        await settle(store)
        #expect(officialApp.quits == 1, "one sign-in closes the app once")
    }

    @Test
    func connectingWithoutASignInLeavesTheOfficialAppAlone() async {
        let store = await followingStore(.previewDisconnected)
        await settle(store)
        #expect(officialApp.quits == 0)
    }

    @Test
    func anOfficialAppThatWasAlreadyOpenStaysOpen() async {
        let store = await followingStore(.previewReauth)
        officialApp.running = true
        store.signIn()
        await settle(store)
        #expect(officialApp.quits == 0)
    }

    @Test
    func aConnectionLongAfterTheSignInClosesNothing() async {
        var timing = WarpStore.Timing.instant
        timing.signInWindow = .zero
        let store = await followingStore(.previewReauth, timing: timing)
        store.signIn()
        await settle(store)
        #expect(officialApp.quits == 0)
    }

    @Test
    func theSettingKeepsTheOfficialAppOpen() async {
        let store = await followingStore(.previewReauth, closesOfficialApp: false)
        store.signIn()
        await settle(store)
        #expect(officialApp.quits == 0)
    }

    @Test
    func anOfficialAppOpenedByHandStaysOpen() async {
        let store = await followingStore(.previewReauth)
        store.signIn()
        store.openOfficialApp()
        await settle(store)
        #expect(officialApp.quits == 0)
    }

    /// Which instances to quit is noted when the tunnel comes up, not two seconds later.
    @Test
    func onlyTheInstancesRunningWhenTheTunnelCameUpAreClosed() async {
        var timing = WarpStore.Timing.instant
        timing.closeDelay = .milliseconds(60)
        let store = await followingStore(.previewReauth, timing: timing)
        store.signIn()
        daemon.report(.connected)
        await eventually("the sign-in is over") { store.state.phase == .connected }
        #expect(officialApp.notedInstances == 1)
        #expect(officialApp.quits == 0)
        await eventually("they are closed after the delay") { officialApp.quits == 1 }
    }

    @Test
    func aTunnelThatDropsRightAwayLeavesTheOfficialAppOpen() async throws {
        var timing = WarpStore.Timing.instant
        timing.closeDelay = .milliseconds(60)
        let store = await followingStore(.previewReauth, timing: timing)
        store.signIn()
        daemon.report(.connected)
        daemon.report(.disconnected)
        await eventually("the tunnel is down again") { store.state.status == .disconnected }
        try await Task.sleep(for: .milliseconds(150))
        #expect(officialApp.quits == 0)
    }

    @Test
    func aDaemonThatGoesAwayRightAwayLeavesTheOfficialAppOpen() async throws {
        var timing = WarpStore.Timing.instant
        timing.closeDelay = .milliseconds(60)
        let store = await followingStore(.previewReauth, timing: timing)
        store.signIn()
        daemon.report(.connected)
        await eventually("the sign-in is over") { store.state.phase == .connected }
        daemon.endStream()
        await eventually("the daemon is gone") { store.state.phase == .daemonDown }
        try await Task.sleep(for: .milliseconds(150))
        #expect(officialApp.quits == 0)
    }

    @Test
    func aSignInThatOpensTheBrowserClearsAnEarlierError() async {
        let store = await followingStore(.previewReauth)
        officialApp.installed = false
        store.openOfficialApp()
        #expect(store.lastError != nil)
        #expect(store.signIn())
        #expect(store.lastError == nil)
    }

    @Test
    func aSecondSignInReplacesTheCloseOfTheFirst() async throws {
        var timing = WarpStore.Timing.instant
        timing.closeDelay = .milliseconds(60)
        let store = await followingStore(.previewReauth, timing: timing)
        store.signIn()
        daemon.report(.connected)
        await eventually("the first sign-in is over") { officialApp.notedInstances == 1 }
        store.signIn()
        daemon.report(WarpStatus(connection: .connected, reason: "Again"))
        await eventually("the second sign-in is over") { officialApp.notedInstances == 2 }
        try await Task.sleep(for: .milliseconds(150))
        #expect(officialApp.quits == 1)
    }

    @Test
    func openingTheOfficialAppReportsWhetherItCould() async {
        let store = await followingStore(WarpState())
        officialApp.installed = false
        #expect(!store.openOfficialApp())
        #expect(!store.signIn(), "with no organization the official app is the only way")
        #expect(store.lastError == "Cloudflare WARP is not installed")

        officialApp.installed = true
        #expect(store.openOfficialApp())
        #expect(store.lastError == nil)
    }

    @Test
    func openingTheOfficialAppByHandCallsOffACloseAlreadyOnItsWay() async throws {
        var timing = WarpStore.Timing.instant
        timing.closeDelay = .milliseconds(60)
        let store = await followingStore(.previewReauth, timing: timing)
        store.signIn()
        daemon.report(.connected)
        await eventually("the sign-in is over") { store.state.phase == .connected }
        store.openOfficialApp()
        try await Task.sleep(for: .milliseconds(150))
        #expect(officialApp.quits == 0)
    }

    @Test
    func withoutAKnownOrganizationTheOfficialAppDoesTheSignIn() async {
        let store = await followingStore(WarpState())
        store.signIn()
        #expect(officialApp.signIns.isEmpty)
        #expect(officialApp.opened == 1)
        #expect(store.lastError == nil)
    }

    @Test
    func aMissingOfficialAppIsReported() async {
        officialApp.installed = false
        let store = await followingStore(WarpState())
        store.openOfficialApp()
        #expect(store.lastError == "Cloudflare WARP is not installed")
    }
}
