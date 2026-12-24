import Foundation

public enum InspirationTextParser {
    /// Checking whether the editor has something to save should not build
    /// a second copy of the entire document or split it into lines.
    static func hasContent(_ text: String) -> Bool {
        let whitespace = CharacterSet.whitespacesAndNewlines
        return text.unicodeScalars.contains { !whitespace.contains($0) }
    }

    public static func parse(_ text: String) -> ParsedInspiration? {
        guard hasContent(text) else { return nil }

        let lines = text.components(separatedBy: "\n")
        let firstLine = lines.first ?? ""
        let title = String(firstLine.prefix(30))
        let body = lines.count == 1
            ? text
            : lines.dropFirst().joined(separator: "\n")

        return ParsedInspiration(title: title, body: body, originalText: text)
    }
}
