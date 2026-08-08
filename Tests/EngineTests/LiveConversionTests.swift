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

    /// A PBP is a header of eight little-endian offsets into one file. Checking
    /// it is what separates "something was written" from "a PSP can boot this":
    /// a truncated or misassembled conversion still leaves a plausible 340 MB
    /// on disk.
    struct PBP {
        static let sectionNames = ["PARAM.SFO", "ICON0.PNG", "ICON1.PMF", "PIC0.PNG",
                                   "PIC1.PNG", "SND0.AT3", "DATA.PSP", "DATA.PSAR"]

        let magic: [UInt8]
        let offsets: [UInt32]
        let size: Int

        init(contentsOf url: URL) throws {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }

            let header = try handle.read(upToCount: 40) ?? Data()
            size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) as? Int ?? 0
            magic = Array(header.prefix(4))
            offsets = stride(from: 8, to: 40, by: 4).map { start in
                header[start..<start + 4].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            }
        }

        var hasPBPMagic: Bool { magic == [0x00, 0x50, 0x42, 0x50] }   // \0PBP
        var offsetsAreOrdered: Bool { offsets == offsets.sorted() }
        var offsetsAreInBounds: Bool { (offsets.last.map(Int.init) ?? .max) < size }

        /// The PS1 image itself, and by far the largest section.
        var discImageSize: Int { size - Int(offsets.last ?? 0) }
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

        // Not just "a file appeared": a structurally valid PBP.
        let pbp = try LiveConversion.PBP(contentsOf: produced)
        #expect(pbp.hasPBPMagic, "missing the \\0PBP signature")
        #expect(pbp.offsetsAreOrdered, "section offsets are out of order: \(pbp.offsets)")
        #expect(pbp.offsetsAreInBounds, "a section starts past the end of the file")
        #expect(pbp.discImageSize > 1_000_000,
                "DATA.PSAR holds only \(pbp.discImageSize) bytes")

        // Progress must be live rather than one lump at the end.
        #expect(fractions.count > 20, "only \(fractions.count) progress updates for a whole conversion")
    }

    /// The queue and the real CLI have only ever been tested apart: the queue
    /// against a fake converter, the runner against the real binary. This is
    /// the seam between them.
    @Test("the queue drives a real conversion to a valid PBP", .timeLimit(.minutes(10)))
    func realConversionThroughTheQueue() async throws {
        let executable = try PSXPackagerLocator().locate(in: Bundle.module)
        let input = URL(fileURLWithPath: ProcessInfo.processInfo.environment[LiveConversion.inputVariable]!)
        let output = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("iso-to-pbp-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: output) }

        let store = await QueueStore(settings: ConversionSettings(compressionLevel: 5,
                                                                  outputDirectory: output))
        let queue = ConversionQueue(store: store,
                                    converter: PSXPackagerRunner(executable: executable))

        let resolved = InputResolver().resolve([input])
        #expect(resolved.inputs.count == 1, "the resolver did not produce exactly one job")
        await queue.enqueue(resolved)

        let deadline = ContinuousClock.now + .seconds(400)
        while await store.hasActiveJobs, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }

        let job = try #require(await store.jobs.first)
        guard case .succeeded(let produced) = await job.status else {
            Issue.record("expected success, got \(await job.status)")
            return
        }

        #expect(await job.title != nil, "the queue lost the title event")
        #expect(await job.fraction == nil, "progress should be cleared once a job settles")
        #expect(await job.log.isEmpty == false)

        let pbp = try LiveConversion.PBP(contentsOf: produced)
        #expect(pbp.hasPBPMagic)
        #expect(pbp.offsetsAreOrdered)
        #expect(pbp.discImageSize > 1_000_000)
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
