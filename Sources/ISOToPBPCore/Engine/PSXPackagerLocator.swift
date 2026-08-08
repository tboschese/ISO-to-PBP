import Foundation

public enum PSXPackagerLocationError: Error, Equatable, Sendable {
    case binaryMissing(searched: [URL])
    /// The CLI resolves `Resources/` relative to its own directory, not the
    /// working directory, and aborts with a .NET exception when it is absent.
    /// Catching that here turns a stack trace into a sentence.
    case supportResourcesMissing(expected: URL)
    case notExecutable(URL, underlying: String)
}

/// Finds the embedded psxpackager and makes sure it can actually run.
public struct PSXPackagerLocator: Sendable {
    /// Overrides the search entirely. Set by the integration tests, which run
    /// outside an app bundle.
    public static let environmentOverride = "PSXPACKAGER_PATH"

    private static let binaryName = "psxpackager"
    private static let supportDirectoryName = "Resources"

    /// Injected rather than read from `ProcessInfo` at the point of use, so
    /// tests never have to mutate the process environment — they run in
    /// parallel in one process, where a stray `unsetenv` reaches every suite.
    private let environment: [String: String]

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.environment = environment
    }

    public func locate(in bundle: Bundle = .main) throws -> URL {
        var searched: [URL] = []

        if let override = environment[Self.environmentOverride] {
            let url = URL(fileURLWithPath: override)
            searched.append(url)
            if FileManager.default.fileExists(atPath: url.path) {
                return try validate(url)
            }
        }

        // Contents/Resources/bin/psxpackager, alongside its own Resources/.
        let bundled = bundle.resourceURL?
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent(Self.binaryName)
        if let bundled {
            searched.append(bundled)
            if FileManager.default.fileExists(atPath: bundled.path) {
                return try validate(bundled)
            }
        }

        throw PSXPackagerLocationError.binaryMissing(searched: searched)
    }

    private func validate(_ url: URL) throws -> URL {
        let support = url.deletingLastPathComponent()
            .appendingPathComponent(Self.supportDirectoryName, isDirectory: true)
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: support.path, isDirectory: &isDirectory)
        guard exists, isDirectory.boolValue else {
            throw PSXPackagerLocationError.supportResourcesMissing(expected: support)
        }

        // Copying out of a tarball or a build script can lose the mode bit, and
        // the failure that follows is opaque.
        if !FileManager.default.isExecutableFile(atPath: url.path) {
            do {
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            } catch {
                throw PSXPackagerLocationError.notExecutable(url, underlying: error.localizedDescription)
            }
        }

        return url
    }
}
