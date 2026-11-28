import Combine
import Foundation
@testable import NativeCowKit
import Testing

@MainActor
struct FollowingTheDaemon {
    let daemon = FakeDaemon()

    @Test
    func aStatusLoadsTheDetails() async throws {
        let store = try await daemon.followingStore()
        daemon.report(.connected)
        await eventually("stats arrive") { store.state.stats != nil }
        #expect(store.state.phase == .connected)
        #expect(store.state.organization == "acme")
        #expect(store.state.stats?.colo == "KBP")
        #expect(store.state.vnets?.networks.count == 1)
    }

    @Test
    func tunnelStatsAreNotAskedWhileDisconnected() async throws {
        let store = try await daemon.followingStore()
        daemon.report(.disconnected)
        await eventually("policy arrives") { store.state.policy != nil }
        #expect(daemon.count(of: .tunnelStats) == 0)
        #expect(store.state.stats == nil)
    }

    @Test
    func aStatusIsShownWhileTheDetailsAreStillBeingRead() async throws {
        let store = try await daemon.followingStore()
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
        let store = try await daemon.followingStore()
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
        let store = try await daemon.followingStore()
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
        let store = try await daemon.followingStore()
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
        let store = try await daemon.followingStore()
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
        let store = try await daemon.followingStore()
        daemon.report(.disconnected)
        await eventually("the status is shown") { store.state.phase == .disconnected }
        daemon.refusals = [.connect: "Not now"]
        store.setConnected(true)
        await eventually("the error is shown") { store.lastError == "Not now" }

        daemon.report(.connected)
        await eventually("the tunnel came up by itself") { store.state.phase == .connected }
        #expect(store.lastError == nil)
    }

    /// No status says an override has run out, and the daemon is not asked again to find out.
    @Test
    func anOverrideThatRunsOutLocksTheSwitchAgain() async throws {
        let store = try await daemon.followingStore()
        daemon.policy?.switchLock = .locked
        daemon.override = Override(isSet: true, endsAt: Date(timeIntervalSinceNow: 0.15))
        daemon.report(.connected)
        await eventually("the override frees the switch") { store.state.toggleEnabled }
        let reads = daemon.reads.count

        await eventually("the override has run out") { !store.state.toggleEnabled }
        #expect(store.state.banner == .locked)
        #expect(daemon.reads.count == reads)
    }

    @Test
    func requestsDuringAReadShareOneFollowUpRead() async throws {
        let store = try await daemon.followingStore()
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
        let store = try await daemon.followingStore()
        daemon.report(.connected)
        await eventually("stats arrive") { store.state.stats != nil }
        let before = store.state

        daemon.policy = nil
        daemon.registration = nil
        daemon.tunnelStats = nil
        await store.refresh()

        #expect(store.state == before)
    }
}
