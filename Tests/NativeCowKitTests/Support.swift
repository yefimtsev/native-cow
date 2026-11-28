import Foundation
@testable import NativeCowKit
import Observation
import Testing

/// Fixtures were recorded from WARP 2026.8.2115.0 on a `team` account and redacted.
func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

/// Waits for something that happens on its own time. Fails the test instead of hanging.
@MainActor
func eventually(
    _ what: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool
) async {
    for _ in 0 ..< 400 where !condition() {
        try? await Task.sleep(for: .milliseconds(5))
    }
    #expect(condition(), what, sourceLocation: sourceLocation)
}

/// A scripted daemon: a reply per read, a hand-fed status stream, a record of what was asked.
@MainActor
final class FakeDaemon {
    enum Read: Equatable {
        case policy, registration, virtualNetworks, override, tunnelStats
    }

    // A read with no reply fails.
    var policy: Policy?
    var registration: Registration?
    var virtualNetworks: VirtualNetworks?
    var override: Override?
    var tunnelStats: TunnelStats?
    /// Commands the daemon refuses, with what it says.
    var refusals: [WarpClient.Command: String] = [:]
    /// Commands that take a while to run.
    var slow: Set<WarpClient.Command> = []

    private(set) var reads: [Read] = []
    /// Commands in the order they reached the daemon, and in the order it finished them.
    private(set) var received: [WarpClient.Command] = []
    private(set) var sent: [WarpClient.Command] = []
    private(set) var streamsOpened = 0
    private(set) var streamsClosed = 0
    private var stream: AsyncThrowingStream<WarpStatus, Error>.Continuation?
    private var holdingReads = false
    private var heldReads: [CheckedContinuation<Void, Never>] = []

    var isStreaming: Bool {
        stream != nil
    }

    func report(_ status: WarpStatus) {
        stream?.yield(status)
    }

    func endStream() {
        stream?.finish()
        stream = nil
    }

    /// Reads started from now on do not answer until `releaseReads()`.
    func holdReads() {
        holdingReads = true
    }

    func releaseReads() {
        holdingReads = false
        heldReads.forEach { $0.resume() }
        heldReads = []
    }

    func count(of read: Read) -> Int {
        reads.count { $0 == read }
    }

    /// A reply for every read, from the recorded fixtures.
    func answerFromFixtures() throws {
        policy = try WarpParser.policy(fixture("settings-list"))
        registration = try WarpParser.registration(fixture("registration-show"))
        virtualNetworks = try WarpParser.virtualNetworks(fixture("vnet"))
        override = try WarpParser.override(fixture("override-show"))
        tunnelStats = try WarpParser.tunnelStats(fixture("tunnel-stats"))
    }

    var client: WarpClient {
        WarpClient(
            statuses: { [self] in
                let (statuses, continuation) = AsyncThrowingStream<WarpStatus, Error>.makeStream()
                continuation.onTermination = { _ in Task { @MainActor in self.streamsClosed += 1 } }
                Task { @MainActor in
                    self.streamsOpened += 1
                    self.stream = continuation
                }
                return statuses
            },
            tunnelStats: { [self] in try await answer(.tunnelStats, tunnelStats) },
            registration: { [self] in try await answer(.registration, registration) },
            policy: { [self] in try await answer(.policy, policy) },
            virtualNetworks: { [self] in try await answer(.virtualNetworks, virtualNetworks) },
            override: { [self] in try await answer(.override, override) },
            send: { [self] command in try await run(command) }
        )
    }

    /// A held read answers with what was true when it was asked, like a slow warp-cli would.
    private func answer<Value>(_ read: Read, _ reply: Value?) async throws -> Value {
        reads.append(read)
        if holdingReads {
            await withCheckedContinuation { heldReads.append($0) }
        }
        guard let reply else { throw WarpClient.Failure(errorDescription: "no reply scripted") }
        return reply
    }

    private func run(_ command: WarpClient.Command) async throws {
        received.append(command)
        if slow.contains(command) {
            try? await Task.sleep(for: .milliseconds(30))
        }
        sent.append(command)
        if let message = refusals[command] {
            throw WarpClient.Failure(errorDescription: message)
        }
        // A daemon that obeys reports the new setting from then on.
        switch command {
        case let .setMode(mode): policy?.operationMode = mode.rawValue
        case let .setVirtualNetwork(id): virtualNetworks?.activeID = id
        case .connect, .disconnect: break
        }
    }
}

/// Every state the store shows while this is watching, as a view would get it: the store is read
/// again after each change. A wrong state that is put right a moment later is still caught, since
/// putting it right takes a read from the daemon, and this runs first.
@MainActor
final class StateWatcher {
    private(set) var seen: [WarpState]
    private var isWatching = true

    init(_ store: WarpStore) {
        seen = [store.state]
        watch(store)
    }

    func stop() {
        isWatching = false
    }

    private func watch(_ store: WarpStore) {
        withObservationTracking {
            _ = store.state
        } onChange: { [weak self] in
            // Called before the change lands, so the new state is read a step later.
            Task { @MainActor in
                guard let self, self.isWatching else { return }
                self.seen.append(store.state)
                self.watch(store)
            }
        }
    }
}

extension FakeDaemon {
    /// A store that follows this daemon, with every read answered from the fixtures.
    func followingStore(_ timing: WarpStore.Timing = .instant) async throws -> WarpStore {
        try answerFromFixtures()
        let store = WarpStore(client: client, officialApp: .inert, closesOfficialApp: { true }, timing: timing)
        store.start()
        await eventually("the store opens the status stream") { isStreaming }
        return store
    }
}

@MainActor
final class OfficialAppSpy {
    var installed = true
    var running = false
    var opened = 0
    var signIns: [String] = []
    /// How many times the store asked which instances to quit, and how many times it quit them.
    var notedInstances = 0
    var quits = 0

    var app: OfficialApp {
        OfficialApp(
            open: {
                self.opened += 1
                return self.installed
            },
            openSignIn: {
                self.signIns.append($0)
                return true
            },
            isRunning: { self.running },
            quitter: {
                self.notedInstances += 1
                return { self.quits += 1 }
            }
        )
    }
}

extension WarpStore.Timing {
    /// Nothing in a test waits for a real delay.
    static let instant = WarpStore.Timing(
        firstRetry: .milliseconds(1), longestRetry: .milliseconds(1), signInWindow: .seconds(600), closeDelay: .zero
    )
}

extension Override {
    /// A moment far enough away that no test sees it pass.
    static let later = Date(timeIntervalSinceNow: 3600)
    static let running = Override(isSet: true, endsAt: later)
}

extension WarpStatus {
    static let connected = WarpStatus(connection: .connected, reason: "NetworkHealthy")
    static let connecting = WarpStatus(connection: .connecting, reason: "EstablishingConnection")
    static let disconnected = WarpStatus(connection: .disconnected, reason: "SettingsChanged")
}
