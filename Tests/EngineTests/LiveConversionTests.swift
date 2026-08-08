import Testing
import Foundation
@testable import ISOToPBPCore

/// End-to-end against the real psxpackager and a real disc image.
///
/// Skipped unless both are provided, because neither can be committed — the
/// binary is fetched by `scripts/bundle.sh` and a PS1 rip is the user's own:
///
///     PSXPACKAGER_PATH=/path/to/psxpackager \
///     PSXPACKAGER_TEST_INPUT=/path/to/game.cue \
///     swift test --filter LiveConversion
enum LiveConversion {
    static let inputVariable = "PSXPACKAGER_TEST_INPUT"

    static var isConfigured: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment[PSXPackagerLocator.environmentOverride] != nil
            && environment[inputVariable] != nil
    }
}

@Suite("LiveConversion", .enabled(if: LiveConversion.isConfigured))
struct LiveConversionTests {

    private func makeRunner() throws -> (PSXPackagerRunner, ConversionRequest, URL) {
        let executable = try PSXPackagerLocator().locate(in: Bundle.module)
        let input = URL(fileURLWithPath: ProcessInfo.processInfo.environment[LiveConversion.inputVariable]!)
        let output = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("iso-to-pbp-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        return (
            PSXPackagerRunner(executable: executable),
            ConversionRequest(input: input, outputDirectory: output, compressionLevel: 5),
            output
        )
    }

    @Test("a real conversion produces a pbp and reports honest progress", .timeLimit(.minutes(10)))
    func realConversion() async throws {
        let (runner, request, output) = try makeRunner()
        defer { try? FileManager.default.removeItem(at: output) }

        var phases: [Phase] = []
        var fractions: [Double] = []
        var title: String?
        var outcome: JobOutcome?
        var producedPath: URL?

        for await update in runner.convert(request) {
            switch update {
            case .event(.phase(let phase)): phases.append(phase)
            case .event(.progress(_, let fraction)): fractions.append(fraction)
            case .event(.title(let value)): title = value
            case .event: break
            case .finished(let result, let path): outcome = result; producedPath = path
            }
        }

        #expect(outcome == .succeeded)
        #expect(!phases.isEmpty, "no phase was ever reported")
        #expect(fractions.contains(1.0), "progress never reached 100%")
        #expect(fractions.allSatisfy { (0.0...1.0).contains($0) })
        #expect(title != nil, "psxpackager did not report a game title")

        let produced = try #require(producedPath)
        #expect(FileManager.default.fileExists(atPath: produced.path))
        let size = try FileManager.default.attributesOfItem(atPath: produced.path)[.size] as? Int ?? 0
        #expect(size > 1_000_000, "produced pbp is implausibly small: \(size) bytes")

        // Progress must be live rather than one lump at the end.
        #expect(fractions.count > 20, "only \(fractions.count) progress updates for a whole conversion")
    }

    @Test("cancelling a real conversion stops it and leaves no partial pbp", .timeLimit(.minutes(5)))
    func realCancellation() async throws {
        let (runner, request, output) = try makeRunner()
        defer { try? FileManager.default.removeItem(at: output) }

        let task = Task {
            for await _ in runner.convert(request) {}
        }

        try await Task.sleep(for: .seconds(4))
        #expect(FileManager.default.fileExists(atPath: request.expectedOutput.path),
                "expected a partial pbp to exist before cancelling")

        task.cancel()
        await task.value

        // The consumer cancelled itself, so it cannot observe a final update —
        // the stream it was reading is exactly what got torn down. Recording
        // the cancelled status is the queue's job; the runner's contract here
        // is that nothing survives on disk. Cleanup waits for the child to die
        // under SIGTERM before deleting, so give it room.
        try await Task.sleep(for: .seconds(3))

        #expect(!FileManager.default.fileExists(atPath: request.expectedOutput.path),
                "a partial pbp survived cancellation")
    }
}
