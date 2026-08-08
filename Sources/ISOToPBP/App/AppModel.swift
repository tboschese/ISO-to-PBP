import Foundation
import Observation
import ISOToPBPCore

/// Owns the queue and translates window events into queue operations.
@MainActor
@Observable
final class AppModel {
    let store: QueueStore

    /// Set when the embedded CLI could not be found or is unusable. The window
    /// says so plainly instead of failing once per dropped file.
    private(set) var startupFailure: String?

    private let resolver = InputResolver()
    private var queue: ConversionQueue?

    init() {
        let store = QueueStore()
        self.store = store

        do {
            let executable = try PSXPackagerLocator().locate()
            queue = ConversionQueue(store: store, converter: PSXPackagerRunner(executable: executable))
        } catch {
            startupFailure = Self.describe(error)
        }
    }

    var isReady: Bool { queue != nil }

    func accept(_ urls: [URL]) {
        guard let queue else { return }
        let resolution = resolver.resolve(urls)
        Task { await queue.enqueue(resolution) }
    }

    func cancel(_ id: ConversionJob.ID) {
        guard let queue else { return }
        Task { await queue.cancel(id) }
    }

    func cancelAll() {
        guard let queue else { return }
        Task { await queue.cancelAll() }
    }

    private static func describe(_ error: any Error) -> String {
        guard let error = error as? PSXPackagerLocationError else { return error.localizedDescription }
        return switch error {
        case .binaryMissing(let searched):
            String(
                localized: "The psxpackager tool is missing from this app. Looked in: \(searched.map(\.path).joined(separator: ", "))",
                comment: "Shown when the bundled CLI cannot be found at launch"
            )
        case .supportResourcesMissing(let expected):
            String(
                localized: "The psxpackager tool is incomplete: its Resources folder is missing from \(expected.path).",
                comment: "Shown when the CLI's sibling Resources folder is absent"
            )
        case .notExecutable(let url, let underlying):
            String(
                localized: "The psxpackager tool at \(url.path) could not be made executable: \(underlying)",
                comment: "Shown when the executable bit could not be restored"
            )
        }
    }
}
