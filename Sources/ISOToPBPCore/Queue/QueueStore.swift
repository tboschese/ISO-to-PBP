import Foundation
import Observation

/// The UI's view of the queue. Main-actor bound so SwiftUI can observe it
/// directly; `ConversionQueue` owns the execution and mutates this through the
/// main actor rather than the UI reaching into the queue.
@MainActor
@Observable
public final class QueueStore {
    public private(set) var jobs: [ConversionJob] = []
    public var settings: ConversionSettings
    /// Inputs the resolver turned away, surfaced once and then dismissable.
    public private(set) var rejections: [RejectedInput] = []

    public init(settings: ConversionSettings = ConversionSettings()) {
        self.settings = settings
    }

    public var hasActiveJobs: Bool {
        jobs.contains { $0.status.isActive }
    }

    public var canClearFinished: Bool {
        jobs.contains { !$0.status.isActive }
    }

    /// Returns the jobs actually added. A file already queued and not yet
    /// finished is not queued twice.
    @discardableResult
    public func add(_ resolution: ResolutionResult) -> [ConversionJob] {
        rejections = resolution.rejected

        let active = Set(jobs.filter(\.status.isActive).map(\.input.url))
        let added = resolution.inputs
            .filter { !active.contains($0.url) }
            .map(ConversionJob.init(input:))

        jobs.append(contentsOf: added)
        return added
    }

    public func job(with id: ConversionJob.ID) -> ConversionJob? {
        jobs.first { $0.id == id }
    }

    public func clearFinished() {
        jobs.removeAll { !$0.status.isActive }
    }

    public func dismissRejections() {
        rejections = []
    }
}
