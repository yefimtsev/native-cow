import Foundation

/// The only code that spawns a process. It knows nothing about warp-cli: it runs a binary, bounds how
/// long that may take, and hands back what the binary wrote.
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

    /// Runs the binary to its end and returns its stdout. Cancelling the task or running past
    /// `timeout` terminates the child.
    static func run(path: String, arguments: [String], timeout: Duration = .seconds(10)) async throws -> Data {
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

        // True when the deadline came first, false when the child exited.
        let (endings, ending) = AsyncStream<Bool>.makeStream()
        process.terminationHandler = { _ in
            ending.yield(false)
            ending.finish()
        }
        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            throw Failure.notStarted(error.localizedDescription)
        }
        let deadline = Task {
            try await Task.sleep(for: timeout)
            ending.yield(true)
            process.terminate()
        }
        defer { deadline.cancel() }

        return try await withTaskCancellationHandler {
            async let collectedOutput = collect(output)
            async let collectedErrors = collect(errorOutput)
            let timedOut = await endings.first { _ in true }
            // Neither case waits for the pipes: a terminated child may have left them open.
            try Task.checkCancellation()
            if timedOut == true {
                throw Failure.timedOut
            }

            let (data, errors) = await (collectedOutput, collectedErrors)
            guard process.terminationStatus == 0 else {
                throw Failure.exited(status: process.terminationStatus, output: data, errorOutput: errors)
            }
            return data
        } onCancel: {
            process.terminate()
        }
    }

    /// The child's stdout line by line, for as long as it runs. Dropping the stream terminates the child.
    static func lines(path: String, arguments: [String]) -> AsyncThrowingStream<String, Error> {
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
                        // A line that is not text is dropped, like any other line nobody can read.
                        if let line = String(bytes: buffer[..<newline], encoding: .utf8) {
                            continuation.yield(line)
                        }
                        buffer.removeSubrange(...newline)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                reader.cancel()
                process.terminate()
            }
        }
    }

    /// What a pipe receives, until every writer has closed it.
    private static func chunks(from pipe: Pipe) -> AsyncStream<Data> {
        AsyncStream { continuation in
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    continuation.finish()
                } else {
                    continuation.yield(data)
                }
            }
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
