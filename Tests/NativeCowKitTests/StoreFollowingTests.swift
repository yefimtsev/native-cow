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
    func aStatusThatArrivesDuringAReadSurvivesIt() async throws {
        let store = try await followingStore()
        daemon.report(.disconnected)
        await eventually("the details are read") { store.state.policy != nil }
        daemon.holdReads()
        let read = Task { await store.refresh() }
        await eventually("another read is under way") { daemon.count(of: .policy) == 2 }
        daemon.report(WarpStatus(connection: .connected, reason: "Up"))
        await eventually("the status is shown") { store.state.phase == .connected }
        daemon.releaseReads()
        await read.value

        #expect(store.state.status?.reason == "Up")
        #expect(store.state.stats != nil, "and the read it asked for has loaded the stats")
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

    /// The daemon may come back with another policy; neither the old lock nor an old override is
    /// proof that the switch is free.
    @Test(arguments: [Policy.SwitchLock.unlocked, .locked])
    func aDaemonThatComesBackHasToSayAgainThatTheSwitchIsFree(_ lock: Policy.SwitchLock) async throws {
        let store = try await followingStore()
        daemon.policy?.switchLock = lock
        daemon.override = Override(isSet: lock == .locked, endsInSecs: 600)
        daemon.report(.connected)
        await eventually("the switch is free") { store.state.toggleEnabled }

        daemon.policy = nil
        daemon.override = nil
        daemon.endStream()
        await eventually("the stream is opened again") { daemon.streamsOpened == 2 && daemon.isStreaming }
        daemon.report(WarpStatus(connection: .connected, reason: "Back"))
        await eventually("the new stream is followed") { store.state.status?.reason == "Back" }
        await store.refresh()

        #expect(!store.state.toggleEnabled)
    }

    @Test
    func anErrorIsGoneOnceTheDaemonIs() async throws {
        let store = try await followingStore(WarpStore.Timing(firstRetry: .seconds(3600)))
        daemon.report(.connected)
        await eventually("the status is shown") { store.state.phase == .connected }
        daemon.refusals = [.disconnect: "Switch is locked"]
        store.setConnected(false)
        await eventually("the error is shown") { store.lastError == "Switch is locked" }

        daemon.endStream()
        await eventually("the daemon is marked gone") { store.state.phase == .daemonDown }
        #expect(store.lastError == nil)
    }

    @Test
    func aStoppedStoreAsksTheDaemonNothingMore() async throws {
        let store = try await followingStore()
        daemon.report(.connected)
        await eventually("stats arrive") { store.state.stats != nil }
        let reads = daemon.reads.count

        store.stop()
        store.retry()
        store.setConnected(false)
        await store.refresh()
        try await Task.sleep(for: .milliseconds(40))

        #expect(daemon.streamsOpened == 1)
        #expect(daemon.received.isEmpty)
        #expect(daemon.reads.count == reads)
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
