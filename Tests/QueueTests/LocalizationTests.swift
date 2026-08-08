import Testing
import Foundation

/// Guards the String Catalogs themselves.
///
/// A missing translation is a cosmetic bug, but a format specifier that
/// disagrees between languages is a crash: Foundation reads arguments off the
/// stack according to the translated string, not the source one.
@Suite("Localization")
struct LocalizationTests {

    static let languages = ["en", "pt-BR"]

    /// Walks up from this file rather than using Bundle.module: the catalogs
    /// are deliberately excluded from the target's resources.
    static var catalogs: [(name: String, url: URL)] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // QueueTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // package root
        return ["ISOToPBPCore", "ISOToPBP"].map {
            ($0, root.appendingPathComponent("Sources/\($0)/Localizable.xcstrings"))
        }
    }

    private func strings(in url: URL) throws -> [String: [String: String]] {
        let data = try Data(contentsOf: url)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let strings = json?["strings"] as? [String: Any] ?? [:]

        return strings.compactMapValues { entry in
            let localizations = (entry as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
            return localizations.compactMapValues { value in
                ((value as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
            }
        }
    }

    /// `%@`, `%lld`, `%1$@` … in the order the format string uses them.
    private func specifiers(in format: String) -> [String] {
        var found: [String] = []
        var iterator = format.startIndex

        while let percent = format[iterator...].firstIndex(of: "%") {
            var cursor = format.index(after: percent)
            guard cursor < format.endIndex else { break }
            if format[cursor] == "%" {   // an escaped literal percent
                iterator = format.index(after: cursor)
                continue
            }
            var token = "%"
            while cursor < format.endIndex, !"@dfsux".contains(format[cursor]) {
                token.append(format[cursor])
                cursor = format.index(after: cursor)
            }
            if cursor < format.endIndex {
                token.append(format[cursor])
                cursor = format.index(after: cursor)
            }
            found.append(token)
            iterator = cursor
        }
        return found
    }

    @Test("every catalog exists and is not empty", arguments: LocalizationTests.catalogs.map(\.name))
    func catalogsExist(name: String) throws {
        let url = try #require(Self.catalogs.first { $0.name == name }?.url)
        #expect(FileManager.default.fileExists(atPath: url.path), "missing catalog for \(name)")
        #expect(try !strings(in: url).isEmpty)
    }

    @Test("every string is translated into every supported language",
          arguments: LocalizationTests.catalogs.map(\.name))
    func noMissingTranslations(name: String) throws {
        let url = try #require(Self.catalogs.first { $0.name == name }?.url)

        for (key, localizations) in try strings(in: url) {
            for language in Self.languages {
                let value = localizations[language]
                #expect(value != nil, "\(name): \"\(key)\" has no \(language) translation")
                #expect(value?.isEmpty == false, "\(name): \"\(key)\" is empty in \(language)")
            }
        }
    }

    @Test("format specifiers agree across languages",
          arguments: LocalizationTests.catalogs.map(\.name))
    func specifiersMatch(name: String) throws {
        let url = try #require(Self.catalogs.first { $0.name == name }?.url)

        for (key, localizations) in try strings(in: url) {
            let expected = specifiers(in: key).sorted()
            for language in Self.languages {
                guard let translation = localizations[language] else { continue }
                let actual = specifiers(in: translation).sorted()
                #expect(actual == expected,
                        "\(name)/\(language): \"\(key)\" expects \(expected) but has \(actual)")
            }
        }
    }

    /// A translation that reorders its arguments must number them, or the
    /// values land in the wrong slots.
    @Test("translations that reorder arguments use positional specifiers",
          arguments: LocalizationTests.catalogs.map(\.name))
    func reorderingUsesPositionalSpecifiers(name: String) throws {
        let url = try #require(Self.catalogs.first { $0.name == name }?.url)

        for (key, localizations) in try strings(in: url) {
            let source = specifiers(in: key)
            guard source.count > 1 else { continue }

            for language in Self.languages {
                guard let translation = localizations[language] else { continue }
                let translated = specifiers(in: translation)
                guard translated != source else { continue }
                #expect(translated.allSatisfy { $0.contains("$") },
                        "\(name)/\(language): \"\(key)\" reorders arguments without positional specifiers")
            }
        }
    }
}
