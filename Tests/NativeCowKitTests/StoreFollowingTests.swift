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
        let watcher = StateWatcher(store)
        daemon.report(.disconnected)
        daemon.report(WarpStatus(connection: .connected, reason: "Back"))
        await eventually("the tunnel is back") { store.state.status?.reason == "Back" }
        daemon.releaseReads()
        await read.value
        watcher.stop()

        #expect(store.state.stats?.colo == "NEW")
        #expect(!watcher.seen.contains { $0.stats?.colo == "OLD" })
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

    /// The end of an override takes the switch back at once, before the daemon has been asked again.
    @Test
    func anOverrideThatRunsOutLocksTheSwitchAgain() async throws {
        let store = try await daemon.followingStore()
        // Recorded on 2026.8.2115.0: while an override runs, `settings list` says the switch is free.
        daemon.policy?.switchLock = .unlocked
        daemon.override = Override(isSet: true, endsAt: Date(timeIntervalSinceNow: 0.15))
        daemon.report(.connected)
        await eventually("the override frees the switch") { store.state.toggleEnabled }
        // When it ends the lock is back. No status is reported: the store must not wait for one.
        daemon.policy?.switchLock = .locked
        daemon.override = Override()
        let watcher = StateWatcher(store)

        await eventually("the switch is locked again") { store.state.banner == .locked }
        watcher.stop()
        #expect(watcher.seen.allSatisfy { $0.override?.isSet == true || !$0.toggleEnabled })
    }

    /// `override show` counts whole seconds from each read, so one override read twice ends a moment apart.
    @Test
    func readingTheSameOverrideAgainKeepsItsEnd() async throws {
        let store = try await daemon.followingStore()
        daemon.override = .running
        daemon.report(.connected)
        await eventually("the override is shown") { store.state.override == .running }

        daemon.override = Override(isSet: true, endsAt: Override.later.addingTimeInterval(0.6))
        await store.refresh()
        #expect(store.state.override == .running)

        // A new override is a new end.
        let renewed = Override(isSet: true, endsAt: Override.later.addingTimeInterval(60))
        daemon.override = renewed
        await store.refresh()
        #expect(store.state.override == renewed)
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
