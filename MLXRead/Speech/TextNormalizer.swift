import Foundation

/// Result of normalizing captured selection text.
struct NormalizedText: Equatable, Sendable {
    let text: String
    let wasTruncated: Bool
    let originalLength: Int

    var isEmpty: Bool { text.isEmpty }
}

/// Deterministic text cleanup applied before chunking and synthesis.
enum TextNormalizer {

    /// Normalizes line endings, strips control characters, collapses
    /// pathological whitespace while preserving paragraph boundaries, and
    /// enforces a maximum character count (reporting truncation).
    static func normalize(_ raw: String, maximumLength: Int) -> NormalizedText {
        let originalLength = raw.count

        var text = clean(raw)

        var truncated = false
        if text.count > maximumLength {
            truncated = true
            let hardEnd = text.index(text.startIndex, offsetBy: maximumLength)
            var cut = String(text[..<hardEnd])
            // Prefer ending on a word boundary so the last audible words are whole.
            if let lastSpace = cut.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards),
               cut.distance(from: cut.startIndex, to: lastSpace.lowerBound) > maximumLength / 2 {
                cut = String(cut[..<lastSpace.lowerBound])
            }
            text = cut.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return NormalizedText(text: text, wasTruncated: truncated, originalLength: originalLength)
    }

    private static func clean(_ raw: String) -> String {
        if hasSimpleSpacing(raw) {
            return raw.hasSuffix(" ") ? String(raw.dropLast()) : raw
        }

        var text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            // Unicode separators that break sentence tokenization.
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ") // no-break space

        // Remove invisible control and formatting characters, keeping \n and \t.
        let formatting = CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{200E}\u{200F}\u{FEFF}\u{2060}")
        let controls = CharacterSet.controlCharacters
        text = String(text.unicodeScalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" { return true }
            if controls.contains(scalar) { return false }
            // Zero-width and directional formatting characters.
            if formatting.contains(scalar) {
                return false
            }
            return true
        })

        text = text.replacingOccurrences(of: "\t", with: " ")

        // Collapse horizontal whitespace runs; preserve newlines.
        text = text.replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
        // Trim spaces around line breaks.
        text = text.replacingOccurrences(of: " ?\n ?", with: "\n", options: .regularExpression)
        // Collapse 3+ newlines to a single paragraph boundary.
        text = text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Printable ASCII with isolated spaces needs at most one trailing space removed.
    private static func hasSimpleSpacing(_ raw: String) -> Bool {
        var previousWasSpace = true // Leading spaces need trimming.
        for byte in raw.utf8 {
            guard (32...126).contains(byte) else { return false }
            if byte == 32 && previousWasSpace { return false }
            previousWasSpace = byte == 32
        }
        return true
    }
}
