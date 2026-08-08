import Foundation

public struct ConversionSettings: Equatable, Sendable {
    public static let defaultCompressionLevel = 5

    public var compressionLevel: Int
    /// nil means "write beside the input", which is the default.
    public var outputDirectory: URL?

    public init(compressionLevel: Int = defaultCompressionLevel, outputDirectory: URL? = nil) {
        self.compressionLevel = compressionLevel
        self.outputDirectory = outputDirectory
    }

    public func destination(for input: URL) -> URL {
        outputDirectory ?? input.deletingLastPathComponent()
    }
}

public struct LogEntry: Identifiable, Equatable, Sendable {
    public enum Level: Equatable, Sendable { case info, warning, failure }

    public let id = UUID()
    public let level: Level
    public let message: String

    public init(level: Level, message: String) {
        self.level = level
        self.message = message
    }
}

public enum JobStatus: Equatable, Sendable {
    case pending
    case running
    /// The stop signal has been sent but the child has not died yet.
    case cancelling
    case succeeded(output: URL)
    case failed(ConversionFailure)
    case cancelled

    public var isActive: Bool {
        switch self {
        case .pending, .running, .cancelling: true
        case .succeeded, .failed, .cancelled: false
        }
    }
}
