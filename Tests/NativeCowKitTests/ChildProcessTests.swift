import Foundation
@testable import NativeCowKit
import Testing

/// Where a test script writes a process id (`echo $$ > "$1"`), so the test can see whether that
/// process is still alive.
struct PIDFile {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path

    /// Nil until the script has written the whole number: the file exists, empty, a moment earlier.
    var pid: pid_t? {
        (try? String(contentsOfFile: path, encoding: .utf8)).flatMap {
            pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    var processIsGone: Bool {
        pid.map { kill($0, 0) != 0 } ?? false
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: path)
    }
}

/// ChildProcess against real processes: small `/bin/sh` scripts standing in for warp-cli.
@MainActor
struct RunningACommand {
    private let pidFile = PIDFile()

    private func sh(
        _ script: String, timeout: Duration = .seconds(10), killAfter grace: Duration = .seconds(2)
    ) async throws -> Data {
        try await ChildProcess.run(
            path: "/bin/sh", arguments: ["-c", script, "sh", pidFile.path], timeout: timeout, killAfter: grace
        )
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
        defer { pidFile.remove() }
        await #expect(throws: ChildProcess.Failure.timedOut) {
            try await sh(#"echo $$ > "$1"; exec sleep 30"#, timeout: .milliseconds(300))
        }
        await eventually("the command is gone") { pidFile.processIsGone }
    }

    /// The command exits at once, but something it started keeps its output open.
    @Test
    func theDeadlineAlsoCoversOutputSomeoneElseHoldsOpen() async {
        defer { pidFile.remove() }
        let started = ContinuousClock.now
        await #expect(throws: ChildProcess.Failure.timedOut) {
            try await sh(#"sleep 30 & echo $! > "$1""#, timeout: .milliseconds(300))
        }
        #expect(ContinuousClock.now - started < .seconds(5))
        if let leftover = pidFile.pid {
            kill(leftover, SIGKILL)
        }
    }

    /// Asked first: the child gets the chance to clean up, and says here that it was given it.
    @Test
    func aCommandThatTakesTooLongIsAskedToStopBeforeItIsKilled() async {
        defer { pidFile.remove() }
        await #expect(throws: ChildProcess.Failure.timedOut) {
            try await sh(
                #"trap 'echo asked > "$1"; exit 0' TERM; while :; do sleep 0.05; done"#,
                timeout: .milliseconds(300), killAfter: .seconds(30)
            )
        }
        await eventually("the command was asked to stop") {
            (try? String(contentsOfFile: pidFile.path, encoding: .utf8)) == "asked\n"
        }
    }

    @Test
    func aCommandThatIgnoresBeingAskedToStopIsKilled() async {
        defer { pidFile.remove() }
        await #expect(throws: ChildProcess.Failure.timedOut) {
            try await sh(
                #"trap '' TERM; echo $$ > "$1"; while :; do sleep 1; done"#,
                timeout: .milliseconds(300), killAfter: .milliseconds(100)
            )
        }
        await eventually("the command is gone") { pidFile.processIsGone }
    }

    @Test
    func cancellingTheTaskStopsTheCommand() async {
        defer { pidFile.remove() }
        let task = Task { try await sh(#"echo $$ > "$1"; exec sleep 30"#) }
        await eventually("the command is running") { pidFile.pid != nil }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        await eventually("the command is gone") { pidFile.processIsGone }
    }

    /// Nothing is even attempted: without the check the error would be the missing binary.
    @Test
    func aTaskAlreadyCancelledStartsNothing() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ChildProcess.run(path: "/nonexistent/warp-cli", arguments: [])
        }
        await #expect(throws: CancellationError.self) { try await task.value }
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
    private let pidFile = PIDFile()

    private func lines(_ script: String, killAfter grace: Duration = .seconds(2)) -> AsyncThrowingStream<String, Error> {
        ChildProcess.lines(path: "/bin/sh", arguments: ["-c", script, "sh", pidFile.path], killAfter: grace)
    }

    private func collected(_ script: String) async throws -> [String] {
        var seen: [String] = []
        for try await line in lines(script) {
            seen.append(line)
        }
        return seen
    }

    @Test
    func linesArriveWholeHoweverTheyWereWritten() async throws {
        #expect(try await collected(#"printf 'one\ntw'; sleep 0.1; printf 'o\nthree\n'"#) == ["one", "two", "three"])
    }

    @Test
    func aLastLineWithoutANewlineStillCounts() async throws {
        #expect(try await collected(#"printf 'one\ntwo'"#) == ["one", "two"])
    }

    @Test
    func aListenerThatStopsListeningStopsTheCommand() async {
        defer { pidFile.remove() }
        let lines = lines(#"echo $$ > "$1"; echo ready; exec sleep 30"#)
        let listener = Task {
            for try await _ in lines {}
        }
        await eventually("the command is running") { pidFile.pid != nil }
        listener.cancel()
        await eventually("the command is gone") { pidFile.processIsGone }
    }

    @Test
    func aCommandThatIgnoresTheListenerLeavingIsKilled() async {
        defer { pidFile.remove() }
        let lines = lines(#"trap '' TERM; echo $$ > "$1"; while :; do sleep 1; done"#, killAfter: .milliseconds(100))
        let listener = Task {
            for try await _ in lines {}
        }
        await eventually("the command is running") { pidFile.pid != nil }
        listener.cancel()
        await eventually("the command is gone") { pidFile.processIsGone }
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
