import Combine
import Foundation
@testable import NativeCowKit
import Testing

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
        #expect(store.state.selectedMode == "warp", "the choice is shown at once")
        #expect(store.state.policy?.operationMode == "tunnel_only", "and is not passed off as the daemon's word")
        store.setMode(.tunnelOnly)
        await eventually("both are sent") { daemon.sent.count == 2 }
        #expect(daemon.sent == [.setMode(.warp), .setMode(.tunnelOnly)])
    }

    /// Everything the mode picker shows from now on.
    private func modesShown(by store: WarpStore, during work: () async -> Void) async -> Set<String?> {
        var shown: Set<String?> = []
        let watching = store.$state.sink { shown.insert($0.selectedMode) }
        await work()
        watching.cancel()
        return shown
    }

    /// The popover opening, or a status, asks the daemon while it has not obeyed yet.
    @Test
    func aReadDuringACommandCannotContradictTheChoice() async {
        let store = store(.previewAllControls)
        daemon.policy = WarpState.previewAllControls.policy
        daemon.slow = [.setMode(.warp)]
        store.setMode(.warp)
        await eventually("the command is running") { daemon.received == [.setMode(.warp)] }

        let shown = await modesShown(by: store) {
            await store.refresh()
            await eventually("the daemon has confirmed it") { store.state.policy?.operationMode == "warp" }
        }
        #expect(shown == ["warp"])
        #expect(store.state.pendingMode == nil)
    }

    /// A read that started while the command was running may have asked before the daemon obeyed.
    @Test
    func aReadThatOverlapsACommandIsNotBelieved() async {
        let store = store(.previewAllControls)
        daemon.policy = WarpState.previewAllControls.policy
        daemon.slow = [.setMode(.warp)]
        store.setMode(.warp)
        await eventually("the command is running") { daemon.received == [.setMode(.warp)] }
        daemon.holdReads()
        let read = Task { await store.refresh() }
        await eventually("a read is under way") { daemon.count(of: .policy) == 1 }
        await eventually("the command has finished") { daemon.sent == [.setMode(.warp)] }

        let shown = await modesShown(by: store) {
            daemon.releaseReads()
            await read.value
        }
        #expect(shown == ["warp"])
    }

    @Test
    func theLastOfSeveralChoicesStaysOnScreenUntilTheQueueIsDone() async {
        let store = store(.previewAllControls)
        daemon.policy = WarpState.previewAllControls.policy
        daemon.slow = [.setMode(.doh)]
        store.setMode(.warp)
        store.setMode(.doh)

        let shown = await modesShown(by: store) {
            await eventually("the daemon has confirmed the last one") { store.state.policy?.operationMode == "doh" }
        }
        #expect(shown == ["doh"])
        #expect(daemon.count(of: .policy) == 1, "one round of reads for the whole queue")
    }

    /// The network picker goes the same way as the mode picker: shown at once, confirmed by a read.
    @Test
    func aNetworkChoiceIsShownAtOnceAndThenConfirmed() async {
        let store = store(.previewAllControls)
        daemon.virtualNetworks = WarpState.previewAllControls.vnets
        daemon.slow = [.setVirtualNetwork(id: "2")]
        store.setVirtualNetwork(id: "2")
        #expect(store.state.selectedNetworkID == "2")
        #expect(store.state.vnets?.activeID == "1", "and is not passed off as the daemon's word")

        await eventually("the daemon has confirmed it") { store.state.vnets?.activeID == "2" }
        #expect(store.state.pendingNetworkID == nil)
        store.setVirtualNetwork(id: "1")
        await eventually("the way back is sent too") { daemon.sent.count == 2 }
    }

    /// Even when nothing can be read afterwards, a refused choice does not stay on screen as if it held.
    @Test
    func aRefusedChoiceGoesBackToWhatTheDaemonLastSaid() async {
        let store = store(.previewAllControls)
        daemon.refusals = [.setMode(.warp): "Not allowed"]
        store.setMode(.warp)
        await eventually("the refusal is shown") { store.lastError == "Not allowed" }
        await eventually("the choice is given up") { store.state.pendingMode == nil }
        #expect(store.state.selectedMode == "tunnel_only")

        store.setMode(.warp)
        await eventually("and can be tried again") { daemon.received.count == 2 }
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
