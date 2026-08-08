import Testing
import Foundation
@testable import ISOToPBPCore

@Suite("ProgressParser")
struct ProgressParserTests {

    /// Drives the real pipeline: raw bytes -> assembler -> parser.
    private func events(fromStdout raw: String) -> [ConversionEvent] {
        var assembler = TerminalLineAssembler()
        var parser = ProgressParser()
        return (assembler.consume(raw) + assembler.flush()).flatMap { parser.consume(stdout: $0) }
    }

    private func events(fromStderr raw: String) -> [ConversionEvent] {
        var parser = ProgressParser()
        return raw.split(separator: "\n", omittingEmptySubsequences: false)
            .flatMap { parser.consume(stderr: String($0)) }
    }

    // MARK: - Line shapes

    @Test("timestamped progress yields a phase then a fraction")
    func phaseAndProgress() {
        let result = events(fromStdout: "[04:52:31]: Writing Disc 1 - 0%\u{08}\u{08}50%\n")
        #expect(result == [.phase(.writingDisc(1)), .progress(.writingDisc(1), fraction: 0.5)])
    }

    @Test("a phase is announced once, not on every progress tick")
    func phaseAnnouncedOnce() {
        var assembler = TerminalLineAssembler()
        var parser = ProgressParser()
        var result: [ConversionEvent] = []
        for chunk in ["[04:52:31]: Writing Disc 1 - 10%", "\u{08}\u{08}\u{08}20%", "\u{08}\u{08}\u{08}30%\n"] {
            result += assembler.consume(chunk).flatMap { parser.consume(stdout: $0) }
        }
        #expect(result == [
            .phase(.writingDisc(1)),
            .progress(.writingDisc(1), fraction: 0.1),
            .progress(.writingDisc(1), fraction: 0.2),
            .progress(.writingDisc(1), fraction: 0.3),
        ])
    }

    @Test("an unchanged percentage is not re-reported when the line commits")
    func noDuplicateOnCommit() {
        var assembler = TerminalLineAssembler()
        var parser = ProgressParser()
        var result: [ConversionEvent] = []
        for chunk in ["[04:52:31]: Writing Disc 1 - 100%", "\n"] {
            result += assembler.consume(chunk).flatMap { parser.consume(stdout: $0) }
        }
        #expect(result == [.phase(.writingDisc(1)), .progress(.writingDisc(1), fraction: 1.0)])
    }

    @Test("a decompression phase without any percentage still reports the phase")
    func phaseWithoutProgress() {
        let result = events(fromStdout: "[04:50:56]: Decompressing file game.cue\n")
        #expect(result == [.phase(.decompressing(file: "game.cue"))])
    }

    @Test("filenames containing a hyphen are not mistaken for a progress suffix")
    func hyphenInFilename() {
        let result = events(fromStdout: "[04:51:59]: Decompressing file World-Map - 25%\n")
        #expect(result == [
            .phase(.decompressing(file: "World-Map")),
            .progress(.decompressing(file: "World-Map"), fraction: 0.25),
        ])
    }

    @Test("the game title is extracted from its quotes")
    func title() {
        let result = events(fromStdout: "[04:52:31]: Using Title 'Alundra - Definitive Edition v4 (USA)'\n")
        #expect(result == [.title("Alundra - Definitive Edition v4 (USA)")])
    }

    @Test("the banner warning is classified as a warning")
    func warning() {
        let result = events(fromStdout: "WARNING: You have chosen to overwrite all files in the output directory!\n")
        #expect(result == [.warning("You have chosen to overwrite all files in the output directory!")])
    }

    @Test("a bracketed line that is not a timestamp is not treated as one")
    func notATimestamp() {
        let result = events(fromStdout: "[not a stamp]: hello\n")
        #expect(result == [.info("[not a stamp]: hello")])
    }

    // MARK: - Success, and the lie in the middle of it

    @Test("a real .cue conversion parses end to end")
    func realCueConversion() throws {
        let result = events(fromStdout: try Fixture.text("convert-cue-v4.stdout.raw"))

        #expect(result.contains(.title("Alundra - Definitive Edition v4 (USA)")))
        #expect(result.contains(.phase(.writingDisc(1))))
        #expect(result.contains(.progress(.writingDisc(1), fraction: 1.0)))
        #expect(result.contains(.finished(duration: "00h 00m 17s")))
        #expect(!result.contains { if case .failure = $0 { true } else { false } })
    }

    @Test("a real 7z conversion reports all five phases in order")
    func realSevenZipConversion() throws {
        let result = events(fromStdout: try Fixture.text("convert-7z-v4.stdout.raw"))

        let phases = result.compactMap { if case .phase(let phase) = $0 { phase } else { nil } }
        #expect(phases == [
            .decompressing(file: "Alundra - Definitive Edition v4 (USA)/Alundra - Definitive Edition v4 (USA).bin"),
            .decompressing(file: "Alundra - Definitive Edition v4 (USA)/Alundra - Definitive Edition v4 (USA).cue"),
            .decompressing(file: "README.txt"),
            .decompressing(file: "World-Map.png"),
            .writingDisc(1),
        ])
        #expect(result.contains(.finished(duration: "00h 02m 24s")))
    }

    @Test("every phase reports a monotonic 0...1 progression")
    func progressIsMonotonicAndBounded() throws {
        let result = events(fromStdout: try Fixture.text("convert-7z-v4.stdout.raw"))

        var seen: [Phase: [Double]] = [:]
        for case .progress(let phase, let fraction) in result {
            #expect(fraction >= 0.0 && fraction <= 1.0)
            seen[phase, default: []].append(fraction)
        }
        #expect(seen.count == 5)
        for (phase, fractions) in seen {
            #expect(fractions == fractions.sorted(), "\(phase) went backwards")
            #expect(fractions.last == 1.0, "\(phase) never reached 100%")
            #expect(fractions == Array(Set(fractions)).sorted(), "\(phase) repeated a value")
        }
    }

    /// The whole reason `resolve` exists.
    @Test("'Processing completed' on a failing run is not success")
    func completedIsNotSuccess() throws {
        var assembler = TerminalLineAssembler()
        var parser = ProgressParser()
        let raw = try Fixture.text("error-notiso9660.stdout.txt")
        let result = (assembler.consume(raw) + assembler.flush()).flatMap { parser.consume(stdout: $0) }

        #expect(result.contains(.finished(duration: "00h 00m 00s")))
        #expect(result.contains(.failure("Volume is not ISO-9660")))
        #expect(parser.resolve(exitCode: 1, cancelled: false)
                == .failed(ConversionFailure(kind: .invalidInput, message: "Volume is not ISO-9660")))
    }

    // MARK: - Failure channels

    @Test("a .NET stack trace collapses to one readable sentence")
    func dotNetException() throws {
        let result = events(fromStderr: try Fixture.text("error-filenotfound.stderr.txt"))
        #expect(result == [.failure("Could not find file '/private/tmp/claude-501/-Users-thiagoboschese-Documents-ISO-to-PBP/5258b392-3b7a-4a9d-8d97-208efbaafd81/scratchpad/nope.cue'.")])
    }

    @Test("a missing input resolves as a crash, not as invalid input")
    func missingInputOutcome() throws {
        var parser = ProgressParser()
        for line in try Fixture.text("error-filenotfound.stderr.txt").split(separator: "\n") {
            _ = parser.consume(stderr: String(line))
        }
        let outcome = parser.resolve(exitCode: 134, cancelled: false)
        guard case .failed(let failure) = outcome else { Issue.record("expected failure"); return }
        #expect(failure.kind == .crashed)
        #expect(failure.message.hasPrefix("Could not find file"))
    }

    @Test("exit 0 is the only thing that means success")
    func successOutcome() {
        var parser = ProgressParser()
        #expect(parser.resolve(exitCode: 0, cancelled: false) == .succeeded)
    }

    @Test("cancellation wins over whatever exit code the signal produced")
    func cancelledOutcome() {
        for code in [Int32(143), 137, 0, 1] {
            var parser = ProgressParser()
            #expect(parser.resolve(exitCode: code, cancelled: true) == .cancelled)
        }
    }

    /// Finding #1 from the CLI survey, turned into a diagnostic: an unsigned
    /// binary on Apple Silicon dies silently with 137 and no output at all.
    @Test("a silent SIGKILL is reported as a code-signing problem")
    func unsignedBinaryDiagnostic() {
        var parser = ProgressParser()
        let outcome = parser.resolve(exitCode: 137, cancelled: false)
        guard case .failed(let failure) = outcome else { Issue.record("expected failure"); return }
        #expect(failure.kind == .launchBlocked)
        #expect(failure.message.contains("unsigned"))
    }

    @Test("a SIGKILL after real output is not blamed on the signature")
    func killedMidRunIsNotASigningProblem() throws {
        var assembler = TerminalLineAssembler()
        var parser = ProgressParser()
        let raw = try Fixture.text("cancel-sigkill-v4.stdout.raw")
        _ = (assembler.consume(raw) + assembler.flush()).flatMap { parser.consume(stdout: $0) }

        let outcome = parser.resolve(exitCode: 137, cancelled: false)
        guard case .failed(let failure) = outcome else { Issue.record("expected failure"); return }
        #expect(failure.kind == .unknown(exitCode: 137))
    }

    @Test("truncated output leaves the last phase mid-progress rather than complete")
    func truncatedRun() throws {
        let result = events(fromStdout: try Fixture.text("cancel-sigkill-v4.stdout.raw"))
        #expect(!result.contains { if case .finished = $0 { true } else { false } })

        let fractions = result.compactMap { if case .progress(_, let f) = $0 { f } else { nil } }
        #expect(fractions.last == 0.61)
    }
}
