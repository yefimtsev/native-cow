import Foundation
@testable import NativeCowKit
import Testing

/// ChildProcess against real processes: small `/bin/sh` scripts standing in for warp-cli.
@MainActor
struct RunningACommand {
    /// A script that records its process id in a file, so a test can see whether it is still alive.
    private let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path

    private func sh(_ script: String, timeout: Duration = .seconds(10)) async throws -> Data {
        try await ChildProcess.run(path: "/bin/sh", arguments: ["-c", script, "sh", pidFile], timeout: timeout)
    }

    private func recordedProcessIsGone() -> Bool {
        guard let text = try? String(contentsOfFile: pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return false }
        return kill(pid, 0) != 0
    }

    @Test
    func itReturnsWhatTheCommandPrinted() async throws {
        #expect(try await sh("printf hello") == Data("hello".utf8))
    }

    @Test
    func aFailedCommandCarriesItsStatusAndBothOutputs() async {
        let failure = ChildProcess.Failure.exited(status: 3, output: Data("out".utf8), errorOutput: Data("err".utf8))
        await #expect(throws: failure) { try await sh("printf out; printf err >&2; exit 3") }
    }

    /// A pipe holds 64 KB: a command that fills stderr first must not wait forever for a reader.
    @Test
    func outputLargerThanAPipeDoesNotStallTheCommand() async throws {
        let output = try await sh("head -c 200000 /dev/zero >&2; head -c 200000 /dev/zero")
        #expect(output.count == 200_000)
    }

    @Test
    func aCommandThatTakesTooLongIsStopped() async {
        await #expect(throws: ChildProcess.Failure.timedOut) {
            try await sh(#"echo $$ > "$1"; exec sleep 30"#, timeout: .milliseconds(300))
        }
        await eventually("the command is gone") { recordedProcessIsGone() }
    }

    @Test
    func cancellingTheTaskStopsTheCommand() async {
        let task = Task { try await sh(#"echo $$ > "$1"; exec sleep 30"#) }
        await eventually("the command is running") { FileManager.default.fileExists(atPath: pidFile) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        await eventually("the command is gone") { recordedProcessIsGone() }
    }

    @Test
    func aMissingBinaryIsReported() async {
        await #expect {
            try await ChildProcess.run(path: "/nonexistent/warp-cli", arguments: [])
        } throws: { error in
            if case ChildProcess.Failure.notStarted = error {
                true
            } else {
                false
            }
        }
    }
}

@MainActor
struct FollowingACommand {
    private let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path

    private func lines(_ script: String) -> AsyncThrowingStream<String, Error> {
        ChildProcess.lines(path: "/bin/sh", arguments: ["-c", script, "sh", pidFile])
    }

    @Test
    func linesArriveWholeHoweverTheyWereWritten() async throws {
        var seen: [String] = []
        for try await line in lines(#"printf 'one\ntw'; sleep 0.1; printf 'o\nthree\n'"#) {
            seen.append(line)
        }
        #expect(seen == ["one", "two", "three"])
    }

    @Test
    func theStreamEndsWhenTheCommandExits() async throws {
        var count = 0
        for try await _ in lines("echo only") {
            count += 1
        }
        #expect(count == 1)
    }

    @Test
    func aListenerThatStopsListeningStopsTheCommand() async {
        let lines = lines(#"echo $$ > "$1"; echo ready; exec sleep 30"#)
        let listener = Task {
            for try await _ in lines {}
        }
        await eventually("the command is running") { FileManager.default.fileExists(atPath: pidFile) }
        listener.cancel()
        await eventually("the command is gone") {
            guard let text = try? String(contentsOfFile: pidFile, encoding: .utf8),
                  let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
            else { return false }
            return kill(pid, 0) != 0
        }
    }

    @Test
    func aMissingBinaryEndsTheStreamWithAnError() async {
        await #expect {
            for try await _ in ChildProcess.lines(path: "/nonexistent/warp-cli", arguments: []) {}
        } throws: { error in
            if case ChildProcess.Failure.notStarted = error {
                true
            } else {
                false
            }
        }
    }
}
