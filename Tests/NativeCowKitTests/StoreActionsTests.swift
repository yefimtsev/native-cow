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
        #expect(store.state.policy?.operationMode == "warp", "the choice is shown at once")
        store.setMode(.tunnelOnly)
        await eventually("both are sent") { daemon.sent.count == 2 }
        #expect(daemon.sent == [.setMode(.warp), .setMode(.tunnelOnly)])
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

        daemon.policy?.operationMode = "warp"
        var shown: [String?] = []
        let watching = store.$state.sink { shown.append($0.policy?.operationMode) }
        daemon.releaseReads()
        await read.value
        watching.cancel()
        #expect(!shown.contains("tunnel_only"))
    }

    /// A read that started before the choice still describes the old mode.
    @Test
    func aReadAlreadyUnderWayCannotUndoAChoice() async {
        let store = store(.previewAllControls)
        daemon.policy = WarpState.previewAllControls.policy
        daemon.slow = [.setMode(.warp)]
        daemon.holdReads()
        let read = Task { await store.refresh() }
        await eventually("a read is under way") { daemon.count(of: .policy) == 1 }

        store.setMode(.warp)
        daemon.policy?.operationMode = "warp"
        var shown: [String?] = []
        let watching = store.$state.sink { shown.append($0.policy?.operationMode) }
        daemon.releaseReads()
        await read.value
        watching.cancel()
        #expect(!shown.contains("tunnel_only"))

        store.setMode(.tunnelOnly)
        await eventually("the way back is sent too") { daemon.sent == [.setMode(.warp), .setMode(.tunnelOnly)] }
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
