import Foundation

/// How the app reaches the daemon. A value of closures rather than a type with methods, so the store
/// can be driven by a fake in tests and by nothing at all in previews.
struct WarpCLI: Sendable {
    /// Runs `warp-cli -j <args>` and returns stdout. A missing binary or a non-zero exit throws.
    var run: @Sendable (_ args: [String]) async throws -> Data
    /// `warp-cli -l -j status`: one status per change, until warp-cli exits or the consumer cancels.
    var statusStream: @Sendable () -> AsyncThrowingStream<WarpStatus, Error>

    struct Failure: LocalizedError, Equatable {
        var errorDescription: String?
    }
}

extension WarpCLI {
    static let defaultPath = "/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli"

    static func live(path: String = defaultPath) -> WarpCLI {
        WarpCLI(
            run: { args in try await run(path: path, args: args) },
            statusStream: { statusStream(path: path) }
        )
    }

    /// Talks to nothing: every command fails and the stream never reports. For previews and renders.
    static let inert = WarpCLI(
        run: { _ in throw Failure(errorDescription: "Not connected to a daemon") },
        statusStream: { AsyncThrowingStream { _ in } }
    )

    private static func run(path: String, args: [String]) async throws -> Data {
        try await Task.detached {
            let process = Process()
            let stdout = Pipe()
            let stderr = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["-j"] + args
            process.standardOutput = stdout
            process.standardError = stderr
            do {
                try process.run()
            } catch {
                throw Failure(errorDescription: error.localizedDescription)
            }
            // shortcut: stderr is read after stdout, so more than a pipe buffer (64 KB) of stderr would
            // deadlock; warp-cli errors are a few lines. Read both concurrently if that changes.
            let output = stdout.fileHandleForReading.readDataToEndOfFile()
            let errorOutput = stderr.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let raw = String(decoding: errorOutput.isEmpty ? output : errorOutput, as: UTF8.self)
                throw Failure(
                    errorDescription: WarpParser.errorMessage(errorOutput)
                        ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            return output
        }.value
    }

    private static func statusStream(path: String) -> AsyncThrowingStream<WarpStatus, Error> {
        AsyncThrowingStream { continuation in
            let process = Process()
            let stdout = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["-l", "-j", "status"]
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                continuation.finish(throwing: error)
                return
            }
            let lines = stdout.fileHandleForReading.bytes.lines
            let reader = Task {
                do {
                    for try await line in lines {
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
            continuation.onTermination = { _ in
                reader.cancel()
                process.terminate()
            }
        }
    }
}
