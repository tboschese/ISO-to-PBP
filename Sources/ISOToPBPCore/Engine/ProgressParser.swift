import Foundation

/// A stage of work within one conversion. Each stage runs its own 0–100%.
public enum Phase: Equatable, Hashable, Sendable {
    case decompressing(file: String)
    case writingDisc(Int)
}

public enum ConversionEvent: Equatable, Sendable {
    case started(at: String)
    case phase(Phase)
    case progress(Phase, fraction: Double)
    case title(String)
    case info(String)
    case warning(String)
    case failure(String)
    /// The CLI printed `Processing completed`. This says nothing about success:
    /// it is printed on the failure path too. Only `resolve` decides.
    case finished(duration: String)
}

public struct ConversionFailure: Equatable, Sendable, Error {
    public enum Kind: Equatable, Sendable {
        /// The CLI ran and rejected the input, e.g. `Volume is not ISO-9660`.
        case invalidInput
        /// An unhandled .NET exception; the process aborted.
        case crashed
        /// Killed by the kernel before producing any output. On Apple Silicon
        /// this is what an unsigned or invalidly signed binary looks like.
        case launchBlocked
        case unknown(exitCode: Int32)
    }

    public var kind: Kind
    public var message: String

    public init(kind: Kind, message: String) {
        self.kind = kind
        self.message = message
    }
}

public enum JobOutcome: Equatable, Sendable {
    case succeeded
    case cancelled
    case failed(ConversionFailure)
}

public protocol ProgressParsing: Sendable {
    mutating func consume(stdout emission: TerminalLineAssembler.Emission) -> [ConversionEvent]
    mutating func consume(stderr line: String) -> [ConversionEvent]
    mutating func resolve(exitCode: Int32, cancelled: Bool) -> JobOutcome
}

/// Translates reassembled PSXPackager lines into typed events.
///
/// Pure by construction: it never touches `Process` and only ever sees strings,
/// so every branch is exercised against the captured fixtures in `Tests`.
public struct ProgressParser: ProgressParsing {
    private var currentPhase: Phase?
    private var lastFraction: Double?
    /// The CLI prints a banner and the resolved paths before any timestamped
    /// line. After `Processing started`, an unprefixed line is an error report.
    private var processingStarted = false
    private var sawAnyOutput = false
    private var domainErrors: [String] = []
    private var crashMessage: String?

    public init() {}

    // MARK: - stdout

    public mutating func consume(stdout emission: TerminalLineAssembler.Emission) -> [ConversionEvent] {
        switch emission {
        case .update(let line):
            // A line still being animated only ever carries progress worth
            // reporting; everything else waits for the commit so it is not
            // reported twice, or half-written.
            return progressEvents(from: line, requireCompleteProgress: true) ?? []
        case .commit(let line):
            return commitEvents(from: line)
        }
    }

    private mutating func commitEvents(from line: String) -> [ConversionEvent] {
        guard !line.isEmpty else { return [] }
        sawAnyOutput = true

        guard let payload = Self.stripTimestamp(line) else {
            return untimestampedEvents(from: line)
        }
        guard !payload.isEmpty else { return [] }

        if let time = payload.after("Processing started: ") {
            processingStarted = true
            return [.started(at: time)]
        }
        if let duration = payload.after("Processing completed: ") {
            return [.finished(duration: duration)]
        }
        if let title = payload.between("Using Title '", "'") {
            return [.title(title)]
        }
        // Non-nil means this is a phase line; an empty array means its state is
        // unchanged since the last update, which must stay silent rather than
        // fall through and be reported a second time as plain info.
        if let events = progressEvents(from: line) {
            return events
        }
        if let path = payload.after("Processing ") {
            return [.info("Processing \(path)")]
        }
        return [.info(payload)]
    }

    /// Lines with no `[hh:mm:ss]:` prefix. Before processing begins these are
    /// the banner and settings; afterwards they are how the CLI reports a
    /// domain error — on stdout, with exit code 1.
    private mutating func untimestampedEvents(from line: String) -> [ConversionEvent] {
        if processingStarted {
            domainErrors.append(line)
            return [.failure(line)]
        }
        if let warning = line.after("WARNING: ") {
            return [.warning(warning)]
        }
        return [.info(line)]
    }

    // MARK: - Progress

    /// Returns nil when the line carries no phase at all, and an empty array
    /// when it carries a phase whose state has not changed since last time.
    ///
    /// `requireCompleteProgress` guards lines that are still mid-write. A pipe
    /// chunk can end anywhere, including halfway through the filename, and a
    /// truncated `Decompressing file .../Alundra - Defini` is indistinguishable
    /// from a real phase. A trailing `N%` is the only self-terminating part of
    /// the line, so on an unterminated line it is the only thing worth trusting.
    private mutating func progressEvents(
        from line: String,
        requireCompleteProgress: Bool = false
    ) -> [ConversionEvent]? {
        guard let payload = Self.stripTimestamp(line) else { return nil }

        let (body, fraction) = Self.splitProgressSuffix(payload)
        if requireCompleteProgress && fraction == nil { return nil }
        guard let phase = Self.phase(from: body) else { return nil }

        var events: [ConversionEvent] = []
        if phase != currentPhase {
            currentPhase = phase
            lastFraction = nil
            events.append(.phase(phase))
        }
        if let fraction, Self.advances(fraction, past: lastFraction) {
            lastFraction = fraction
            events.append(.progress(phase, fraction: fraction))
        }
        return events
    }

    /// Both phases the CLI reports climb monotonically, so a percentage that
    /// goes backwards is a torn read — a chunk that ended between the digits of
    /// `100%` briefly leaves `19%` behind the cursor. Holding the previous
    /// value is honest; showing the tear is not.
    private static func advances(_ fraction: Double, past previous: Double?) -> Bool {
        guard let previous else { return true }
        return fraction > previous
    }

    private static func phase(from body: String) -> Phase? {
        if let file = body.after("Decompressing file ") {
            return .decompressing(file: file)
        }
        if let number = body.after("Writing Disc "), let disc = Int(number) {
            return .writingDisc(disc)
        }
        return nil
    }

    /// Splits a trailing ` - 42%` off the body, returning 0.0...1.0.
    private static func splitProgressSuffix(_ payload: String) -> (body: String, fraction: Double?) {
        guard payload.hasSuffix("%"), let separator = payload.range(of: " - ", options: .backwards) else {
            return (payload, nil)
        }
        let digits = payload[separator.upperBound...].dropLast()
        guard !digits.isEmpty, let percent = Int(digits) else { return (payload, nil) }
        return (String(payload[..<separator.lowerBound]), min(1.0, Double(percent) / 100.0))
    }

    /// `[04:52:31]: Writing Disc 1` -> `Writing Disc 1`. Present only with `-v 4`.
    private static func stripTimestamp(_ line: String) -> String? {
        let marker = "]: "
        guard line.hasPrefix("["), let end = line.range(of: marker) else { return nil }
        let stamp = line[line.index(after: line.startIndex)..<end.lowerBound]
        guard stamp.count == 8, stamp.allSatisfy({ $0.isNumber || $0 == ":" }) else { return nil }
        return String(line[end.upperBound...])
    }

    // MARK: - stderr

    public mutating func consume(stderr line: String) -> [ConversionEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        sawAnyOutput = true

        // A .NET stack trace is noise for the user; keep only the headline and
        // strip the exception type so the log reads as a sentence.
        if trimmed.hasPrefix("at ") || trimmed.hasPrefix("File name: ") { return [] }

        let message = Self.humanize(trimmed)
        if crashMessage == nil { crashMessage = message }
        return [.failure(message)]
    }

    private static func humanize(_ line: String) -> String {
        guard let rest = line.after("Unhandled exception. ") else { return line }
        guard let colon = rest.range(of: ": ") else { return rest }
        let type = rest[..<colon.lowerBound]
        // Only unwrap something that actually looks like a namespaced type.
        guard type.contains("."), !type.contains(" ") else { return rest }
        return String(rest[colon.upperBound...])
    }

    // MARK: - Outcome

    public mutating func resolve(exitCode: Int32, cancelled: Bool) -> JobOutcome {
        if cancelled { return .cancelled }

        switch exitCode {
        case 0:
            return .succeeded
        case 137, 143:
            // Signal death we did not ask for. Silence from a process that
            // never even printed its banner is the signature of the kernel
            // refusing to run it, which on Apple Silicon means the code
            // signature is missing or invalid.
            guard sawAnyOutput else {
                return .failed(ConversionFailure(
                    kind: .launchBlocked,
                    message: String(
                        localized: "psxpackager was killed by the system before it produced any output. On Apple Silicon this normally means the binary is unsigned or its signature is invalid.",
                        bundle: .module,
                        comment: "Failure message for a silent SIGKILL"
                    )
                ))
            }
            return .failed(ConversionFailure(
                kind: .unknown(exitCode: exitCode),
                message: String(localized: "psxpackager was terminated before it finished.",
                                bundle: .module,
                                comment: "Failure message for an unexpected signal death")
            ))
        case 134, 139:
            return .failed(ConversionFailure(
                kind: .crashed,
                message: crashMessage ?? String(
                    localized: "psxpackager crashed without reporting a reason.",
                    bundle: .module,
                    comment: "Failure message for a crash with no diagnostic"
                )
            ))
        default:
            let reported = domainErrors.last ?? crashMessage
            guard let reported else {
                return .failed(ConversionFailure(kind: .unknown(exitCode: exitCode),
                                                 message: String(
                                                    localized: "psxpackager exited with code \(exitCode).",
                                                    bundle: .module,
                                                    comment: "Failure message for an unrecognised exit code")))
            }
            return .failed(ConversionFailure(kind: .invalidInput, message: reported))
        }
    }
}

// MARK: - String helpers

private extension StringProtocol {
    func after(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }

    func between(_ opening: String, _ closing: String) -> String? {
        guard hasPrefix(opening), hasSuffix(closing), count >= opening.count + closing.count else { return nil }
        return String(dropFirst(opening.count).dropLast(closing.count))
    }
}
