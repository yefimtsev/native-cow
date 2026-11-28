import Foundation

/// Owns the state the UI shows and every way of changing it. Follows the daemon's status stream,
/// reads the details on demand, and never polls.
@MainActor
final class WarpStore: ObservableObject {
    @Published private(set) var state: WarpState
    /// The message of the last action that failed, cleared by the next one that succeeds.
    @Published private(set) var lastError: String?

    private let cli: WarpCLI
    private let officialApp: OfficialApp
    private var streamTask: Task<Void, Never>?
    private var awaitingSignIn = false

    init(cli: WarpCLI = .live(), officialApp: OfficialApp = .live, state: WarpState = WarpState()) {
        self.cli = cli
        self.officialApp = officialApp
        self.state = state
    }

    /// A fixed state for previews and renders: nothing is spawned and every action fails quietly.
    convenience init(preview state: WarpState) {
        self.init(cli: .inert, officialApp: .inert, state: state)
    }

    // MARK: Following the daemon

    /// Follows the status stream until `stop()`. Each restart after a failure backs off, 1 s up to 30 s.
    func start() {
        streamTask?.cancel()
        streamTask = Task { [weak self, cli] in
            var delay: UInt64 = 1
            while !Task.isCancelled {
                do {
                    for try await status in cli.statusStream() {
                        delay = 1
                        self?.apply(status)
                        await self?.refresh()
                    }
                } catch {}
                if Task.isCancelled { return }
                // The stream ended: warp-cli exited or never started, so the daemon (or the binary) is gone.
                self?.state.daemonAvailable = false
                self?.state.stats = nil
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                delay = min(delay * 2, 30)
            }
        }
    }

    /// Cancelling the task ends the stream, which terminates the child warp-cli.
    func stop() {
        streamTask?.cancel()
        streamTask = nil
    }

    /// On-demand reads. Each one is independent: a failed read keeps its previous value.
    func refresh() async {
        let connected = state.status?.connection == .connected
        async let policy = try? WarpParser.policy(cli.run(["settings", "list"]))
        async let registration = try? WarpParser.registration(cli.run(["registration", "show"]))
        async let vnets = try? WarpParser.virtualNetworks(cli.run(["vnet"]))
        async let override = try? WarpParser.override(cli.run(["override", "show"]))
        // `tunnel stats` fails while disconnected, so it is not asked then.
        async let stats = connected ? try? WarpParser.tunnelStats(cli.run(["tunnel", "stats"])) : nil

        if let policy = await policy { state.policy = policy }
        if let registration = await registration { state.registration = registration }
        if let vnets = await vnets { state.vnets = vnets }
        if let override = await override { state.override = override }
        if let stats = await stats {
            state.stats = stats
        } else if !connected {
            // Stale numbers must not outlive the connection.
            state.stats = nil
        }
    }

    private func apply(_ status: WarpStatus) {
        state.daemonAvailable = true
        state.status = status
        if awaitingSignIn, status.connection == .connected {
            awaitingSignIn = false
            officialApp.closeAfterSignIn()
        }
    }

    // MARK: Actions

    func setConnected(_ on: Bool) { perform([on ? "connect" : "disconnect"]) }
    func setMode(_ mode: String) { perform(["mode", mode]) }
    func setVnet(id: String) { perform(["vnet", id]) }
    // warp-cli takes the override code only as an argument, so it is visible in `ps` while the command runs.
    func unlock(code: String) { perform(["override", "unlock", code]) }
    func retry() { start() }

    /// docs/ui.md §5: sign in through the browser. Without a known organization there is no page to
    /// open, so the official app does the whole flow.
    func signIn() {
        guard let organization = state.organization, officialApp.openSignIn(organization) else {
            openOfficialApp()
            return
        }
        awaitingSignIn = true
    }

    func openOfficialApp() {
        if !officialApp.open() {
            lastError = "Cloudflare WARP is not installed"
        }
    }

    private func perform(_ args: [String]) {
        Task {
            do {
                _ = try await cli.run(args)
                lastError = nil
            } catch {
                lastError = error.localizedDescription
            }
            await refresh()
        }
    }
}
