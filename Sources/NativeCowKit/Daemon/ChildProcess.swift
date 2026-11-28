import Foundation

/// The only code that spawns a process. It knows nothing about warp-cli: it runs a binary, bounds how
/// long that may take, and hands back what the binary wrote. A child it gives up on gets SIGTERM, and
/// SIGKILL if it is still there after a grace period.
///
/// Pipes are read by `readabilityHandler`, not `FileHandle.bytes`: every `bytes` read in a process
/// waits on one shared actor, so the status stream, which reads for hours, would stall every command.
enum ChildProcess {
    enum Failure: Error, Equatable {
        /// The binary is missing or not executable.
        case notStarted(String)
        case timedOut
        case exited(status: Int32, output: Data, errorOutput: Data)
    }

    /// Runs the binary and returns its stdout once it has exited and closed its output. Running past
    /// `timeout` or cancelling the task stops the child and throws; neither waits for output that a
    /// process the child started may still be holding open.
    static func run(
        path: String, arguments: [String], timeout: Duration = .seconds(10), killAfter grace: Duration = .seconds(2)
    ) async throws -> Data {
        try Task.checkCancellation()
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        // A child that asks a question must get an end of file, not wait for a terminal that is not there.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        // Both pipes are drained at once: a child blocked on a full stderr never closes its stdout.
        let output = chunks(from: stdout)
        let errorOutput = chunks(from: stderr)
        let (exits, exit) = AsyncStream<Never>.makeStream()
        process.terminationHandler = { _ in exit.finish() }
        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            throw Failure.notStarted(error.localizedDescription)
        }

        do {
            return try await withTaskCancellationHandler {
                try await withThrowingTaskGroup(of: Data.self) { group in
                    defer { group.cancelAll() }
                    group.addTask {
                        async let collectedOutput = collect(output)
                        async let collectedErrors = collect(errorOutput)
                        for await _ in exits {}
                        let (data, errors) = await (collectedOutput, collectedErrors)
                        // A cancelled wait returns early with part of the output: never pass that off as all of it.
                        try Task.checkCancellation()
                        guard process.terminationStatus == 0 else {
                            throw Failure.exited(status: process.terminationStatus, output: data, errorOutput: errors)
                        }
                        return data
                    }
                    group.addTask {
                        try await Task.sleep(for: timeout)
                        throw Failure.timedOut
                    }
                    guard let data = try await group.next() else { throw CancellationError() }
                    return data
                }
            } onCancel: {
                // At once, not after the group has unwound: a quitting app does not wait for that.
                stop(process, killAfter: grace)
            }
        } catch Failure.timedOut {
            // The only failure that leaves the child running: a cancelled one was stopped above.
            stop(process, killAfter: grace)
            throw Failure.timedOut
        }
    }

    /// The child's stdout line by line, for as long as it runs. Dropping the stream stops the child.
    static func lines(
        path: String, arguments: [String], killAfter grace: Duration = .seconds(2)
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let process = Process()
            let stdout = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            let output = chunks(from: stdout)
            do {
                try process.run()
            } catch {
                stdout.fileHandleForReading.readabilityHandler = nil
                continuation.finish(throwing: Failure.notStarted(error.localizedDescription))
                return
            }
            let reader = Task {
                var buffer = Data()
                for await chunk in output {
                    buffer.append(chunk)
                    // A line may arrive in several chunks, and a chunk may hold several lines.
                    while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                        yield(buffer[..<newline], to: continuation)
                        buffer.removeSubrange(...newline)
                    }
                }
                // The last line counts even if the child exited without ending it.
                if !buffer.isEmpty {
                    yield(buffer, to: continuation)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                reader.cancel()
                stop(process, killAfter: grace)
            }
        }
    }

    /// A line that is not text is dropped, like any other line nobody can read.
    private static func yield(_ line: Data, to continuation: AsyncThrowingStream<String, Error>.Continuation) {
        if let line = String(bytes: line, encoding: .utf8) {
            continuation.yield(line)
        }
    }

    /// SIGTERM, then SIGKILL for a child that is still running after the grace period.
    private static func stop(_ process: Process, killAfter grace: Duration) {
        guard process.isRunning else { return }
        process.terminate()
        Task.detached {
            try? await Task.sleep(for: grace)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
    }

    /// What a pipe receives, until every writer has closed it or the reader stops listening.
    private static func chunks(from pipe: Pipe) -> AsyncStream<Data> {
        AsyncStream { continuation in
            let handle = pipe.fileHandleForReading
            handle.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    continuation.finish()
                } else {
                    continuation.yield(data)
                }
            }
            // A reader that gives up must not leave the handler waiting for a pipe that never closes.
            continuation.onTermination = { _ in handle.readabilityHandler = nil }
        }
    }

    private static func collect(_ chunks: AsyncStream<Data>) async -> Data {
        var data = Data()
        for await chunk in chunks {
            data.append(chunk)
        }
        return data
    }
}
