import Testing
import Foundation
@testable import ISOToPBPCore

@Suite("ProcessRunner")
struct ProcessRunnerTests {

    private static let shell = URL(fileURLWithPath: "/bin/sh")

    private func collect(
        _ script: String,
        runner: ProcessRunner = ProcessRunner()
    ) async throws -> (stdout: String, stderr: String, exit: Int32?) {
        var out = "", err = "", code: Int32?
        for try await event in runner.stream(executable: Self.shell, arguments: ["-c", script]) {
            switch event {
            case .stdout(let text): out += text
            case .stderr(let text): err += text
            case .exited(let value): code = value
            }
        }
        return (out, err, code)
    }

    @Test("stdout and stderr are delivered separately")
    func separateStreams() async throws {
        let result = try await collect("printf 'to out'; printf 'to err' >&2")
        #expect(result.stdout == "to out")
        #expect(result.stderr == "to err")
        #expect(result.exit == 0)
    }

    @Test("a non-zero exit code is reported")
    func exitCode() async throws {
        #expect(try await collect("exit 42").exit == 42)
    }

    /// Foundation reports the bare signal number where a shell reports
    /// 128 + signal. The fixtures and ProgressParser both use the shell
    /// convention, so the runner must too or every signal death is misread.
    @Test("a signal death uses the shell's 128 + signal convention")
    func signalExitCodeMatchesShellConvention() async throws {
        #expect(try await collect("kill -TERM $$").exit == 143)
        #expect(try await collect("kill -ABRT $$").exit == 134)
    }

    @Test("output written immediately before exit is not lost")
    func trailingOutputSurvivesExit() async throws {
        let result = try await collect("printf 'last words'; exit 3")
        #expect(result.stdout == "last words")
        #expect(result.exit == 3)
    }

    @Test("the stream always ends with exited")
    func endsWithExited() async throws {
        var events: [ProcessEvent] = []
        for try await event in ProcessRunner().stream(executable: Self.shell, arguments: ["-c", "printf hi"]) {
            events.append(event)
        }
        #expect(events.last == .exited(code: 0))
        #expect(events.count == 2)
    }

    @Test("output with no trailing newline still arrives")
    func unterminatedOutput() async throws {
        #expect(try await collect("printf 'no newline'").stdout == "no newline")
    }

    @Test("backspace-animated progress passes through untouched")
    func controlCharactersPreserved() async throws {
        let result = try await collect(#"printf 'x - 0%%\b\b1%%'"#)
        #expect(result.stdout == "x - 0%\u{08}\u{08}1%")
    }

    @Test("large output arrives in more than one chunk and is not truncated")
    func largeOutputStreams() async throws {
        var chunks = 0
        var total = 0
        for try await event in ProcessRunner().stream(
            executable: Self.shell,
            arguments: ["-c", "for i in $(seq 1 20000); do printf '0123456789'; done"]
        ) {
            if case .stdout(let text) = event {
                chunks += 1
                total += text.count
            }
        }
        #expect(total == 200_000)
        #expect(chunks > 1, "expected streaming, got one buffered blob")
    }

    @Test("a multi-byte character split across chunks is not corrupted")
    func multibyteAcrossChunks() async throws {
        // Interleaved sleeps force the pipe to break between the two bytes of é.
        let script = #"printf 'Pel\303'; sleep 0.2; printf '\251 (BRA)'"#
        #expect(try await collect(script).stdout == "Pelé (BRA)")
    }

    @Test("a missing executable throws instead of hanging")
    func missingExecutable() async {
        let missing = URL(fileURLWithPath: "/nonexistent/psxpackager")
        await #expect(throws: ProcessLaunchError.notExecutable(missing)) {
            for try await _ in ProcessRunner().stream(executable: missing, arguments: []) {}
        }
    }

    @Test("a non-executable file throws rather than launching")
    func notExecutable() async throws {
        let path = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("iso-to-pbp-\(UUID().uuidString).txt")
        try "not a program".write(to: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: path) }

        await #expect(throws: ProcessLaunchError.notExecutable(path)) {
            for try await _ in ProcessRunner().stream(executable: path, arguments: []) {}
        }
    }

    // MARK: - Cancellation

    @Test("cancelling the consuming task terminates the child")
    func cancellationTerminatesChild() async throws {
        let marker = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("iso-to-pbp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }

        let task = Task {
            for try await event in ProcessRunner().stream(
                executable: Self.shell,
                arguments: ["-c", "printf started; while :; do printf . > '\(marker.path)'; sleep 0.05; done"]
            ) {
                if case .stdout = event { break }
            }
        }
        try await Task.sleep(for: .milliseconds(400))
        task.cancel()
        _ = try? await task.value

        try await Task.sleep(for: .milliseconds(600))
        let stoppedAt = try? FileManager.default.attributesOfItem(atPath: marker.path)[.modificationDate] as? Date
        try await Task.sleep(for: .milliseconds(400))
        let laterAt = try? FileManager.default.attributesOfItem(atPath: marker.path)[.modificationDate] as? Date

        #expect(stoppedAt == laterAt, "child kept running after cancellation")
    }

    /// The measured behaviour of psxpackager: SIGTERM works, SIGINT does not.
    /// A child that ignores SIGTERM must still die, which is what the SIGKILL
    /// escalation is for.
    @Test("a child that ignores SIGTERM is escalated to SIGKILL", .timeLimit(.minutes(1)))
    func escalatesToSIGKILL() async throws {
        let handle = ProcessHandle()
        let process = Process()
        process.executableURL = Self.shell
        process.arguments = ["-c", "trap '' TERM; while :; do sleep 0.05; done"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        handle.adopt(process)

        // The shell needs a moment to install the trap; signalling before that
        // just kills it with SIGTERM and proves nothing.
        try await Task.sleep(for: .milliseconds(300))
        #expect(process.isRunning)

        await ProcessRunner.stop(handle, after: .milliseconds(300))

        process.waitUntilExit()
        #expect(!process.isRunning)
        #expect(ProcessRunner.exitCode(of: process) == 137, "expected SIGKILL (128 + 9)")
    }

    @Test("a child that honours SIGTERM is not killed outright")
    func gracefulTerminationIsPreferred() async throws {
        let handle = ProcessHandle()
        let process = Process()
        process.executableURL = Self.shell
        process.arguments = ["-c", "while :; do sleep 0.05; done"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        handle.adopt(process)

        await ProcessRunner.stop(handle, after: .seconds(2))

        process.waitUntilExit()
        #expect(ProcessRunner.exitCode(of: process) == 143, "expected SIGTERM (128 + 15)")
    }

    @Test("stopping an already-dead process is harmless")
    func stopAfterExit() async throws {
        let handle = ProcessHandle()
        let process = Process()
        process.executableURL = Self.shell
        process.arguments = ["-c", "exit 0"]
        try process.run()
        handle.adopt(process)
        process.waitUntilExit()

        await ProcessRunner.stop(handle, after: .milliseconds(50))
        #expect(process.terminationStatus == 0)
    }
}

@Suite("IncrementalUTF8Decoder")
struct IncrementalUTF8DecoderTests {

    @Test("plain ASCII passes straight through")
    func ascii() {
        var decoder = IncrementalUTF8Decoder()
        #expect(decoder.decode(Data("hello".utf8)) == "hello")
    }

    @Test("a two-byte character split across chunks is rejoined")
    func splitTwoByte() {
        var decoder = IncrementalUTF8Decoder()
        let bytes = Array("é".utf8)
        #expect(decoder.decode(Data([bytes[0]])) == "")
        #expect(decoder.decode(Data([bytes[1]])) == "é")
    }

    @Test("a four-byte emoji split at every boundary is rejoined")
    func splitFourByte() {
        let bytes = Array("🎮".utf8)
        for cut in 1..<bytes.count {
            var decoder = IncrementalUTF8Decoder()
            #expect(decoder.decode(Data(bytes[..<cut])) == "")
            #expect(decoder.decode(Data(bytes[cut...])) == "🎮")
        }
    }

    @Test("text before an incomplete sequence is emitted immediately")
    func partialTailDoesNotBlockHead() {
        var decoder = IncrementalUTF8Decoder()
        var chunk = Data("Writing ".utf8)
        chunk.append(Array("é".utf8)[0])
        #expect(decoder.decode(chunk) == "Writing ")
    }

    @Test("flush emits a sequence the stream ended in the middle of")
    func flushTruncated() {
        var decoder = IncrementalUTF8Decoder()
        _ = decoder.decode(Data([Array("é".utf8)[0]]))
        #expect(decoder.flush() != "")
        #expect(decoder.flush() == "")
    }

    @Test("a malformed byte does not wedge the stream")
    func malformedByte() {
        var decoder = IncrementalUTF8Decoder()
        _ = decoder.decode(Data([0xFF]))
        #expect(decoder.decode(Data("ok".utf8)).hasSuffix("ok"))
    }
}
