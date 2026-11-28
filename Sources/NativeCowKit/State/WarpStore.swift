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
    /// The message of the last action that failed, cleared by the next one that succeeds.
    @Published private(set) var lastError: String?

    private let client: WarpClient
    private let officialApp: OfficialApp
    private let closesOfficialApp: @MainActor () -> Bool
    private let timing: Timing

    private var streamTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var refreshRequestedAgain = false
    private var lastAction: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var signInAttempt: SignInAttempt?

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
                self?.state.stats = nil
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, timing.longestRetry)
            }
        }
    }

    /// Cancelling the tasks ends the stream and any read in flight, which terminates their warp-cli.
    func stop() {
        streamTask?.cancel()
        streamTask = nil
        refreshTask?.cancel()
        closeTask?.cancel()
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
            } while self?.refreshRequestedAgain == true
            self?.refreshTask = nil
        }
    }

    /// Each read is independent: a failed one keeps its previous value.
    private func readDetails() async {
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
        // The status stream is not held up by this read, so the tunnel may have dropped meanwhile.
        if let stats = await stats, isTunnelUp {
            state.stats = stats
        }
    }

    private var isTunnelUp: Bool {
        state.daemonAvailable && state.status?.connection == .connected
    }

    private func apply(_ status: WarpStatus) {
        state.daemonAvailable = true
        state.status = status
        if isTunnelUp {
            finishSignIn()
        } else {
            // Stale numbers must not outlive the connection.
            state.stats = nil
        }
        requestRefresh()
    }

    // MARK: Actions

    func setConnected(_ on: Bool) {
        perform(on ? .connect : .disconnect)
    }

    func setMode(_ mode: OperationMode) {
        guard mode.rawValue != state.policy?.operationMode else { return }
        perform(.setMode(mode))
    }

    func setVirtualNetwork(id: String) {
        guard id != state.vnets?.activeID else { return }
        perform(.setVirtualNetwork(id: id))
    }

    func retry() {
        start()
    }

    /// Commands run one at a time, in the order they were asked for: a quick flip of the switch must
    /// end where the user left it.
    private func perform(_ command: WarpClient.Command) {
        let previous = lastAction
        lastAction = Task { [weak self, client] in
            await previous?.value
            do {
                try await client.send(command)
                self?.lastError = nil
            } catch {
                self?.lastError = error.localizedDescription
            }
            self?.requestRefresh()
        }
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
        // Opened by hand, it is the user's to close.
        signInAttempt = nil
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
        closeTask = Task { [officialApp, timing] in
            try? await Task.sleep(for: timing.closeDelay)
            if !Task.isCancelled {
                officialApp.quit()
            }
        }
    }
}
