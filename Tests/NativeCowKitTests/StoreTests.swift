import Combine
import Foundation
@testable import NativeCowKit
import Testing

@MainActor
struct FollowingTheDaemon {
    let daemon = FakeDaemon()

    private func followingStore(_ timing: WarpStore.Timing = .instant) async throws -> WarpStore {
        try daemon.answerFromFixtures()
        let store = WarpStore(client: daemon.client, officialApp: .inert, closesOfficialApp: { true }, timing: timing)
        store.start()
        await eventually("the store opens the status stream") { daemon.isStreaming }
        return store
    }

    @Test
    func aStatusLoadsTheDetails() async throws {
        let store = try await followingStore()
        daemon.report(.connected)
        await eventually("stats arrive") { store.state.stats != nil }
        #expect(store.state.phase == .connected)
        #expect(store.state.organization == "acme")
        #expect(store.state.stats?.colo == "KBP")
        #expect(store.state.vnets?.networks.count == 1)
    }

    @Test
    func tunnelStatsAreNotAskedWhileDisconnected() async throws {
        let store = try await followingStore()
        daemon.report(.disconnected)
        await eventually("policy arrives") { store.state.policy != nil }
        #expect(daemon.count(of: .tunnelStats) == 0)
        #expect(store.state.stats == nil)
    }

    @Test
    func aStatusIsShownWhileTheDetailsAreStillBeingRead() async throws {
        let store = try await followingStore()
        daemon.holdReads()
        daemon.report(.connected)
        await eventually("the first status is shown") { store.state.phase == .connected }
        daemon.report(.disconnected)
        await eventually("the next status is shown too") { store.state.phase == .disconnected }
        #expect(store.state.policy == nil, "no read has answered yet")
        daemon.releaseReads()
    }

    @Test
    func disconnectingDropsTheStatsAtOnce() async throws {
        let store = try await followingStore()
        daemon.report(.connected)
        await eventually("stats arrive") { store.state.stats != nil }
        daemon.holdReads()
        daemon.report(.disconnected)
        await eventually("the status is shown") { store.state.phase == .disconnected }
        #expect(store.state.stats == nil)
        daemon.releaseReads()
    }

    @Test
    func statsReadBeforeADisconnectAreNotShownAfterIt() async throws {
        let store = try await followingStore()
        daemon.report(.connected)
        await eventually("stats arrive") { store.state.stats != nil }

        daemon.holdReads()
        let read = Task { await store.refresh() }
        await eventually("a second read of the stats is under way") { daemon.count(of: .tunnelStats) == 2 }
        daemon.report(.disconnected)
        await eventually("the status is shown") { store.state.phase == .disconnected }
        daemon.releaseReads()
        await read.value

        #expect(store.state.stats == nil)
    }

    @Test
    func statsOfAnEarlierConnectionAreNeverShown() async throws {
        let store = try await followingStore()
        daemon.report(.connected)
        await eventually("stats arrive") { store.state.stats != nil }

        daemon.tunnelStats = TunnelStats(colo: "OLD")
        daemon.holdReads()
        let read = Task { await store.refresh() }
        await eventually("a read of the old tunnel's stats is under way") { daemon.count(of: .tunnelStats) == 2 }
        daemon.tunnelStats = TunnelStats(colo: "NEW")
        var shown: [String?] = []
        let watching = store.$state.sink { shown.append($0.stats?.colo) }
        daemon.report(.disconnected)
        daemon.report(WarpStatus(connection: .connected, reason: "Back"))
        await eventually("the tunnel is back") { store.state.status?.reason == "Back" }
        daemon.releaseReads()
        await read.value
        watching.cancel()

        #expect(store.state.stats?.colo == "NEW")
        #expect(!shown.contains("OLD"))
    }

    @Test
    func anErrorDoesNotOutliveThePhaseItHappenedIn() async throws {
        let store = try await followingStore()
        daemon.report(.disconnected)
        await eventually("the status is shown") { store.state.phase == .disconnected }
        daemon.refusals = [.connect: "Not now"]
        store.setConnected(true)
        await eventually("the error is shown") { store.lastError == "Not now" }

        daemon.report(.connected)
        await eventually("the tunnel came up by itself") { store.state.phase == .connected }
        #expect(store.lastError == nil)
    }

    @Test
    func requestsDuringAReadShareOneFollowUpRead() async throws {
        let store = try await followingStore()
        daemon.holdReads()
        daemon.report(.connecting)
        await eventually("the first read is under way") { daemon.count(of: .policy) == 1 }
        daemon.report(.connecting)
        daemon.report(.connecting)
        daemon.report(.connected)
        await eventually("every status is shown") { store.state.phase == .connected }
        daemon.releaseReads()

        await eventually("the follow-up read loads the stats") { store.state.stats != nil }
        try await Task.sleep(for: .milliseconds(30))
        #expect(daemon.count(of: .policy) == 2)
    }

    @Test
    func aFailedReadKeepsWhatWasKnown() async throws {
        let store = try await followingStore()
        daemon.report(.connected)
        await eventually("stats arrive") { store.state.stats != nil }
        let before = store.state

        daemon.policy = nil
        daemon.registration = nil
        daemon.tunnelStats = nil
        await store.refresh()

        #expect(store.state == before)
    }

    @Test
    func theStreamEndingMeansTheDaemonIsGone() async throws {
        let store = try await followingStore(WarpStore.Timing(firstRetry: .seconds(3600)))
        daemon.report(.connected)
        await eventually("stats arrive") { store.state.stats != nil }
        daemon.endStream()
        await eventually("the daemon is marked gone") { !store.state.daemonAvailable }
        #expect(store.state.phase == .daemonDown)
        #expect(store.state.stats == nil)
    }

    @Test
    func theStoreComesBackWhenTheDaemonDoes() async throws {
        let store = try await followingStore()
        daemon.endStream()
        await eventually("the daemon is marked gone") { !store.state.daemonAvailable }
        await eventually("the stream is opened again") { daemon.streamsOpened == 2 && daemon.isStreaming }
        daemon.report(.connected)
        await eventually("the new stream is followed") { store.state.phase == .connected }
    }

    @Test
    func retryReopensTheStreamWithoutWaiting() async throws {
        let store = try await followingStore(WarpStore.Timing(firstRetry: .seconds(3600)))
        daemon.endStream()
        await eventually("the daemon is marked gone") { !store.state.daemonAvailable }
        store.retry()
        await eventually("the stream is opened again") { daemon.streamsOpened == 2 }
    }

    @Test
    func stoppingClosesTheStream() async throws {
        let store = try await followingStore()
        store.stop()
        await eventually("the stream is closed") { daemon.streamsClosed == 1 }
    }

    @Test
    func aStoreNobodyHoldsStopsFollowing() async throws {
        var store: WarpStore? = try await followingStore()
        #expect(store != nil)
        store = nil
        await eventually("the stream is closed") { daemon.streamsClosed == 1 }
    }
}

@MainActor
struct Actions {
    let daemon = FakeDaemon()

    private func store(_ state: WarpState = WarpState()) -> WarpStore {
        WarpStore(client: daemon.client, officialApp: .inert, closesOfficialApp: { true }, timing: .instant, state: state)
    }

    @Test
    func theSwitchConnectsAndDisconnects() async {
        let store = store()
        store.setConnected(true)
        await eventually("connect is sent") { daemon.sent == [.connect] }
        store.setConnected(false)
        await eventually("disconnect is sent") { daemon.sent == [.connect, .disconnect] }
    }

    @Test
    func commandsRunInTheOrderTheyWereAsked() async {
        let store = store()
        daemon.slow = [.connect]
        store.setConnected(true)
        store.setConnected(false)
        await eventually("both are sent") { daemon.sent.count == 2 }
        #expect(daemon.sent == [.connect, .disconnect])
    }

    @Test
    func aNewModeOrNetworkIsSent() async {
        let store = store(.previewAllControls)
        store.setMode(.warpDoh)
        store.setVirtualNetwork(id: "2")
        await eventually("both are sent") { daemon.sent.count == 2 }
        #expect(daemon.sent == [.setMode(.warpDoh), .setVirtualNetwork(id: "2")])
    }

    @Test
    func goingToAnotherModeAndBackSendsBoth() async {
        let store = store(.previewAllControls)
        store.setMode(.warp)
        #expect(store.state.policy?.operationMode == "warp", "the choice is shown at once")
        store.setMode(.tunnelOnly)
        await eventually("both are sent") { daemon.sent.count == 2 }
        #expect(daemon.sent == [.setMode(.warp), .setMode(.tunnelOnly)])
    }

    @Test
    func stoppingSendsNothingThatWasStillWaiting() async throws {
        let store = store(.previewAllControls)
        daemon.slow = [.connect]
        store.setConnected(true)
        store.setMode(.warp)
        await eventually("the first command is running") { daemon.received == [.connect] }
        store.stop()
        try await Task.sleep(for: .milliseconds(80))
        #expect(daemon.received == [.connect])
    }

    @Test
    func choosingWhatIsAlreadySetSendsNothing() async {
        let store = store(.previewAllControls)
        store.setMode(.tunnelOnly)
        store.setVirtualNetwork(id: "1")
        store.setConnected(true)
        await eventually("the last command is sent") { daemon.sent.contains(.connect) }
        #expect(daemon.sent == [.connect])
    }

    @Test
    func aFailedActionIsShownUntilOneSucceeds() async {
        let store = store()
        daemon.refusals = [.connect: "Switch is locked"]
        store.setConnected(true)
        await eventually("the error is shown") { store.lastError == "Switch is locked" }

        daemon.refusals = [:]
        store.setConnected(true)
        await eventually("the error is cleared") { store.lastError == nil }
    }

    @Test
    func anActionRefreshesTheDetails() async throws {
        try daemon.answerFromFixtures()
        let store = store()
        store.setConnected(true)
        await eventually("policy is read after the action") { store.state.policy != nil }
    }
}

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
