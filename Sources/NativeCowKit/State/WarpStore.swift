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
    /// Why the last action failed. Cleared by the next action that succeeds and whenever the phase
    /// changes: an error describes the situation it happened in.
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
    private var isStopped = false
    /// Moves on whenever something happens that a read already under way cannot have seen: the
    /// tunnel drops, the daemon goes away, a command is asked for, a command finishes.
    private var revision = 0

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
        guard !isStopped else { return }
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
                self?.daemonLost()
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, timing.longestRetry)
            }
        }
    }

    /// Final, for when the app quits. Ends the stream, the reads and the running command, whose
    /// warp-cli are terminated, and drops the commands still waiting. A stopped store asks the daemon
    /// nothing more: `start()`, `refresh()` and every action do nothing after this.
    func stop() {
        isStopped = true
        for task in [streamTask, refreshTask, commandTask, closeTask] {
            task?.cancel()
        }
        pendingCommands.removeAll()
    }

    /// Reads the details and returns once the state is up to date with them.
    func refresh() async {
        requestRefresh()
        await refreshTask?.value
    }

    /// One read at a time. Requests that arrive during a read share a single follow-up read, so the
    /// last word always comes from a read that started after the last request.
    private func requestRefresh() {
        guard !isStopped else { return }
        guard refreshTask == nil else {
            refreshRequestedAgain = true
            return
        }
        refreshTask = Task { [weak self] in
            repeat {
                self?.refreshRequestedAgain = false
                await self?.readDetails()
            } while !Task.isCancelled && self?.refreshRequestedAgain == true
            self?.refreshTask = nil
        }
    }

    /// A round of reads describes the daemon at one moment. If the tunnel dropped or a command was
    /// asked for or finished while it ran, that moment has passed: the answers are dropped whole, and
    /// whatever outdated them has asked for the next round. So a late answer can neither bring back
    /// the numbers of a lost connection nor undo a choice the user has just made.
    private func readDetails() async {
        let revision = revision
        async let policy = try? client.policy()
        async let registration = try? client.registration()
        async let vnets = try? client.virtualNetworks()
        async let override = try? client.override()
        // `tunnel stats` fails while disconnected, so it is not asked then.
        async let stats = isTunnelUp ? try? client.tunnelStats() : nil

        let newPolicy = await policy
        let newRegistration = await registration
        let newVnets = await vnets
        let newOverride = await override
        let newStats = await stats
        guard revision == self.revision, !Task.isCancelled else { return }

        // Each read is independent: a failed one keeps its previous value. Built on the state as it
        // is now, which a status may have changed while the reads ran, and published once.
        var next = state
        next.policy = newPolicy ?? next.policy
        next.registration = newRegistration ?? next.registration
        next.vnets = newVnets ?? next.vnets
        next.override = newOverride ?? next.override
        next.stats = newStats ?? next.stats
        if next != state {
            state = next
        }
    }

    private var isTunnelUp: Bool {
        state.daemonAvailable && state.status?.connection == .connected
    }

    private func apply(_ status: WarpStatus) {
        changingPhase {
            state.daemonAvailable = true
            state.status = status
        }
        if isTunnelUp {
            finishSignIn()
        } else {
            tunnelLost()
            // The handshake did not hold; the app that carries the token may be needed again.
            closeTask?.cancel()
        }
        requestRefresh()
    }

    /// The stream ended: warp-cli exited or never started, so the daemon (or the binary) is gone.
    private func daemonLost() {
        changingPhase {
            state.daemonAvailable = false
            // What it allowed is not known to still hold when it comes back.
            state.policy?.switchLock = .unknown
            state.override = nil
        }
        tunnelLost()
    }

    /// Stale numbers must not outlive the connection, nor arrive after it.
    private func tunnelLost() {
        state.stats = nil
        revision += 1
    }

    private func changingPhase(_ change: () -> Void) {
        let phase = state.phase
        change()
        if state.phase != phase {
            lastError = nil
        }
    }

    // MARK: Actions

    func setConnected(_ on: Bool) {
        perform(on ? .connect : .disconnect)
    }

    /// A choice is shown at once and is what the next choice is compared with, so going there and
    /// back sends both commands. The read after the command has the last word.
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
        guard !isStopped else { return }
        pendingCommands.append(command)
        revision += 1
        guard commandTask == nil else { return }
        commandTask = Task { [weak self, client] in
            while !Task.isCancelled, let command = self?.nextCommand() {
                let failure: String?
                do {
                    try await client.send(command)
                    failure = nil
                } catch {
                    failure = error.localizedDescription
                }
                // A stopped store has nothing to report to.
                if Task.isCancelled {
                    return
                }
                self?.finished(failure: failure)
            }
            self?.commandTask = nil
        }
    }

    private func nextCommand() -> WarpClient.Command? {
        pendingCommands.isEmpty ? nil : pendingCommands.removeFirst()
    }

    private func finished(failure: String?) {
        lastError = failure
        revision += 1
        requestRefresh()
    }

    // MARK: Signing in

    /// docs/ui.md §5: sign in through the browser. Without a known organization there is no page to
    /// open, so the official app does the whole flow. False when neither could be opened.
    @discardableResult
    func signIn() -> Bool {
        let wasRunning = officialApp.isRunning()
        guard let organization = state.organization, officialApp.openSignIn(organization) else {
            return openOfficialApp()
        }
        signInAttempt = SignInAttempt(
            expires: .now + timing.signInWindow, officialAppWasRunning: wasRunning
        )
        return true
    }

    /// False when the official app is not installed; `lastError` says so.
    @discardableResult
    func openOfficialApp() -> Bool {
        // Opened by hand, it is the user's to close, even if a close was already on its way.
        signInAttempt = nil
        closeTask?.cancel()
        let opened = officialApp.open()
        lastError = opened ? nil : "Cloudflare WARP is not installed"
        return opened
    }

    /// The tunnel is up. If that is the end of a sign-in NativeCow started, the official app it woke
    /// has done its job.
    private func finishSignIn() {
        guard let attempt = signInAttempt else { return }
        signInAttempt = nil
        guard attempt.expires > .now, !attempt.officialAppWasRunning, closesOfficialApp() else { return }
        closeTask?.cancel()
        // Which instances to close is settled now: one launched during the delay is not this sign-in's.
        let quit = officialApp.quitter()
        closeTask = Task { [timing] in
            try? await Task.sleep(for: timing.closeDelay)
            if !Task.isCancelled {
                quit()
            }
        }
    }
}
