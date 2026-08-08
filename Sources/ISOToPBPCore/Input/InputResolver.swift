import Foundation

public enum InputKind: String, Equatable, Hashable, Sendable {
    case cue, bin, iso, img, archive
}

public enum InputWarning: Equatable, Hashable, Sendable {
    /// A 2048-byte/sector image cannot carry CD-DA, so games with Red Book
    /// audio tracks come out silent. Accepted, but the user should know.
    case isoMayLoseAudioTracks
    /// This cue was queued instead of the .bin files it references.
    case supersededBins(count: Int)
    /// A .bin with no cue beside it. Track layout is unknown, and a multi-track
    /// rip converted from one of its .bin files loses every other track.
    case binWithoutCue
    /// The cue could not be read, so its .bin files were matched by name only.
    case cueUnreadable
}

public enum RejectionReason: Equatable, Hashable, Sendable {
    /// Feeding a .pbp back to the CLI extracts it to BIN+CUE. That is the
    /// reverse of this app's job and is out of scope for v1.
    case pbpExtractionNotSupported
    case unsupportedFormat(String)
}

public struct ResolvedInput: Equatable, Hashable, Sendable, Identifiable {
    public let url: URL
    public let kind: InputKind
    public let warnings: [InputWarning]

    public var id: URL { url }

    public init(url: URL, kind: InputKind, warnings: [InputWarning] = []) {
        self.url = url
        self.kind = kind
        self.warnings = warnings
    }
}

public struct RejectedInput: Equatable, Hashable, Sendable {
    public let url: URL
    public let reason: RejectionReason
}

public struct ResolutionResult: Equatable, Sendable {
    public var inputs: [ResolvedInput]
    public var rejected: [RejectedInput]
}

public protocol DirectoryScanning: Sendable {
    func isDirectory(_ url: URL) -> Bool
    func fileExists(at url: URL) -> Bool
    func contentsOfDirectory(at url: URL) throws -> [URL]
    func contentsOfFile(at url: URL) throws -> String
}

/// Turns whatever was dropped on the window into a deduplicated job list.
///
/// The one rule that matters: prefer the cue sheet. A PS1 rip is 2352-byte
/// sectors with the track layout described by the cue; converting from a .bin
/// alone drops CD-DA audio, and on a multi-track rip it drops every track but
/// one, because PSXPackager only merges multi-bin discs when handed the cue.
public struct InputResolver: Sendable {
    private static let archiveExtensions: Set<String> = ["7z", "zip", "rar", "gz"]

    private let scanner: any DirectoryScanning

    public init(scanner: any DirectoryScanning = FileSystemScanner()) {
        self.scanner = scanner
    }

    public func resolve(_ dropped: [URL]) -> ResolutionResult {
        var candidates: [URL] = []
        var rejected: [RejectedInput] = []
        var seen: Set<URL> = []

        for url in expand(dropped) {
            let canonical = Self.canonical(url)
            guard seen.insert(canonical).inserted else { continue }

            switch url.pathExtension.lowercased() {
            case "cue", "bin", "iso", "img":
                candidates.append(url)
            case let ext where Self.archiveExtensions.contains(ext):
                candidates.append(url)
            case "pbp":
                rejected.append(RejectedInput(url: url, reason: .pbpExtractionNotSupported))
            case let ext:
                // Folder scans sweep up readmes and cover art; only complain
                // about things the user pointed at directly.
                if dropped.contains(where: { Self.canonical($0) == canonical }) {
                    rejected.append(RejectedInput(url: url, reason: .unsupportedFormat(ext)))
                }
            }
        }

        return ResolutionResult(inputs: applyCuePreference(to: candidates), rejected: rejected)
    }

    // MARK: - Expansion

    private func expand(_ urls: [URL]) -> [URL] {
        var expanded: [URL] = []
        for url in urls {
            guard scanner.isDirectory(url) else {
                expanded.append(url)
                continue
            }
            expanded.append(contentsOf: descend(into: url))
        }
        return expanded
    }

    private func descend(into directory: URL) -> [URL] {
        guard let entries = try? scanner.contentsOfDirectory(at: directory) else { return [] }
        return entries
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            .flatMap { scanner.isDirectory($0) ? descend(into: $0) : [$0] }
    }

    // MARK: - Cue preference

    private func applyCuePreference(to candidates: [URL]) -> [ResolvedInput] {
        let droppedBins = candidates.filter { $0.pathExtension.lowercased() == "bin" }
        let droppedBinSet = Set(droppedBins.map(Self.canonical))

        // A .bin the user dropped without its cue still yields to a cue sitting
        // beside it on disk, so those count as cues for the rest of this pass.
        var impliedCueForBin: [URL: URL] = [:]
        for bin in droppedBins {
            if let sibling = siblingCue(for: bin) {
                impliedCueForBin[Self.canonical(bin)] = sibling
            }
        }

        var cues = candidates.filter { $0.pathExtension.lowercased() == "cue" }
        for cue in impliedCueForBin.values where !cues.contains(where: { Self.canonical($0) == Self.canonical(cue) }) {
            cues.append(cue)
        }

        var claimedBins: Set<URL> = []
        var unreadableCues: Set<URL> = []
        var supersededCount: [URL: Int] = [:]

        for cue in cues {
            let referenced = binsReferenced(by: cue, unreadable: &unreadableCues).map(Self.canonical)
            claimedBins.formUnion(referenced)
            // Only bins that were actually going to be queued were superseded;
            // the other tracks of a multi-track rip were never jobs to begin with.
            supersededCount[Self.canonical(cue)] = referenced.filter(droppedBinSet.contains).count
        }

        func resolvedCue(_ cue: URL) -> ResolvedInput {
            var warnings: [InputWarning] = []
            if let count = supersededCount[Self.canonical(cue)], count > 0 {
                warnings.append(.supersededBins(count: count))
            }
            if unreadableCues.contains(Self.canonical(cue)) {
                warnings.append(.cueUnreadable)
            }
            return ResolvedInput(url: cue, kind: .cue, warnings: warnings)
        }

        var results: [ResolvedInput] = []
        for url in candidates {
            switch url.pathExtension.lowercased() {
            case "cue":
                results.append(resolvedCue(url))

            case "bin":
                // Emitted at the position of the bin it replaces, so the queue
                // keeps the order things were dropped in.
                if let implied = impliedCueForBin[Self.canonical(url)] {
                    results.append(resolvedCue(implied))
                    continue
                }
                if claimedBins.contains(Self.canonical(url)) { continue }
                results.append(ResolvedInput(url: url, kind: .bin, warnings: [.binWithoutCue]))

            case "iso":
                results.append(ResolvedInput(url: url, kind: .iso, warnings: [.isoMayLoseAudioTracks]))

            case "img":
                results.append(ResolvedInput(url: url, kind: .img))

            default:
                results.append(ResolvedInput(url: url, kind: .archive))
            }
        }

        return Self.deduplicated(results)
    }

    /// Parses `FILE "name.bin" BINARY` entries, resolved against the cue's own
    /// directory. A multi-track rip lists one per track.
    private func binsReferenced(by cue: URL, unreadable: inout Set<URL>) -> [URL] {
        guard let text = try? scanner.contentsOfFile(at: cue) else {
            unreadable.insert(Self.canonical(cue))
            return siblingBin(for: cue).map { [$0] } ?? []
        }

        let directory = cue.deletingLastPathComponent()
        var referenced: [URL] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.uppercased().hasPrefix("FILE ") else { continue }
            guard let name = Self.quotedName(in: trimmed) else { continue }
            referenced.append(directory.appendingPathComponent(name))
        }

        // A cue that parsed but named nothing we can find still shadows the
        // .bin sitting next to it.
        if referenced.isEmpty, let sibling = siblingBin(for: cue) {
            referenced.append(sibling)
        }
        return referenced
    }

    private static func quotedName(in line: String) -> String? {
        guard let opening = line.firstIndex(of: "\""),
              let closing = line.lastIndex(of: "\""),
              opening < closing
        else { return nil }
        let name = String(line[line.index(after: opening)..<closing])
        return name.isEmpty ? nil : name
    }

    private func siblingCue(for bin: URL) -> URL? {
        let candidate = bin.deletingPathExtension().appendingPathExtension("cue")
        return scanner.fileExists(at: candidate) ? candidate : nil
    }

    private func siblingBin(for cue: URL) -> URL? {
        let candidate = cue.deletingPathExtension().appendingPathExtension("bin")
        return scanner.fileExists(at: candidate) ? candidate : nil
    }

    // MARK: - Deduplication

    private static func deduplicated(_ inputs: [ResolvedInput]) -> [ResolvedInput] {
        var seen: Set<URL> = []
        var unique: [ResolvedInput] = []
        for input in inputs where seen.insert(canonical(input.url)).inserted {
            unique.append(input)
        }
        return unique
    }

    /// Identity for deduplication. `/tmp` and `/private/tmp` are the same file.
    static func canonical(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }
}

public struct FileSystemScanner: DirectoryScanning {
    public init() {}

    public func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }

    public func fileExists(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    public func contentsOfDirectory(at url: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
    }

    public func contentsOfFile(at url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return String(decoding: data, as: UTF8.self)
    }
}
