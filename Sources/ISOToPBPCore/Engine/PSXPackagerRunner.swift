import Foundation

public struct ConversionRequest: Equatable, Sendable {
    public var input: URL
    public var outputDirectory: URL
    public var compressionLevel: Int

    public init(input: URL, outputDirectory: URL, compressionLevel: Int) {
        self.input = input
        self.outputDirectory = outputDirectory
        self.compressionLevel = compressionLevel
    }

    /// PSXPackager names the output after the input's base name, which is also
    /// how we know which file to clean up if the run is cancelled.
    public var expectedOutput: URL {
        outputDirectory
            .appendingPathComponent(input.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("pbp")
    }
}

public enum ConversionUpdate: Sendable {
    case event(ConversionEvent)
    case finished(JobOutcome, output: URL?)
}

public protocol Converting: Sendable {
    func convert(_ request: ConversionRequest) -> AsyncStream<ConversionUpdate>
}

/// Drives one psxpackager run and turns it into typed updates.
public struct PSXPackagerRunner: Converting {
    /// Compression is clamped rather than validated: the CLI accepts 0–9 and
    /// there is no sensible failure for a slider that cannot leave the range.
    public static let compressionRange = 0...9

    private let executable: URL
    private let processRunner: any ProcessRunning

    public init(executable: URL, processRunner: any ProcessRunning = ProcessRunner()) {
        self.executable = executable
        self.processRunner = processRunner
    }

    public static func arguments(for request: ConversionRequest) -> [String] {
        [
            "-i", request.input.path,
            "-o", request.outputDirectory.path,
            "-l", String(request.compressionLevel.clamped(to: compressionRange)),
            "-x",          // overwrite instead of blocking on a confirmation prompt
            "-v", "4",     // all messages, with timestamps to anchor parsing
        ]
    }

    public func convert(_ request: ConversionRequest) -> AsyncStream<ConversionUpdate> {
        AsyncStream { continuation in
            let task = Task {
                await run(request, into: continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(
        _ request: ConversionRequest,
        into continuation: AsyncStream<ConversionUpdate>.Continuation
    ) async {
        let output = request.expectedOutput
        let previous = OutputSnapshot(of: output)

        var assembler = TerminalLineAssembler()
        var parser = ProgressParser()
        var exitCode: Int32?
        var launchFailure: String?

        func emit(_ events: [ConversionEvent]) {
            for event in events { continuation.yield(.event(event)) }
        }

        do {
            let stream = processRunner.stream(
                executable: executable,
                arguments: Self.arguments(for: request)
            )
            for try await event in stream {
                switch event {
                case .stdout(let chunk):
                    emit(assembler.consume(chunk).flatMap { parser.consume(stdout: $0) })
                case .stderr(let chunk):
                    emit(chunk.split(whereSeparator: \.isNewline).flatMap { parser.consume(stderr: String($0)) })
                case .exited(let code):
                    exitCode = code
                }
            }
            emit(assembler.flush().flatMap { parser.consume(stdout: $0) })
        } catch {
            // Falling through rather than returning: a launch that failed
            // partway can still have left a partial file, and cleanup below is
            // the only thing that removes it.
            launchFailure = error.localizedDescription
            emit([.failure(error.localizedDescription)])
        }

        let cancelled = Task.isCancelled
        let outcome: JobOutcome = if let launchFailure, !cancelled {
            .failed(ConversionFailure(kind: .unknown(exitCode: -1), message: launchFailure))
        } else {
            parser.resolve(exitCode: exitCode ?? -1, cancelled: cancelled)
        }

        guard outcome != .succeeded else {
            continuation.yield(.finished(outcome, output: output))
            return
        }

        // A half-written PBP is indistinguishable from a good one in the
        // Finder, so it must not survive. Only remove what this run actually
        // wrote — a pre-existing file we never touched stays.
        let removed = await Self.discardPartialOutput(output, against: previous, wasCancelled: cancelled)
        emit(removed.map { [.info(String(localized: "Removed the incomplete file at \($0.lastPathComponent)",
                                         bundle: .module,
                                         comment: "Logged after deleting a partial PBP"))] } ?? [])
        continuation.yield(.finished(outcome, output: nil))
    }

    /// Detached on purpose. Cancellation is exactly when this matters most, and
    /// a cancelled task cannot sleep — but the child needs a moment to die
    /// under SIGTERM, or SIGKILL after it, before its output is safe to remove.
    private static func discardPartialOutput(
        _ output: URL,
        against snapshot: OutputSnapshot,
        wasCancelled: Bool
    ) async -> URL? {
        guard wasCancelled else { return snapshot.discardIfWrittenByThisRun(output) }
        return await Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(1200))
            return snapshot.discardIfWrittenByThisRun(output)
        }.value
    }
}

/// Remembers just enough about the destination to tell a partial write from a
/// file that was already sitting there.
private struct OutputSnapshot: Sendable {
    private let existed: Bool
    private let modifiedAt: Date?
    private let startedAt: Date

    init(of url: URL) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        existed = attributes != nil
        modifiedAt = attributes?[.modificationDate] as? Date
        startedAt = Date()
    }

    /// Returns the URL it deleted, or nil if it left the file alone.
    func discardIfWrittenByThisRun(_ url: URL) -> URL? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        if existed {
            let current = attributes[.modificationDate] as? Date
            // Untouched since before we launched: not ours to delete.
            guard current != modifiedAt, (current ?? .distantPast) >= startedAt.addingTimeInterval(-1) else {
                return nil
            }
        }
        do {
            try FileManager.default.removeItem(at: url)
            return url
        } catch {
            return nil
        }
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
