import Combine
import Foundation
@testable import NativeCowKit
import Testing

/// The daemon going away and coming back, and the store being stopped.
@MainActor
struct LosingTheDaemon {
    let daemon = FakeDaemon()

    @Test
    func theStreamEndingMeansTheDaemonIsGone() async throws {
        let store = try await daemon.followingStore(WarpStore.Timing(firstRetry: .seconds(3600)))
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
        let store = try await daemon.followingStore()
        daemon.policy?.switchLock = lock
        daemon.override = lock == .locked ? .running : Override()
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
    func aReadFromBeforeTheDaemonWentAwayIsNotBelieved() async throws {
        let store = try await daemon.followingStore()
        daemon.report(.connected)
        await eventually("the switch is free") { store.state.toggleEnabled }
        daemon.holdReads()
        let read = Task { await store.refresh() }
        await eventually("a read is under way") { daemon.count(of: .policy) == 2 }

        daemon.policy = nil
        daemon.override = nil
        daemon.endStream()
        await eventually("the stream is opened again") { daemon.streamsOpened == 2 && daemon.isStreaming }
        daemon.report(WarpStatus(connection: .connected, reason: "Back"))
        await eventually("the new stream is followed") { store.state.status?.reason == "Back" }
        daemon.releaseReads()
        await read.value

        #expect(!store.state.toggleEnabled)
    }

    /// Coming back from "Daemon Stopped" the last status known is the one from before the outage.
    @Test
    func aStatusIsPublishedInOneStep() async throws {
        let store = try await daemon.followingStore()
        daemon.report(.connected)
        await eventually("the status is shown") { store.state.phase == .connected }
        daemon.endStream()
        await eventually("the stream is opened again") { daemon.streamsOpened == 2 && daemon.isStreaming }

        var phases: [WarpState.Phase] = []
        let watching = store.$state.sink { phases.append($0.phase) }
        daemon.report(.disconnected)
        await eventually("the new status is shown") { store.state.phase == .disconnected }
        watching.cancel()
        #expect(!phases.contains(.connected))
    }

    /// The round that would have settled the choice is dropped with the daemon.
    @Test
    func aChoiceTheDaemonNeverConfirmedIsGivenUpWhenItGoesAway() async throws {
        let store = try await daemon.followingStore(WarpStore.Timing(firstRetry: .seconds(3600)))
        daemon.report(.connected)
        await eventually("the details are read") { store.state.policy != nil }
        daemon.holdReads()
        store.setMode(.warp)
        await eventually("the command is sent") { daemon.sent == [.setMode(.warp)] }
        #expect(store.state.pendingMode == "warp")

        daemon.endStream()
        await eventually("the daemon is marked gone") { store.state.phase == .daemonDown }
        #expect(store.state.pendingMode == nil)
        daemon.releaseReads()
    }

    @Test
    func anErrorIsGoneOnceTheDaemonIs() async throws {
        let store = try await daemon.followingStore(WarpStore.Timing(firstRetry: .seconds(3600)))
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
    func theStoreComesBackWhenTheDaemonDoes() async throws {
        let store = try await daemon.followingStore()
        daemon.endStream()
        await eventually("the daemon is marked gone") { !store.state.daemonAvailable }
        await eventually("the stream is opened again") { daemon.streamsOpened == 2 && daemon.isStreaming }
        daemon.report(.connected)
        await eventually("the new stream is followed") { store.state.phase == .connected }
    }

    @Test
    func retryReopensTheStreamWithoutWaiting() async throws {
        let store = try await daemon.followingStore(WarpStore.Timing(firstRetry: .seconds(3600)))
        daemon.endStream()
        await eventually("the daemon is marked gone") { !store.state.daemonAvailable }
        store.retry()
        await eventually("the stream is opened again") { daemon.streamsOpened == 2 }
    }

    @Test
    func stoppingClosesTheStream() async throws {
        let store = try await daemon.followingStore()
        store.stop()
        await eventually("the stream is closed") { daemon.streamsClosed == 1 }
    }

    @Test
    func aStoreNobodyHoldsStopsFollowing() async throws {
        var store: WarpStore? = try await daemon.followingStore()
        #expect(store != nil)
        store = nil
        await eventually("the stream is closed") { daemon.streamsClosed == 1 }
    }

    @Test
    func aStoppedStoreAsksTheDaemonNothingMore() async throws {
        let store = try await daemon.followingStore()
        daemon.report(.connected)
        await eventually("stats arrive") { store.state.stats != nil }
        let reads = daemon.reads.count

        store.stop()
        store.retry()
        store.setConnected(false)
        store.setMode(.warp)
        store.setVirtualNetwork(id: "2")
        #expect(store.state.pendingMode == nil, "a choice with no command behind it is not shown")
        #expect(store.state.pendingNetworkID == nil)
        await store.refresh()
        try await Task.sleep(for: .milliseconds(40))

        #expect(daemon.streamsOpened == 1)
        #expect(daemon.received.isEmpty)
        #expect(daemon.reads.count == reads)
    }
}
