import Foundation
import Observation

/// Owns the state the UI shows and every way of changing it. Follows the daemon's status stream,
/// reads the details on demand, and never polls.
@MainActor
@Observable
final class WarpStore {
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

    private(set) var state: WarpState
    /// Why the last action failed. Cleared by the next action that succeeds and whenever the phase
    /// changes: an error describes the situation it happened in.
    private(set) var lastError: String?

    private let client: WarpClient
    private let officialApp: OfficialApp
    private let closesOfficialApp: @MainActor () -> Bool
    private let timing: Timing

    // The store's own bookkeeping: nothing on screen depends on it, so it is not observed.
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshRequestedAgain = false
    @ObservationIgnored private var commandTask: Task<Void, Never>?
    @ObservationIgnored private var pendingCommands: [WarpClient.Command] = []
    @ObservationIgnored private var closeTask: Task<Void, Never>?
    @ObservationIgnored private var overrideTask: Task<Void, Never>?
    @ObservationIgnored private var signInAttempt: SignInAttempt?
    @ObservationIgnored private var isStopped = false
    /// Moves on whenever something happens that a round of reads already under way cannot have
    /// seen: the tunnel is not up, the daemon goes away, a command finishes.
    @ObservationIgnored private var revision = 0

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
        overrideTask?.cancel()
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
        for task in [streamTask, refreshTask, commandTask, closeTask, overrideTask] {
            task?.cancel()
        }
        pendingCommands.removeAll()
    }

    /// Asks for a round of reads and returns when no read is running any more. A round that
    /// something overtook changes nothing; see `readDetails`.
    func refresh() async {
        requestRefresh()
        await refreshTask?.value
    }

    /// One round at a time. Requests that arrive during a round share a single follow-up round, so
    /// the last word always comes from one that started after the last request.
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

    /// A round of reads describes the daemon at one moment, and is believed only if nothing has
    /// happened since that it cannot have seen. It is dropped whole when, while it ran, the tunnel
    /// stopped being up, the daemon went away or a command finished, and when a command is still
    /// running or waiting as it returns. Another round always follows: every status asks for one,
    /// and so does the command queue when it empties. So a late answer can neither bring back the
    /// numbers of a lost connection nor contradict a choice that is still on its way.
    private func readDetails() async {
        let revision = revision
        async let policy = try? client.policy()
        async let registration = try? client.registration()
        async let vnets = try? client.virtualNetworks()
        async let override = try? client.override()
        // `tunnel stats` fails while disconnected, so it is not asked then.
        async let stats = state.phase == .connected ? try? client.tunnelStats() : nil

        let newPolicy = await policy
        let newRegistration = await registration
        let newVnets = await vnets
        let newOverride = await override
        let newStats = await stats
        guard revision == self.revision, commandTask == nil, !Task.isCancelled else { return }

        update {
            // Each read is independent: a failed one keeps its previous value.
            $0.policy = newPolicy ?? $0.policy
            $0.registration = newRegistration ?? $0.registration
            $0.vnets = newVnets ?? $0.vnets
            $0.override = newOverride?.replacing($0.override) ?? $0.override
            $0.stats = newStats ?? $0.stats
            // This round started after the last command finished, so what it says about the mode
            // and the network is the outcome of the user's choice, even if that is "refused".
            $0.pendingMode = nil
            $0.pendingNetworkID = nil
        }
    }

    private func apply(_ status: WarpStatus) {
        update {
            $0.daemonAvailable = true
            $0.status = status
            if $0.phase != .connected {
                $0.stats = nil
            }
        }
        if state.phase == .connected {
            finishSignIn()
        } else {
            tunnelLost()
        }
        requestRefresh()
    }

    /// The stream ended: warp-cli exited or never started, so the daemon (or the binary) is gone.
    private func daemonLost() {
        update {
            $0.daemonAvailable = false
            $0.stats = nil
            // What it allowed is not known to still hold when it comes back.
            $0.policy?.switchLock = .unknown
            $0.override = nil
            // Nor is a choice it never confirmed: the round that would have settled it is dropped.
            $0.pendingMode = nil
            $0.pendingNetworkID = nil
        }
        tunnelLost()
    }

    /// The tunnel is not up, whether it just dropped or still is not: nothing read from it or
    /// scheduled for it stands. Not up for one status after another counts each time, which only
    /// costs a round that was already under way.
    private func tunnelLost() {
        revision += 1
        // The handshake did not hold; the app that carries the token may be needed again.
        closeTask?.cancel()
    }

    /// Every change to the state goes through here. An equal state is not assigned, because every
    /// assignment redraws whoever reads it, and an error does not outlive the phase it happened in.
    private func update(_ change: (inout WarpState) -> Void) {
        var next = state
        change(&next)
        if next.phase != state.phase {
            lastError = nil
        }
        if next.override != state.override {
            expectEnd(of: next.override)
        }
        if next != state {
            state = next
        }
    }

    /// An override runs out on its own, and no status need say so. Its end was noted when the daemon
    /// reported it, so the switch is taken back on time. While an override runs, `settings list`
    /// reports the switch as free, so what the organization allows afterwards is unknown until it
    /// is read again.
    private func expectEnd(of override: Override?) {
        overrideTask?.cancel()
        guard let end = override?.endsAt else { return }
        overrideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow))
            guard !Task.isCancelled, let self else { return }
            update {
                $0.override = nil
                $0.policy?.switchLock = .unknown
            }
            requestRefresh()
        }
    }

    // MARK: Actions

    func setConnected(_ on: Bool) {
        perform(on ? .connect : .disconnect)
    }

    /// A choice is shown at once and is what the next choice is compared with, so going there and
    /// back sends both commands. It stays on screen until a round of reads that started after the
    /// last command says what the daemon made of it.
    func setMode(_ mode: OperationMode) {
        guard !isStopped, mode.rawValue != state.selectedMode else { return }
        update { $0.pendingMode = mode.rawValue }
        perform(.setMode(mode))
    }

    func setVirtualNetwork(id: String) {
        guard !isStopped, id != state.selectedNetworkID else { return }
        update { $0.pendingNetworkID = id }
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
                self?.lastError = failure
                self?.revision += 1
            }
            // One round for the whole queue, once the daemon has nothing left to obey.
            self?.commandTask = nil
            self?.requestRefresh()
        }
    }

    private func nextCommand() -> WarpClient.Command? {
        pendingCommands.isEmpty ? nil : pendingCommands.removeFirst()
    }

    // MARK: Signing in

    /// Signs in through the browser. Without a known organization there is no page to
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
        lastError = nil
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
