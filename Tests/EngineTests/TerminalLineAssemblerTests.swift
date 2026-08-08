import Testing
import Foundation
@testable import ISOToPBPCore

@Suite("TerminalLineAssembler")
struct TerminalLineAssemblerTests {

    @Test("plain lines commit on newline")
    func plainLines() {
        var assembler = TerminalLineAssembler()
        #expect(assembler.consume("hello\nworld\n") == [.commit("hello"), .commit("world")])
    }

    @Test("an unterminated line reports as an update, not a commit")
    func unterminatedLine() {
        var assembler = TerminalLineAssembler()
        #expect(assembler.consume("partial") == [.update("partial")])
        #expect(assembler.consume(" more\n") == [.commit("partial more")])
    }

    @Test("backspace erases the character behind the cursor")
    func backspaceErases() {
        var assembler = TerminalLineAssembler()
        #expect(assembler.consume("abc\u{08}\u{08}X") == [.update("aXc")])
    }

    /// The exact byte pattern PSXPackager emits for single-digit percentages.
    @Test("two-digit progress overwrites in place")
    func progressOverwriteSameWidth() {
        var assembler = TerminalLineAssembler()
        let emissions = assembler.consume("Writing Disc 1 - 0%\u{08}\u{08}1%\u{08}\u{08}2%")
        #expect(emissions == [.update("Writing Disc 1 - 2%")])
    }

    /// The 9% -> 10% transition widens the number, so the trailing `%` is
    /// appended past the old end of the line rather than overwritten.
    @Test("progress widening from 9% to 10% does not corrupt the line")
    func progressWidens() {
        var assembler = TerminalLineAssembler()
        let emissions = assembler.consume("Decompressing - 9%\u{08}\u{08}10%")
        #expect(emissions == [.update("Decompressing - 10%")])
    }

    @Test("100% repeated with four backspaces stays 100%")
    func progressAtHundred() {
        var assembler = TerminalLineAssembler()
        let emissions = assembler.consume("f - 100%\u{08}\u{08}\u{08}\u{08}100%")
        #expect(emissions == [.update("f - 100%")])
    }

    @Test("hundreds of in-place updates collapse to a single emission per chunk")
    func collapsesToOneUpdatePerChunk() {
        var assembler = TerminalLineAssembler()
        var chunk = "Writing Disc 1 - "
        for percent in 0...100 {
            if percent > 0 { chunk += String(repeating: "\u{08}", count: "\(percent - 1)%".count) }
            chunk += "\(percent)%"
        }
        let emissions = assembler.consume(chunk)
        #expect(emissions == [.update("Writing Disc 1 - 100%")])
    }

    @Test("carriage return returns the cursor to column zero")
    func carriageReturn() {
        var assembler = TerminalLineAssembler()
        #expect(assembler.consume("[04:54:31]: \r\n") == [.commit("[04:54:31]: ")])
    }

    @Test("CRLF terminates a line without leaving a stray return")
    func crlfBanner() {
        var assembler = TerminalLineAssembler()
        #expect(assembler.consume("PSXPackager v1.6.2 by RupertAvery\r\n")
                == [.commit("PSXPackager v1.6.2 by RupertAvery")])
    }

    @Test("chunk boundaries falling mid-escape do not corrupt the line")
    func splitAcrossChunks() {
        var assembler = TerminalLineAssembler()
        _ = assembler.consume("Writing Disc 1 - 9%\u{08}")
        _ = assembler.consume("\u{08}1")
        #expect(assembler.consume("0%\n") == [.commit("Writing Disc 1 - 10%")])
    }

    @Test("backspace at column zero is a no-op rather than a crash")
    func backspaceUnderflow() {
        var assembler = TerminalLineAssembler()
        #expect(assembler.consume("\u{08}\u{08}\u{08}ok") == [.update("ok")])
    }

    @Test("flush commits a trailing line that never got a newline")
    func flushTrailing() {
        var assembler = TerminalLineAssembler()
        _ = assembler.consume("dangling")
        #expect(assembler.flush() == [.commit("dangling")])
        #expect(assembler.flush() == [])
    }

    // MARK: - Against the real captured output

    @Test("real 7z conversion output reassembles into its 16 newline-terminated lines")
    func realSevenZipFixture() throws {
        let raw = try Fixture.text("convert-7z-v4.stdout.raw")
        var assembler = TerminalLineAssembler()
        let committed = (assembler.consume(raw) + assembler.flush()).compactMap { emission -> String? in
            if case .commit(let line) = emission { return line }
            return nil
        }

        #expect(committed.count == 16)
        #expect(committed.first == "PSXPackager v1.6.2 by RupertAvery")
        #expect(committed.last == "[04:52:48]: Processing completed: 00h 02m 24s")

        // The 14,889-byte decompression phase must collapse to a clean 100%.
        let decompressBin = try #require(committed.first { $0.contains(".bin") && $0.contains("Decompressing") })
        #expect(decompressBin.hasSuffix("- 100%"))
        #expect(!decompressBin.contains("\u{08}"))

        let writingDisc = try #require(committed.first { $0.contains("Writing Disc") })
        #expect(writingDisc == "[04:52:31]: Writing Disc 1 - 100%")
    }

    @Test("no reassembled line retains a control character")
    func realFixturesAreCleanOfControlCharacters() throws {
        for name in ["convert-7z-v4.stdout.raw", "convert-cue-v4.stdout.raw", "cancel-sigkill-v4.stdout.raw"] {
            let raw = try Fixture.text(name)
            var assembler = TerminalLineAssembler()
            for emission in assembler.consume(raw) + assembler.flush() {
                let line = switch emission {
                case .update(let text), .commit(let text): text
                }
                // Scalar-level, because `line.contains("\r")` is blind to a
                // `\r` that Swift folded into a CRLF grapheme cluster.
                #expect(!line.unicodeScalars.contains("\u{08}"), "backspace survived in \(name)")
                #expect(!line.unicodeScalars.contains("\r"), "carriage return survived in \(name)")
                #expect(!line.unicodeScalars.contains("\n"), "newline survived in \(name)")
            }
        }
    }
}

enum Fixture {
    static func text(_ name: String) throws -> String {
        let url = try #require(
            Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil),
            "missing fixture \(name)"
        )
        let data = try Data(contentsOf: url)
        return String(decoding: data, as: UTF8.self)
    }
}
