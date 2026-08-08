import Testing
import Foundation
@testable import ISOToPBPCore

/// An in-memory filesystem, so the CUE/BIN rules are tested without touching disk.
struct StubScanner: DirectoryScanning {
    var files: [String: String] = [:]
    var directories: [String: [String]] = [:]

    func isDirectory(_ url: URL) -> Bool { directories[url.path] != nil }
    func fileExists(at url: URL) -> Bool { files[url.path] != nil || directories[url.path] != nil }

    func contentsOfDirectory(at url: URL) throws -> [URL] {
        guard let children = directories[url.path] else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return children.map { URL(fileURLWithPath: $0) }
    }

    func contentsOfFile(at url: URL) throws -> String {
        guard let contents = files[url.path] else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return contents
    }
}

private func url(_ path: String) -> URL { URL(fileURLWithPath: path) }

private func cueSheet(referencing bins: [String]) -> String {
    bins.enumerated().map { index, name in
        """
        FILE "\(name)" BINARY
          TRACK \(String(format: "%02d", index + 1)) \(index == 0 ? "MODE2/2352" : "AUDIO")
            INDEX 01 00:00:00
        """
    }.joined(separator: "\n")
}

@Suite("InputResolver")
struct InputResolverTests {

    // MARK: - The cue preference rule

    @Test("dropping a bin and its cue together produces one job, on the cue")
    func cueAndBinCollapseToOneJob() {
        let scanner = StubScanner(files: [
            "/roms/game.cue": cueSheet(referencing: ["game.bin"]),
            "/roms/game.bin": "",
        ])
        let result = InputResolver(scanner: scanner).resolve([url("/roms/game.bin"), url("/roms/game.cue")])

        #expect(result.inputs.count == 1)
        #expect(result.inputs.first?.url == url("/roms/game.cue"))
        #expect(result.inputs.first?.kind == .cue)
        #expect(result.inputs.first?.warnings == [.supersededBins(count: 1)])
    }

    @Test("dropping only the bin promotes it to the sibling cue")
    func binPromotesToSiblingCue() {
        let scanner = StubScanner(files: [
            "/roms/game.cue": cueSheet(referencing: ["game.bin"]),
            "/roms/game.bin": "",
        ])
        let result = InputResolver(scanner: scanner).resolve([url("/roms/game.bin")])

        #expect(result.inputs.map(\.url) == [url("/roms/game.cue")])
        #expect(result.inputs.first?.warnings == [.supersededBins(count: 1)])
    }

    @Test("a bin with no cue anywhere is queued as itself, with a warning")
    func binWithoutCue() {
        let scanner = StubScanner(files: ["/roms/game.bin": ""])
        let result = InputResolver(scanner: scanner).resolve([url("/roms/game.bin")])

        #expect(result.inputs.map(\.kind) == [.bin])
        #expect(result.inputs.first?.warnings == [.binWithoutCue])
    }

    /// The case that name matching alone would get wrong: the audio tracks are
    /// not named after the cue, so only reading the cue finds them.
    @Test("a multi-track rip collapses every referenced bin into one cue job")
    func multiTrackRip() {
        let tracks = ["Tomb Raider (Track 1).bin", "Tomb Raider (Track 2).bin", "Tomb Raider (Track 3).bin"]
        var files = ["/roms/Tomb Raider.cue": cueSheet(referencing: tracks)]
        for track in tracks { files["/roms/\(track)"] = "" }

        let result = InputResolver(scanner: StubScanner(files: files))
            .resolve(tracks.map { url("/roms/\($0)") } + [url("/roms/Tomb Raider.cue")])

        #expect(result.inputs.count == 1)
        #expect(result.inputs.first?.url == url("/roms/Tomb Raider.cue"))
        #expect(result.inputs.first?.warnings == [.supersededBins(count: 3)])
    }

    @Test("a cue dropped alone reports no superseded bins")
    func cueAloneHasNoSupersedeWarning() {
        let scanner = StubScanner(files: [
            "/roms/game.cue": cueSheet(referencing: ["game.bin"]),
            "/roms/game.bin": "",
        ])
        let result = InputResolver(scanner: scanner).resolve([url("/roms/game.cue")])

        #expect(result.inputs.first?.warnings.isEmpty == true)
    }

    @Test("an unreadable cue still shadows its sibling bin and says so")
    func unreadableCue() {
        // The cue exists on disk but its contents cannot be read back.
        let resolver = InputResolver(scanner: StubScanner(
            files: ["/roms/game.bin": ""],
            directories: ["/roms/game.cue": []]   // exists, is not a readable file
        ))
        let result = resolver.resolve([url("/roms/game.bin")])

        #expect(result.inputs.map(\.url) == [url("/roms/game.cue")])
        #expect(result.inputs.first?.warnings.contains(.cueUnreadable) == true)
    }

    @Test("the real Alundra cue sheet parses")
    func realCueSheet() {
        let sheet = """
        FILE "Alundra - Definitive Edition v4 (USA).bin" BINARY
          TRACK 01 MODE2/2352
            INDEX 01 00:00:00
        """
        let scanner = StubScanner(files: [
            "/roms/Alundra - Definitive Edition v4 (USA).cue": sheet,
            "/roms/Alundra - Definitive Edition v4 (USA).bin": "",
        ])
        let result = InputResolver(scanner: scanner).resolve([
            url("/roms/Alundra - Definitive Edition v4 (USA).bin"),
        ])

        #expect(result.inputs.map(\.url) == [url("/roms/Alundra - Definitive Edition v4 (USA).cue")])
    }

    // MARK: - Other formats

    @Test("an iso is accepted but flagged for possible audio loss")
    func isoWarns() {
        let result = InputResolver(scanner: StubScanner(files: ["/roms/game.iso": ""]))
            .resolve([url("/roms/game.iso")])

        #expect(result.inputs.map(\.kind) == [.iso])
        #expect(result.inputs.first?.warnings == [.isoMayLoseAudioTracks])
    }

    @Test("archives are accepted without warnings")
    func archives() {
        let names = ["a.7z", "b.zip", "c.rar", "d.gz"]
        let result = InputResolver(scanner: StubScanner(files: [:]))
            .resolve(names.map { url("/roms/\($0)") })

        #expect(result.inputs.count == 4)
        #expect(result.inputs.allSatisfy { $0.kind == .archive && $0.warnings.isEmpty })
    }

    @Test("a pbp is rejected rather than silently extracted")
    func pbpRejected() {
        let result = InputResolver(scanner: StubScanner(files: ["/roms/game.pbp": ""]))
            .resolve([url("/roms/game.pbp")])

        #expect(result.inputs.isEmpty)
        #expect(result.rejected == [RejectedInput(url: url("/roms/game.pbp"),
                                                  reason: .pbpExtractionNotSupported)])
    }

    @Test("an unsupported file is rejected when dropped directly")
    func unsupportedDroppedDirectly() {
        let result = InputResolver(scanner: StubScanner(files: ["/roms/notes.txt": ""]))
            .resolve([url("/roms/notes.txt")])

        #expect(result.rejected.map(\.reason) == [.unsupportedFormat("txt")])
    }

    @Test("unsupported files swept up by a folder scan are ignored silently")
    func unsupportedInsideFolderIsQuiet() {
        let scanner = StubScanner(
            files: ["/roms/game.iso": "", "/roms/readme.txt": "", "/roms/cover.png": ""],
            directories: ["/roms": ["/roms/game.iso", "/roms/readme.txt", "/roms/cover.png"]]
        )
        let result = InputResolver(scanner: scanner).resolve([url("/roms")])

        #expect(result.inputs.map(\.kind) == [.iso])
        #expect(result.rejected.isEmpty)
    }

    // MARK: - Folders and deduplication

    @Test("a folder is scanned recursively")
    func recursiveScan() {
        let scanner = StubScanner(
            files: ["/roms/a/game1.iso": "", "/roms/b/c/game2.iso": ""],
            directories: [
                "/roms": ["/roms/a", "/roms/b"],
                "/roms/a": ["/roms/a/game1.iso"],
                "/roms/b": ["/roms/b/c"],
                "/roms/b/c": ["/roms/b/c/game2.iso"],
            ]
        )
        let result = InputResolver(scanner: scanner).resolve([url("/roms")])

        #expect(result.inputs.map(\.url) == [url("/roms/a/game1.iso"), url("/roms/b/c/game2.iso")])
    }

    @Test("a folder containing a cue and its bin yields one job")
    func folderWithCueAndBin() {
        let scanner = StubScanner(
            files: [
                "/roms/game.cue": cueSheet(referencing: ["game.bin"]),
                "/roms/game.bin": "",
            ],
            directories: ["/roms": ["/roms/game.bin", "/roms/game.cue"]]
        )
        let result = InputResolver(scanner: scanner).resolve([url("/roms")])

        #expect(result.inputs.map(\.url) == [url("/roms/game.cue")])
    }

    @Test("the same file dropped twice is queued once")
    func duplicateDrop() {
        let scanner = StubScanner(files: ["/roms/game.iso": ""])
        let result = InputResolver(scanner: scanner)
            .resolve([url("/roms/game.iso"), url("/roms/game.iso")])

        #expect(result.inputs.count == 1)
    }

    @Test("dropping a file and the folder containing it queues it once")
    func fileAndItsFolder() {
        let scanner = StubScanner(
            files: ["/roms/game.iso": ""],
            directories: ["/roms": ["/roms/game.iso"]]
        )
        let result = InputResolver(scanner: scanner).resolve([url("/roms/game.iso"), url("/roms")])

        #expect(result.inputs.count == 1)
    }

    /// Uses the real filesystem on purpose: canonicalisation only collapses
    /// /private/tmp onto /tmp for a path that actually exists, so a stub with
    /// invented paths would prove nothing.
    @Test("paths differing only by a symlinked prefix are the same job")
    func symlinkedPrefixDeduplicates() throws {
        let name = "iso-to-pbp-\(UUID().uuidString).iso"
        let visible = URL(fileURLWithPath: "/tmp").appendingPathComponent(name)
        let underlying = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(name)
        #expect(FileManager.default.createFile(atPath: visible.path, contents: Data()))
        defer { try? FileManager.default.removeItem(at: visible) }

        let result = InputResolver(scanner: FileSystemScanner()).resolve([visible, underlying])

        #expect(result.inputs.count == 1)
    }

    @Test("resolution order follows the order things were dropped")
    func preservesOrder() {
        let scanner = StubScanner(files: ["/roms/a.iso": "", "/roms/b.7z": "", "/roms/c.img": ""])
        let result = InputResolver(scanner: scanner)
            .resolve([url("/roms/c.img"), url("/roms/a.iso"), url("/roms/b.7z")])

        #expect(result.inputs.map(\.url.lastPathComponent) == ["c.img", "a.iso", "b.7z"])
    }

    @Test("nothing dropped resolves to nothing")
    func empty() {
        let result = InputResolver(scanner: StubScanner()).resolve([])
        #expect(result.inputs.isEmpty)
        #expect(result.rejected.isEmpty)
    }
}
