import Foundation

/// Runs queued conversions, at most `maxConcurrent` at a time.
///
/// The default of one is deliberate. A conversion saturates both a CPU core and
/// the disk — the measured 539 MB rip spent 18 seconds pegged at 99% CPU — so
/// running several only makes each one slower while the queue takes just as
/// long overall.
public actor ConversionQueue {
    public static let defaultMaxConcurrent = 1

    private let store: QueueStore
    private let converter: any Converting
    private let maxConcurrent: Int

    private var waiting: [ConversionJob.ID] = []
    private var running: [ConversionJob.ID: Task<Void, Never>] = [:]
    private var cancelling: Set<ConversionJob.ID> = []

    public init(
        store: QueueStore,
        converter: any Converting,
        maxConcurrent: Int = defaultMaxConcurrent
    ) {
        self.store = store
        self.converter = converter
        self.maxConcurrent = max(1, maxConcurrent)
    }

    public func enqueue(_ resolution: ResolutionResult) async {
        let added = await store.add(resolution)
        waiting.append(contentsOf: added.map(\.id))
        await pump()
    }

    public func cancel(_ id: ConversionJob.ID) async {
        if let index = waiting.firstIndex(of: id) {
            waiting.remove(at: index)
            await finish(id, as: .cancelled)
            return
        }
        guard let task = running[id] else { return }
        cancelling.insert(id)
        if let job = await store.job(with: id) {
            await MainActor.run { job.transition(to: .cancelling) }
        }
        task.cancel()
    }

    public func cancelAll() async {
        let pending = waiting
        waiting.removeAll()
        for id in pending { await finish(id, as: .cancelled) }
        for id in running.keys { await cancel(id) }
    }

    // MARK: - Scheduling

    private func pump() async {
        while running.count < maxConcurrent, !waiting.isEmpty {
            let id = waiting.removeFirst()
            guard let job = await store.job(with: id) else { continue }

            let request = await MainActor.run {
                job.transition(to: .running)
                return ConversionRequest(
                    input: job.input.url,
                    outputDirectory: store.settings.destination(for: job.input.url),
                    compressionLevel: store.settings.compressionLevel
                )
            }
            running[id] = Task { [weak self] in
                await self?.execute(id, request: request)
            }
        }
    }

    private func execute(_ id: ConversionJob.ID, request: ConversionRequest) async {
        guard let job = await store.job(with: id) else { return }

        var outcome: JobOutcome?
        var produced: URL?

        for await update in converter.convert(request) {
            switch update {
            case .event(let event):
                await MainActor.run { job.apply(event) }
            case .finished(let result, let output):
                outcome = result
                produced = output
            }
        }

        // A cancelled consumer never sees the closing update — the stream it
        // was reading is what got torn down — so the queue, which asked for the
        // cancellation, is what records it.
        let resolved: JobStatus = if cancelling.contains(id) {
            .cancelled
        } else {
            switch outcome {
            case .succeeded where produced != nil: .succeeded(output: produced!)
            case .succeeded:
                .failed(ConversionFailure(kind: .unknown(exitCode: 0),
                                          message: String(
                                            localized: "psxpackager reported success but wrote no file.",
                                            bundle: .module,
                                            comment: "Failure message when the CLI claims success with no output")))
            case .cancelled: .cancelled
            case .failed(let failure): .failed(failure)
            case nil: .cancelled
            }
        }

        await finish(id, as: resolved)
    }

    private func finish(_ id: ConversionJob.ID, as status: JobStatus) async {
        running[id] = nil
        cancelling.remove(id)
        if let job = await store.job(with: id) {
            await MainActor.run { job.transition(to: status) }
        }
        await pump()
    }
}
