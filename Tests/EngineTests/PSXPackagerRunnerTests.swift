import Testing
import Foundation
@testable import ISOToPBPCore

/// Replays captured CLI output, so the whole chain — chunks, assembler,
/// parser, outcome — is exercised against real bytes without a real process.
private final class ReplayRunner: ProcessRunning, @unchecked Sendable {
    let stdout: [String]
    let stderr: [String]
    let exitCode: Int32
    let chunkDelay: Duration

    private let lock = NSLock()
    private var _received: [String] = []
    var received: [String] { lock.withLock { _received } }

    /// Stands in for the child writing its output file.
    let onStart: (@Sendable () -> Void)?

    init(
        stdout: [String] = [],
        stderr: [String] = [],
        exitCode: Int32,
        chunkDelay: Duration = .zero,
        onStart: (@Sendable () -> Void)? = nil
    ) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
        self.chunkDelay = chunkDelay
        self.onStart = onStart
    }

    func stream(executable: URL, arguments: [String]) -> AsyncThrowingStream<ProcessEvent, any Error> {
        lock.withLock { _received = arguments }
        return AsyncThrowingStream { continuation in
            let task = Task {
                onStart?()
                for chunk in stdout {
                    if chunkDelay > .zero { try? await Task.sleep(for: chunkDelay) }
                    continuation.yield(.stdout(chunk))
                }
                for chunk in stderr { continuation.yield(.stderr(chunk)) }
                continuation.yield(.exited(code: exitCode))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private func temporaryDirectory() throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("iso-to-pbp-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("PSXPackagerRunner")
struct PSXPackagerRunnerTests {

    private func request(input: String = "/roms/game.cue", output: URL, level: Int = 5) -> ConversionRequest {
        ConversionRequest(input: URL(fileURLWithPath: input), outputDirectory: output, compressionLevel: level)
    }

    private func drain(_ stream: AsyncStream<ConversionUpdate>) async -> ([ConversionEvent], JobOutcome?, URL?) {
        var events: [ConversionEvent] = []
        var outcome: JobOutcome?
        var output: URL?
        for await update in stream {
            switch update {
            case .event(let event): events.append(event)
            case .finished(let result, let url): outcome = result; output = url
            }
        }
        return (events, outcome, output)
    }

    // MARK: - Arguments

    @Test("the documented argument set is passed through")
    func arguments() {
        let request = ConversionRequest(
            input: URL(fileURLWithPath: "/roms/game.cue"),
            outputDirectory: URL(fileURLWithPath: "/out"),
            compressionLevel: 5
        )
        #expect(PSXPackagerRunner.arguments(for: request)
                == ["-i", "/roms/game.cue", "-o", "/out", "-l", "5", "-x", "-v", "4"])
    }

    @Test("compression outside 0...9 is clamped rather than rejected")
    func compressionClamped() {
        let output = URL(fileURLWithPath: "/out")
        for (given, expected) in [(-3, "0"), (0, "0"), (5, "5"), (9, "9"), (42, "9")] {
            let request = ConversionRequest(input: URL(fileURLWithPath: "/a.cue"),
                                            outputDirectory: output,
                                            compressionLevel: given)
            let level = PSXPackagerRunner.arguments(for: request)[5]
            #expect(level == expected, "level \(given) became \(level)")
        }
    }

    @Test("the output filename follows the input's base name")
    func expectedOutputNaming() {
        let output = URL(fileURLWithPath: "/out")
        let cases = [
            "/roms/Alundra - Definitive Edition v4 (USA).7z": "Alundra - Definitive Edition v4 (USA).pbp",
            "/roms/game.cue": "game.pbp",
            "/roms/Final Fantasy VII - Disc 1.bin": "Final Fantasy VII - Disc 1.pbp",
            "/roms/v1.2.iso": "v1.2.pbp",
        ]
        for (input, expected) in cases {
            let request = ConversionRequest(input: URL(fileURLWithPath: input),
                                            outputDirectory: output,
                                            compressionLevel: 5)
            #expect(request.expectedOutput.lastPathComponent == expected)
        }
    }

    // MARK: - Replaying real output

    @Test("a captured successful run reports success and the output path")
    func successFromFixture() async throws {
        let output = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: output) }

        let runner = PSXPackagerRunner(
            executable: URL(fileURLWithPath: "/bin/true"),
            processRunner: ReplayRunner(stdout: [try Fixture.text("convert-cue-v4.stdout.raw")], exitCode: 0)
        )
        let (events, outcome, path) = await drain(runner.convert(request(output: output)))

        #expect(outcome == .succeeded)
        #expect(path?.lastPathComponent == "game.pbp")
        #expect(events.contains(.title("Alundra - Definitive Edition v4 (USA)")))
        #expect(events.contains(.progress(.writingDisc(1), fraction: 1.0)))
    }

    /// A pipe splits wherever it likes. Shredding the same bytes must not
    /// invent phases from half-written filenames, nor let a percentage go
    /// backwards when a chunk lands between the digits of `100%`.
    @Test("output split across arbitrary chunk boundaries yields the same phases")
    func chunkBoundariesDoNotMatter() async throws {
        let output = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: output) }

        let raw = try Fixture.text("convert-7z-v4.stdout.raw")
        let whole = ReplayRunner(stdout: [raw], exitCode: 0)
        let shredded = ReplayRunner(stdout: stride(from: 0, to: raw.count, by: 97).map { start in
            let lower = raw.index(raw.startIndex, offsetBy: start)
            let upper = raw.index(lower, offsetBy: 97, limitedBy: raw.endIndex) ?? raw.endIndex
            return String(raw[lower..<upper])
        }, exitCode: 0)

        let executable = URL(fileURLWithPath: "/bin/true")
        let (wholeEvents, _, _) = await drain(
            PSXPackagerRunner(executable: executable, processRunner: whole).convert(request(output: output)))
        let (shreddedEvents, _, _) = await drain(
            PSXPackagerRunner(executable: executable, processRunner: shredded).convert(request(output: output)))

        func phases(_ events: [ConversionEvent]) -> [Phase] {
            events.compactMap { if case .phase(let phase) = $0 { phase } else { nil } }
        }

        // Shredding produces far more progress ticks, but the phases and the
        // conclusion must be identical.
        #expect(phases(wholeEvents) == phases(shreddedEvents))
        #expect(shreddedEvents.contains(.finished(duration: "00h 02m 24s")))
        #expect(shreddedEvents.contains(.title("Alundra - Definitive Edition v4 (USA)")))
        #expect(shreddedEvents.count > wholeEvents.count, "expected finer-grained progress")

        // No phase may report a filename that is a truncation of another.
        for phase in phases(shreddedEvents) {
            guard case .decompressing(let file) = phase else { continue }
            #expect(!file.hasSuffix(" - "), "phase built from a half-written line: \(file)")
        }

        var byPhase: [Phase: [Double]] = [:]
        for case .progress(let phase, let fraction) in shreddedEvents {
            byPhase[phase, default: []].append(fraction)
        }
        for (phase, fractions) in byPhase {
            #expect(fractions == fractions.sorted(), "\(phase) went backwards across chunk boundaries")
            #expect(fractions.last == 1.0, "\(phase) never reached 100%")
        }
    }

    @Test("a captured invalid-input run reports failure despite 'Processing completed'")
    func failureFromFixture() async throws {
        let output = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: output) }

        let runner = PSXPackagerRunner(
            executable: URL(fileURLWithPath: "/bin/true"),
            processRunner: ReplayRunner(stdout: [try Fixture.text("error-notiso9660.stdout.txt")], exitCode: 1)
        )
        let (events, outcome, path) = await drain(runner.convert(request(output: output)))

        #expect(outcome == .failed(ConversionFailure(kind: .invalidInput, message: "Volume is not ISO-9660")))
        #expect(path == nil)
        #expect(events.contains(.finished(duration: "00h 00m 00s")))
    }

    @Test("a .NET crash on stderr is reported as a crash")
    func crashFromFixture() async throws {
        let output = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: output) }

        let runner = PSXPackagerRunner(
            executable: URL(fileURLWithPath: "/bin/true"),
            processRunner: ReplayRunner(
                stdout: [try Fixture.text("error-filenotfound.stdout.txt")],
                stderr: [try Fixture.text("error-filenotfound.stderr.txt")],
                exitCode: 134
            )
        )
        let (_, outcome, _) = await drain(runner.convert(request(output: output)))

        guard case .failed(let failure) = outcome else { Issue.record("expected failure"); return }
        #expect(failure.kind == .crashed)
        #expect(failure.message.hasPrefix("Could not find file"))
    }

    // MARK: - Partial output cleanup

    @Test("a partial pbp written by a failed run is deleted")
    func partialOutputRemoved() async throws {
        let output = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: output) }

        let partial = output.appendingPathComponent("game.pbp")

        let runner = PSXPackagerRunner(
            executable: URL(fileURLWithPath: "/bin/true"),
            processRunner: ReplayRunner(
                stdout: [try Fixture.text("error-notiso9660.stdout.txt")],
                exitCode: 1,
                // Written during the run, the way psxpackager would.
                onStart: { _ = FileManager.default.createFile(
                    atPath: partial.path, contents: Data(repeating: 0, count: 1024)) }
            )
        )
        _ = await drain(runner.convert(request(output: output)))

        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }

    @Test("a pre-existing pbp this run never touched is left alone")
    func untouchedOutputSurvives() async throws {
        let output = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: output) }

        let existing = output.appendingPathComponent("game.pbp")
        #expect(FileManager.default.createFile(atPath: existing.path, contents: Data("keep me".utf8)))
        // Backdate it so it cannot be mistaken for something this run wrote.
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: existing.path)

        let runner = PSXPackagerRunner(
            executable: URL(fileURLWithPath: "/bin/true"),
            processRunner: ReplayRunner(
                stdout: [try Fixture.text("error-filenotfound.stdout.txt")],
                stderr: [try Fixture.text("error-filenotfound.stderr.txt")],
                exitCode: 134
            )
        )
        _ = await drain(runner.convert(request(output: output)))

        #expect(FileManager.default.fileExists(atPath: existing.path))
        #expect(try String(contentsOf: existing, encoding: .utf8) == "keep me")
    }

    @Test("a successful run never deletes its own output")
    func successfulOutputKept() async throws {
        let output = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: output) }

        let produced = output.appendingPathComponent("game.pbp")
        #expect(FileManager.default.createFile(atPath: produced.path, contents: Data("a real pbp".utf8)))

        let runner = PSXPackagerRunner(
            executable: URL(fileURLWithPath: "/bin/true"),
            processRunner: ReplayRunner(stdout: [try Fixture.text("convert-cue-v4.stdout.raw")], exitCode: 0)
        )
        let (_, outcome, path) = await drain(runner.convert(request(output: output)))

        #expect(outcome == .succeeded)
        #expect(path == produced)
        #expect(FileManager.default.fileExists(atPath: produced.path))
    }

    // MARK: - Cancellation

    @Test("cancelling mid-run reports cancelled and removes the partial file")
    func cancellationCleansUp() async throws {
        let output = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: output) }

        let partial = output.appendingPathComponent("game.pbp")
        let raw = try Fixture.text("cancel-sigkill-v4.stdout.raw")
        let replay = ReplayRunner(
            stdout: raw.map(String.init),
            exitCode: 143,
            chunkDelay: .milliseconds(1)
        )
        let runner = PSXPackagerRunner(executable: URL(fileURLWithPath: "/bin/true"), processRunner: replay)

        let task = Task { () -> JobOutcome? in
            var seen: JobOutcome?
            for await update in runner.convert(request(output: output)) {
                if case .event(.phase) = update {
                    // The child has started writing; simulate the partial file.
                    _ = FileManager.default.createFile(atPath: partial.path, contents: Data(repeating: 1, count: 512))
                }
                if case .finished(let result, _) = update { seen = result }
            }
            return seen
        }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        let outcome = await task.value

        #expect(!FileManager.default.fileExists(atPath: partial.path), "partial pbp survived cancellation")
        if let outcome { #expect(outcome == .cancelled) }
    }
}

@Suite("PSXPackagerLocator")
struct PSXPackagerLocatorTests {

    private func locator(overriding path: String) -> PSXPackagerLocator {
        PSXPackagerLocator(environment: [PSXPackagerLocator.environmentOverride: path])
    }

    @Test("a missing binary reports where it looked")
    func missingBinary() {
        #expect(throws: PSXPackagerLocationError.self) {
            try locator(overriding: "/nonexistent/psxpackager").locate(in: Bundle.module)
        }
    }

    /// Finding #2 from the CLI survey: the binary resolves Resources/ relative
    /// to its own directory and aborts with a .NET exception without it.
    @Test("a binary without its sibling Resources folder is rejected up front")
    func missingSupportResources() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let binary = directory.appendingPathComponent("psxpackager")
        #expect(FileManager.default.createFile(atPath: binary.path, contents: Data()))

        #expect(throws: PSXPackagerLocationError.supportResourcesMissing(
            expected: directory.appendingPathComponent("Resources", isDirectory: true))) {
            try locator(overriding: binary.path).locate(in: Bundle.module)
        }
    }

    @Test("a binary that lost its executable bit has it restored")
    func restoresExecutableBit() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let binary = directory.appendingPathComponent("psxpackager")
        #expect(FileManager.default.createFile(atPath: binary.path, contents: Data()))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: binary.path)
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("Resources"), withIntermediateDirectories: true)

        let located = try locator(overriding: binary.path).locate(in: Bundle.module)
        #expect(located == binary)
        #expect(FileManager.default.isExecutableFile(atPath: binary.path))
    }
}
