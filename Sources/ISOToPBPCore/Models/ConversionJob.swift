import Foundation
import Observation

/// One queued conversion, and the single source of truth for its row in the UI.
@MainActor
@Observable
public final class ConversionJob: Identifiable {
    public let id = UUID()
    public let input: ResolvedInput

    public private(set) var status: JobStatus = .pending
    /// The stage the CLI is in. Each stage runs its own 0–100%, and their
    /// durations differ by an order of magnitude, so there is no honest way to
    /// combine them into one number — the UI shows the stage and its own bar.
    public private(set) var phase: Phase?
    public private(set) var fraction: Double?
    /// Read out of the CLI's own game database, when it recognises the disc.
    public private(set) var title: String?
    public private(set) var log: [LogEntry] = []

    public var displayName: String {
        title ?? input.url.deletingPathExtension().lastPathComponent
    }

    public init(input: ResolvedInput) {
        self.input = input
        for warning in input.warnings {
            log.append(LogEntry(level: .warning, message: warning.explanation))
        }
    }

    public func apply(_ event: ConversionEvent) {
        switch event {
        case .phase(let value):
            phase = value
            fraction = nil
        case .progress(let value, let amount):
            phase = value
            fraction = amount
        case .title(let value):
            title = value
            log.append(LogEntry(level: .info,
                                message: String(localized: "Title: \(value)",
                                                bundle: .module,
                                                comment: "Logged when the CLI recognises the disc")))
        case .info(let message):
            log.append(LogEntry(level: .info, message: message))
        case .warning(let message):
            log.append(LogEntry(level: .warning, message: message))
        case .failure(let message):
            log.append(LogEntry(level: .failure, message: message))
        case .started, .finished:
            break
        }
    }

    public func transition(to newStatus: JobStatus) {
        status = newStatus
        if !newStatus.isActive {
            phase = nil
            fraction = nil
        }
        if case .failed(let failure) = newStatus {
            log.append(LogEntry(level: .failure, message: failure.message))
        }
    }

    public func note(_ message: String, level: LogEntry.Level = .info) {
        log.append(LogEntry(level: level, message: message))
    }
}

extension InputWarning {
    /// Written for the log, where the user has asked for the detail.
    public var explanation: String {
        switch self {
        case .isoMayLoseAudioTracks:
            String(localized: "This is a 2048-byte/sector image, which cannot carry CD-DA. If the game uses Red Book audio tracks they will be missing.",
                   bundle: .module,
                   comment: "Logged when an .iso is queued")
        case .supersededBins(let count):
            String(localized: "Using the cue sheet instead of \(count) BIN file(s). The cue describes the track layout, and multi-bin discs are only merged when it is used.",
                   bundle: .module,
                   comment: "Logged when a cue was queued in place of the bin files it references")
        case .binWithoutCue:
            String(localized: "No cue sheet found beside this BIN. Track layout is unknown, and any other tracks of the disc will not be included.",
                   bundle: .module,
                   comment: "Logged when a lone .bin is queued")
        case .cueUnreadable:
            String(localized: "The cue sheet could not be read, so its BIN was matched by filename.",
                   bundle: .module,
                   comment: "Logged when a cue exists but its contents could not be parsed")
        }
    }
}
