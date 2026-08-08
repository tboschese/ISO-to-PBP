import Testing
import Foundation
@testable import ISOToPBPCore

/// A converter with no process behind it, so queue behaviour is tested
/// deterministically rather than by racing a real conversion.
private final class FakeConverter: Converting, @unchecked Sendable {
    struct Script: Sendable {
        var events: [ConversionEvent] = []
        var outcome: JobOutcome = .succeeded
        var producesOutput = true
        var holdUntilCancelled = false
    }

    private let lock = NSLock()
    private var _started: [URL] = []
    private var _concurrent = 0
    private var _peakConcurrent = 0
    var script: Script

    var started: [URL] { lock.withLock { _started } }
    var peakConcurrent: Int { lock.withLock { _peakConcurrent } }

    init(script: Script = Script()) {
        self.script = script
    }

    func convert(_ request: ConversionRequest) -> AsyncStream<ConversionUpdate> {
        lock.withLock {
            _started.append(request.input)
            _concurrent += 1
            _peakConcurrent = max(_peakConcurrent, _concurrent)
        }
        let script = self.script
        let output = request.expectedOutput

        return AsyncStream { continuation in
            let task = Task {
                defer { lock.withLock { _concurrent -= 1 } }
                for event in script.events {
                    continuation.yield(.event(event))
                    await Task.yield()
                }
                if script.holdUntilCancelled {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                    continuation.finish()
                    return
                }
                continuation.yield(.finished(script.outcome, output: script.producesOutput ? output : nil))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private func input(_ path: String, kind: InputKind = .cue, warnings: [InputWarning] = []) -> ResolvedInput {
    ResolvedInput(url: URL(fileURLWithPath: path), kind: kind, warnings: warnings)
}

private func resolution(_ inputs: [ResolvedInput], rejected: [RejectedInput] = []) -> ResolutionResult {
    ResolutionResult(inputs: inputs, rejected: rejected)
}

/// Waits for a main-actor condition, so tests do not depend on fixed sleeps.
@MainActor
private func eventually(
    _ description: String,
    timeout: Duration = .seconds(5),
    _ condition: @MainActor () -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("timed out waiting for \(description)")
}

@Suite("ConversionQueue")
struct ConversionQueueTests {

    @Test("a queued job runs and records where the output went")
    func successfulJob() async throws {
        let store = await QueueStore()
        let converter = FakeConverter()
        let queue = ConversionQueue(store: store, converter: converter)

        await queue.enqueue(resolution([input("/roms/game.cue")]))
        try await eventually("the job to succeed") { store.jobs.first?.status.isActive == false }

        let job = try #require(await store.jobs.first)
        guard case .succeeded(let output) = await job.status else {
            Issue.record("expected success, got \(await job.status)")
            return
        }
        #expect(output.lastPathComponent == "game.pbp")
    }

    @Test("events from the converter land on the job")
    func eventsApplied() async throws {
        let store = await QueueStore()
        let converter = FakeConverter(script: .init(events: [
            .title("Example Game"),
            .phase(.writingDisc(1)),
            .progress(.writingDisc(1), fraction: 0.5),
            .warning("something to note"),
        ]))
        let queue = ConversionQueue(store: store, converter: converter)

        await queue.enqueue(resolution([input("/roms/game.cue")]))
        try await eventually("the job to finish") { store.jobs.first?.status.isActive == false }

        let job = try #require(await store.jobs.first)
        #expect(await job.title == "Example Game")
        #expect(await job.displayName == "Example Game")
        #expect(await job.log.contains { $0.level == .warning && $0.message == "something to note" })
        // Progress is cleared once the job is no longer active.
        #expect(await job.fraction == nil)
    }

    @Test("input warnings are logged before the job even starts")
    func warningsLoggedUpFront() async throws {
        let store = await QueueStore()
        let job = await ConversionJob(input: input("/roms/game.iso", kind: .iso,
                                                   warnings: [.isoMayLoseAudioTracks]))
        #expect(await job.log.count == 1)
        #expect(await job.log.first?.level == .warning)
        #expect(await job.log.first?.message.contains("CD-DA") == true)
        _ = store
    }

    @Test("the default queue runs one conversion at a time")
    func serialByDefault() async throws {
        let store = await QueueStore()
        let converter = FakeConverter(script: .init(events: (0..<5).map {
            .progress(.writingDisc(1), fraction: Double($0) / 5)
        }))
        let queue = ConversionQueue(store: store, converter: converter)

        await queue.enqueue(resolution([
            input("/roms/a.cue"), input("/roms/b.cue"), input("/roms/c.cue"),
        ]))
        try await eventually("all three to finish") {
            store.jobs.count == 3 && store.jobs.allSatisfy { !$0.status.isActive }
        }

        #expect(converter.peakConcurrent == 1)
        #expect(converter.started.map(\.lastPathComponent) == ["a.cue", "b.cue", "c.cue"])
    }

    @Test("a higher concurrency limit is honoured")
    func parallelWhenConfigured() async throws {
        let store = await QueueStore()
        let converter = FakeConverter(script: .init(events: (0..<20).map {
            .progress(.writingDisc(1), fraction: Double($0) / 20)
        }))
        let queue = ConversionQueue(store: store, converter: converter, maxConcurrent: 3)

        await queue.enqueue(resolution((0..<6).map { input("/roms/\($0).cue") }))
        try await eventually("all six to finish") {
            store.jobs.count == 6 && store.jobs.allSatisfy { !$0.status.isActive }
        }

        #expect(converter.peakConcurrent > 1)
        #expect(converter.peakConcurrent <= 3)
    }

    // MARK: - Deduplication

    @Test("the same file cannot be queued twice while it is still active")
    func duplicateWhileActive() async throws {
        let store = await QueueStore()
        let converter = FakeConverter(script: .init(holdUntilCancelled: true))
        let queue = ConversionQueue(store: store, converter: converter)

        await queue.enqueue(resolution([input("/roms/game.cue")]))
        try await eventually("the job to start") { store.jobs.first?.status == .running }
        await queue.enqueue(resolution([input("/roms/game.cue")]))

        #expect(await store.jobs.count == 1)
        await queue.cancelAll()
    }

    @Test("a file can be queued again once its earlier job has finished")
    func requeueAfterFinishing() async throws {
        let store = await QueueStore()
        let queue = ConversionQueue(store: store, converter: FakeConverter())

        await queue.enqueue(resolution([input("/roms/game.cue")]))
        try await eventually("the first run to finish") { store.jobs.first?.status.isActive == false }
        await queue.enqueue(resolution([input("/roms/game.cue")]))

        #expect(await store.jobs.count == 2)
    }

    // MARK: - Cancellation

    @Test("cancelling a running job marks it cancelled")
    func cancelRunning() async throws {
        let store = await QueueStore()
        let converter = FakeConverter(script: .init(holdUntilCancelled: true))
        let queue = ConversionQueue(store: store, converter: converter)

        await queue.enqueue(resolution([input("/roms/game.cue")]))
        try await eventually("the job to start") { store.jobs.first?.status == .running }

        let id = try #require(await store.jobs.first?.id)
        await queue.cancel(id)
        try await eventually("the job to be cancelled") { store.jobs.first?.status == .cancelled }
    }

    @Test("cancelling a job that has not started skips it without running it")
    func cancelPending() async throws {
        let store = await QueueStore()
        let converter = FakeConverter(script: .init(holdUntilCancelled: true))
        let queue = ConversionQueue(store: store, converter: converter)

        await queue.enqueue(resolution([input("/roms/first.cue"), input("/roms/second.cue")]))
        try await eventually("the first job to start") { store.jobs.first?.status == .running }

        let second = try #require(await store.jobs.last?.id)
        await queue.cancel(second)

        #expect(await store.jobs.last?.status == .cancelled)
        #expect(!converter.started.map(\.lastPathComponent).contains("second.cue"))

        await queue.cancelAll()
    }

    @Test("cancel all clears both running and waiting jobs")
    func cancelEverything() async throws {
        let store = await QueueStore()
        let converter = FakeConverter(script: .init(holdUntilCancelled: true))
        let queue = ConversionQueue(store: store, converter: converter)

        await queue.enqueue(resolution((0..<4).map { input("/roms/\($0).cue") }))
        try await eventually("the first job to start") { store.jobs.first?.status == .running }

        await queue.cancelAll()
        try await eventually("everything to settle") {
            store.jobs.allSatisfy { $0.status == .cancelled }
        }
        #expect(await store.hasActiveJobs == false)
    }

    // MARK: - Failure

    @Test("a converter failure is recorded with its message")
    func failurePropagates() async throws {
        let store = await QueueStore()
        let failure = ConversionFailure(kind: .invalidInput, message: "Volume is not ISO-9660")
        let converter = FakeConverter(script: .init(outcome: .failed(failure), producesOutput: false))
        let queue = ConversionQueue(store: store, converter: converter)

        await queue.enqueue(resolution([input("/roms/game.bin", kind: .bin)]))
        try await eventually("the job to fail") { store.jobs.first?.status.isActive == false }

        #expect(await store.jobs.first?.status == .failed(failure))
        #expect(await store.jobs.first?.log.contains { $0.message == "Volume is not ISO-9660" } == true)
    }

    /// Success with nothing on disk is a lie, and treating it as success would
    /// leave a green row pointing at a file that is not there.
    @Test("success without an output file is treated as a failure")
    func successWithoutOutputIsFailure() async throws {
        let store = await QueueStore()
        let converter = FakeConverter(script: .init(outcome: .succeeded, producesOutput: false))
        let queue = ConversionQueue(store: store, converter: converter)

        await queue.enqueue(resolution([input("/roms/game.cue")]))
        try await eventually("the job to settle") { store.jobs.first?.status.isActive == false }

        guard case .failed = await store.jobs.first?.status else {
            Issue.record("expected failure, got \(String(describing: await store.jobs.first?.status))")
            return
        }
    }

    // MARK: - Store

    @Test("finished jobs can be cleared while active ones stay")
    func clearFinished() async throws {
        let store = await QueueStore()
        let converter = FakeConverter()
        let queue = ConversionQueue(store: store, converter: converter)

        await queue.enqueue(resolution([input("/roms/done.cue")]))
        try await eventually("the job to finish") { store.jobs.first?.status.isActive == false }

        await MainActor.run {
            #expect(store.canClearFinished)
            store.clearFinished()
            #expect(store.jobs.isEmpty)
        }
    }

    @Test("rejected inputs are surfaced and can be dismissed")
    func rejectionsSurfaced() async throws {
        let store = await QueueStore()
        let rejected = RejectedInput(url: URL(fileURLWithPath: "/roms/game.pbp"),
                                     reason: .pbpExtractionNotSupported)
        let queue = ConversionQueue(store: store, converter: FakeConverter())

        await queue.enqueue(resolution([], rejected: [rejected]))

        await MainActor.run {
            #expect(store.rejections == [rejected])
            store.dismissRejections()
            #expect(store.rejections.isEmpty)
        }
    }

    @Test("the output directory defaults to the input's own folder")
    func defaultDestination() {
        let settings = ConversionSettings()
        #expect(settings.destination(for: URL(fileURLWithPath: "/roms/sub/game.cue")).path == "/roms/sub")

        let pinned = ConversionSettings(outputDirectory: URL(fileURLWithPath: "/out"))
        #expect(pinned.destination(for: URL(fileURLWithPath: "/roms/sub/game.cue")).path == "/out")
    }
}
