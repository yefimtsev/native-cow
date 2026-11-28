import Foundation

/// The daemon as the app sees it: typed reads, typed commands and a stream of statuses.
/// A value of closures rather than a type with methods, so the store can be driven by a scripted
/// daemon in tests and by nothing at all in previews.
struct WarpClient: Sendable {
    /// One status per change, until warp-cli exits or the consumer stops listening.
    var statuses: @Sendable () -> AsyncThrowingStream<WarpStatus, Error>
    /// Fails while the tunnel is down.
    var tunnelStats: @Sendable () async throws -> TunnelStats
    var registration: @Sendable () async throws -> Registration
    var policy: @Sendable () async throws -> Policy
    var virtualNetworks: @Sendable () async throws -> VirtualNetworks
    var override: @Sendable () async throws -> Override
    var send: @Sendable (Command) async throws -> Void

    /// Everything the app asks the daemon to change. Lifting an organization's lock is not here:
    /// `override unlock` takes the code only as an argument, where `ps` shows it to every local user.
    enum Command: Hashable, Sendable {
        case connect
        case disconnect
        case setMode(OperationMode)
        case setVirtualNetwork(id: String)

        var arguments: [String] {
            switch self {
            case .connect: ["connect"]
            case .disconnect: ["disconnect"]
            case let .setMode(mode): ["mode", mode.rawValue]
            case let .setVirtualNetwork(id): ["vnet", id]
            }
        }
    }

    struct Failure: LocalizedError, Equatable {
        var errorDescription: String?
    }
}

extension WarpClient {
    static let defaultPath = "/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli"

    static func live(path: String) -> WarpClient {
        over(
            run: { arguments in
                do {
                    return try await ChildProcess.run(path: path, arguments: arguments)
                } catch let failure as ChildProcess.Failure {
                    throw Failure(failure)
                }
            },
            lines: { ChildProcess.lines(path: path, arguments: $0) }
        )
    }

    /// The command lines and the decoding, over any way of running warp-cli: `live` passes the real
    /// binary, tests pass recordings. `-j` asks for JSON, `-l` keeps `status` listening.
    static func over(
        run: @escaping @Sendable (_ arguments: [String]) async throws -> Data,
        lines: @escaping @Sendable (_ arguments: [String]) -> AsyncThrowingStream<String, Error>
    ) -> WarpClient {
        WarpClient(
            statuses: {
                AsyncThrowingStream { continuation in
                    let reader = Task {
                        do {
                            for try await line in lines(["-l", "-j", "status"]) {
                                // An unparseable line is skipped: one odd line must not end the stream.
                                if let status = try? WarpParser.status(Data(line.utf8)) {
                                    continuation.yield(status)
                                }
                            }
                            continuation.finish()
                        } catch {
                            continuation.finish(throwing: error)
                        }
                    }
                    continuation.onTermination = { _ in reader.cancel() }
                }
            },
            tunnelStats: { try await WarpParser.tunnelStats(run(["-j", "tunnel", "stats"])) },
            registration: { try await WarpParser.registration(run(["-j", "registration", "show"])) },
            policy: { try await WarpParser.policy(run(["-j", "settings", "list"])) },
            virtualNetworks: { try await WarpParser.virtualNetworks(run(["-j", "vnet"])) },
            override: { try await WarpParser.override(run(["-j", "override", "show"])) },
            send: { command in _ = try await run(["-j"] + command.arguments) }
        )
    }

    /// Talks to nothing: every call fails and the stream never reports. For previews and renders.
    static let inert: WarpClient = {
        let failure = Failure(errorDescription: "Not connected to a daemon")
        return WarpClient(
            statuses: { AsyncThrowingStream { _ in } },
            tunnelStats: { throw failure },
            registration: { throw failure },
            policy: { throw failure },
            virtualNetworks: { throw failure },
            override: { throw failure },
            send: { _ in throw failure }
        )
    }()
}

extension WarpClient.Failure {
    /// What to tell the user when warp-cli did not do what it was asked.
    init(_ failure: ChildProcess.Failure) {
        switch failure {
        case let .notStarted(reason):
            self.init(errorDescription: reason)
        case .timedOut:
            self.init(errorDescription: "warp-cli did not answer in time")
        case let .exited(status, output, errorOutput):
            // The daemon's own words when it gave any: JSON on stderr, in practice.
            let text = [errorOutput, output]
                .compactMap { String(bytes: $0, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            self.init(
                errorDescription: WarpParser.errorMessage(errorOutput) ?? WarpParser.errorMessage(output)
                    ?? text ?? "warp-cli exited with status \(status)"
            )
        }
    }
}
