import Foundation

/// Owns the state the UI shows and every way of changing it. Follows the daemon's status stream,
/// reads the details on demand, and never polls.
@MainActor
final class WarpStore: ObservableObject {
    /// How long the store waits. Values, so tests do not wait at all.
    struct Timing: Sendable {
        /// The stream is reopened after this long, then twice as long each time, up to `longestRetry`.
        var firstRetry: Duration = .seconds(1)
        var longestRetry: Duration = .seconds(30)
        /// A connection later than this after `Sign In…` is not credited to that sign-in.
        var signInWindow: Duration = .seconds(600)
        /// The handshake gets a moment before the app that delivered the token is closed.
        var closeDelay: Duration = .seconds(2)
    }

    @Published private(set) var state: WarpState
    /// Why the last action failed. Cleared by the next action that succeeds and when the tunnel moves
    /// to another phase: an error describes the situation it happened in.
    @Published private(set) var lastError: String?

    private let client: WarpClient
    private let officialApp: OfficialApp
    private let closesOfficialApp: @MainActor () -> Bool
    private let timing: Timing

    private var streamTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var refreshRequestedAgain = false
    private var commandTask: Task<Void, Never>?
    private var pendingCommands: [WarpClient.Command] = []
    private var closeTask: Task<Void, Never>?
    private var signInAttempt: SignInAttempt?
    /// How many times the tunnel has gone down. Stats belong to the connection they were read on.
    private var connectionsLost = 0

    /// A sign-in NativeCow started and has not seen finish.
    private struct SignInAttempt {
        var expires: ContinuousClock.Instant
        /// An official app the user already had open is theirs, not part of the sign-in.
        var officialAppWasRunning: Bool
    }

    init(
        client: WarpClient,
        officialApp: OfficialApp,
        closesOfficialApp: @escaping @MainActor () -> Bool,
        timing: Timing = Timing(),
        state: WarpState = WarpState()
    ) {
        self.client = client
        self.officialApp = officialApp
        self.closesOfficialApp = closesOfficialApp
        self.timing = timing
        self.state = state
    }

    /// A fixed state for previews and renders: nothing is spawned and every action fails quietly.
    convenience init(preview state: WarpState) {
        self.init(client: .inert, officialApp: .inert, closesOfficialApp: { false }, state: state)
    }

    deinit {
        streamTask?.cancel()
        refreshTask?.cancel()
        commandTask?.cancel()
        closeTask?.cancel()
    }

    // MARK: Following the daemon

    /// Follows the status stream until `stop()`, reopening it with a growing delay when it ends.
    func start() {
        streamTask?.cancel()
        streamTask = Task { [weak self, client, timing] in
            var delay = timing.firstRetry
            while !Task.isCancelled {
                do {
                    for try await status in client.statuses() {
                        delay = timing.firstRetry
                        self?.apply(status)
                    }
                } catch {}
                if Task.isCancelled || self == nil {
                    return
                }
                // The stream ended: warp-cli exited or never started, so the daemon (or the binary) is gone.
                self?.state.daemonAvailable = false
                self?.dropStats()
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, timing.longestRetry)
            }
        }
    }

    /// Ends everything in flight: the stream, the reads and the running command, whose warp-cli are
    /// terminated, and the commands still waiting, which are never sent.
    func stop() {
        streamTask?.cancel()
        streamTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        refreshRequestedAgain = false
        commandTask?.cancel()
        commandTask = nil
        pendingCommands.removeAll()
        closeTask?.cancel()
        closeTask = nil
    }

    /// Reads the details and returns once the state is up to date with them.
    func refresh() async {
        requestRefresh()
        await refreshTask?.value
    }

    /// One read at a time. Requests that arrive during a read share a single follow-up read, so the
    /// last word always comes from a read that started after the last request.
    private func requestRefresh() {
        guard refreshTask == nil else {
            refreshRequestedAgain = true
            return
        }
        refreshTask = Task { [weak self] in
            repeat {
                self?.refreshRequestedAgain = false
                await self?.readDetails()
                // A stopped store has already given the slot away; it is not this task's to clear.
                if Task.isCancelled {
                    return
                }
            } while self?.refreshRequestedAgain == true
            self?.refreshTask = nil
        }
    }

    /// Each read is independent: a failed one keeps its previous value.
    private func readDetails() async {
        let connection = connectionsLost
        async let policy = try? client.policy()
        async let registration = try? client.registration()
        async let vnets = try? client.virtualNetworks()
        async let override = try? client.override()
        // `tunnel stats` fails while disconnected, so it is not asked then.
        async let stats = isTunnelUp ? try? client.tunnelStats() : nil

        if let policy = await policy {
            state.policy = policy
        }
        if let registration = await registration {
            state.registration = registration
        }
        if let vnets = await vnets {
            state.vnets = vnets
        }
        if let override = await override {
            state.override = override
        }
        // The status stream is not held up by this read: if the tunnel dropped meanwhile, even to come
        // straight back, these are the numbers of a connection that is gone.
        if let stats = await stats, connection == connectionsLost {
            state.stats = stats
        }
    }

    private var isTunnelUp: Bool {
        state.daemonAvailable && state.status?.connection == .connected
    }

    private func apply(_ status: WarpStatus) {
        let phase = state.phase
        state.daemonAvailable = true
        state.status = status
        if isTunnelUp {
            finishSignIn()
        } else {
            dropStats()
        }
        if state.phase != phase {
            lastError = nil
        }
        requestRefresh()
    }

    /// Stale numbers must not outlive the connection, nor arrive after it.
    private func dropStats() {
        state.stats = nil
        connectionsLost += 1
    }

    // MARK: Actions

    func setConnected(_ on: Bool) {
        perform(on ? .connect : .disconnect)
    }

    /// A choice is shown at once and is what the next choice is compared with, so going there and
    /// back sends both commands. The read after each command has the last word.
    func setMode(_ mode: OperationMode) {
        guard mode.rawValue != state.policy?.operationMode else { return }
        state.policy?.operationMode = mode.rawValue
        perform(.setMode(mode))
    }

    func setVirtualNetwork(id: String) {
        guard id != state.vnets?.activeID else { return }
        state.vnets?.activeID = id
        perform(.setVirtualNetwork(id: id))
    }

    func retry() {
        start()
    }

    /// Commands run one at a time, in the order they were asked for: a quick flip of the switch must
    /// end where the user left it.
    private func perform(_ command: WarpClient.Command) {
        pendingCommands.append(command)
        guard commandTask == nil else { return }
        commandTask = Task { [weak self, client] in
            while let command = self?.nextCommand() {
                let failure: String?
                do {
                    try await client.send(command)
                    failure = nil
                } catch {
                    failure = error.localizedDescription
                }
                // A stopped store has nothing to report to and nothing more to send.
                if Task.isCancelled {
                    return
                }
                self?.lastError = failure
                self?.requestRefresh()
            }
            self?.commandTask = nil
        }
    }

    private func nextCommand() -> WarpClient.Command? {
        pendingCommands.isEmpty ? nil : pendingCommands.removeFirst()
    }

    // MARK: Signing in

    /// docs/ui.md §5: sign in through the browser. Without a known organization there is no page to
    /// open, so the official app does the whole flow.
    func signIn() {
        let wasRunning = officialApp.isRunning()
        guard let organization = state.organization, officialApp.openSignIn(organization) else {
            openOfficialApp()
            return
        }
        signInAttempt = SignInAttempt(
            expires: .now + timing.signInWindow, officialAppWasRunning: wasRunning
        )
    }

    func openOfficialApp() {
        // Opened by hand, it is the user's to close, even if a close was already on its way.
        signInAttempt = nil
        closeTask?.cancel()
        closeTask = nil
        if !officialApp.open() {
            lastError = "Cloudflare WARP is not installed"
        }
    }

    /// The tunnel is up. If that is the end of a sign-in NativeCow started, the official app it woke
    /// has done its job.
    private func finishSignIn() {
        guard let attempt = signInAttempt else { return }
        signInAttempt = nil
        guard attempt.expires > .now, !attempt.officialAppWasRunning, closesOfficialApp() else { return }
        closeTask?.cancel()
        closeTask = Task { [officialApp, timing] in
            try? await Task.sleep(for: timing.closeDelay)
            if !Task.isCancelled {
                officialApp.quit()
            }
        }
    }
}
