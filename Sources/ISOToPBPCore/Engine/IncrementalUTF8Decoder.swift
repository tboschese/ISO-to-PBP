import Foundation

/// Decodes a byte stream that arrives in arbitrary chunks.
///
/// A pipe splits wherever it likes, and PSXPackager echoes filenames — a chunk
/// boundary landing inside the two bytes of `ç` would otherwise turn into a
/// replacement character in the log. Anything that does not yet form a complete
/// scalar is held back until the bytes that finish it arrive.
struct IncrementalUTF8Decoder {
    /// The longest a UTF-8 sequence can be, and so the most we ever hold back.
    private static let maxSequenceLength = 4

    private var pending = Data()

    mutating func decode(_ data: Data) -> String {
        pending.append(data)
        guard !pending.isEmpty else { return "" }

        let bytes = [UInt8](pending)
        let boundary = Self.boundaryBeforeTruncatedSequence(in: bytes)

        // Everything up to the boundary is decoded now, lossily: a byte that is
        // malformed rather than merely truncated becomes U+FFFD and the stream
        // keeps moving, instead of one bad byte wedging the buffer forever.
        let text = String(decoding: bytes[..<boundary], as: UTF8.self)
        pending = Data(bytes[boundary...])
        return text
    }

    /// Finds where an incomplete trailing sequence begins, or the end of the
    /// buffer when the last sequence is whole.
    private static func boundaryBeforeTruncatedSequence(in bytes: [UInt8]) -> Int {
        let earliest = max(0, bytes.count - (maxSequenceLength - 1))
        var index = bytes.count - 1

        while index >= earliest {
            guard let length = sequenceLength(leadByte: bytes[index]) else {
                index -= 1   // a continuation byte; keep walking back to its lead
                continue
            }
            return bytes.count - index < length ? index : bytes.count
        }

        // No lead byte within reach: the tail is malformed, not truncated.
        return bytes.count
    }

    /// Returns nil for a continuation byte or an invalid one.
    private static func sequenceLength(leadByte: UInt8) -> Int? {
        switch leadByte {
        case 0x00...0x7F: 1
        case 0xC2...0xDF: 2
        case 0xE0...0xEF: 3
        case 0xF0...0xF4: 4
        default: nil
        }
    }

    /// Emits whatever is left when the stream closes mid-sequence.
    mutating func flush() -> String {
        guard !pending.isEmpty else { return "" }
        let text = String(decoding: pending, as: UTF8.self)
        pending.removeAll(keepingCapacity: true)
        return text
    }
}
