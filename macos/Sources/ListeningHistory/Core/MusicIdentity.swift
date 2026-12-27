import Foundation

// MARK: - Identity normalization

/// Shared display/identity helpers for detail pages. Identity matching folds
/// case, diacritics and width and collapses whitespace, but display strings are
/// preserved exactly as recorded (trimmed). Missing labels never become links.
enum MusicIdentity {
    static func display(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func normalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folded = FormatSupport.fold(trimmed.precomposedStringWithCanonicalMapping)
        let collapsed = folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }
}
