import Foundation

/// Reassembles a byte stream that animates in place into discrete logical lines.
///
/// PSXPackager renders progress by overwriting the current line rather than
/// emitting a line per update: it writes `0%`, backs up over it with `\b`, then
/// writes `1%`, and so on. A single conversion phase produced 14,889 bytes with
/// no newline at all — a naive split on `\n` would surface one enormous line
/// once the phase was already over.
///
/// So this models the one thing a terminal does that we actually need: a cursor
/// into the current line. `\b` moves it back, `\r` returns it to the start, and
/// writing a character overwrites whatever sits under it.
public struct TerminalLineAssembler: Sendable {
    public enum Emission: Equatable, Sendable {
        /// The current line changed but has not been terminated yet.
        case update(String)
        /// A `\n` terminated the line.
        case commit(String)
    }

    /// Scalars, not `Character`s: Swift treats CRLF as a single grapheme
    /// cluster, so iterating characters would hide both the `\r` and the `\n`
    /// inside one value that matches neither.
    private var line: [Unicode.Scalar] = []
    private var cursor: Int = 0

    public init() {}

    /// Feeds a chunk and returns what changed.
    ///
    /// A chunk usually carries hundreds of in-place progress updates. Rather
    /// than emitting one `.update` per intermediate state, this collapses them
    /// into a single `.update` holding the line as it stands once the whole
    /// chunk is applied — which is both the only state worth rendering and a
    /// natural throttle for the UI.
    public mutating func consume(_ chunk: String) -> [Emission] {
        guard !chunk.isEmpty else { return [] }

        var emissions: [Emission] = []
        var dirty = false

        for scalar in chunk.unicodeScalars {
            switch scalar {
            case "\n":
                emissions.append(.commit(Self.render(line)))
                line.removeAll(keepingCapacity: true)
                cursor = 0
                dirty = false
            case "\r":
                cursor = 0
            case "\u{08}":
                cursor = max(0, cursor - 1)
            default:
                if cursor < line.count {
                    line[cursor] = scalar
                } else {
                    line.append(scalar)
                }
                cursor += 1
                dirty = true
            }
        }

        if dirty {
            emissions.append(.update(Self.render(line)))
        }
        return emissions
    }

    private static func render(_ scalars: [Unicode.Scalar]) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// Commits whatever is left when the stream ends without a trailing newline.
    public mutating func flush() -> [Emission] {
        guard !line.isEmpty else { return [] }
        let remainder = Self.render(line)
        line.removeAll(keepingCapacity: true)
        cursor = 0
        return [.commit(remainder)]
    }
}
