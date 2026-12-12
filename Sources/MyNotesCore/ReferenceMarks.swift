import Foundation

/// Where a reference sits inside a note's text. The text holds a short mark for each one,
/// `[[ref:<id>]]`, and the editor shows a card in its place. A reference with no mark
/// (every reference made before marks existed) counts as sitting at the end of the note.
public enum ReferenceMarks {
    private static let pattern = try! NSRegularExpression(
        pattern: #"\[\[ref:([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})\]\]"#
    )

    public static func mark(_ id: UUID) -> String {
        "[[ref:\(id.uuidString)]]"
    }

    /// Every mark in the text, in order. Ranges count UTF-16 units, as NSString does.
    public static func marks(in text: String) -> [(range: NSRange, id: UUID)] {
        guard text.contains("[[ref:") else { return [] }
        let ns = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            UUID(uuidString: ns.substring(with: match.range(at: 1))).map { (match.range, $0) }
        }
    }

    public static func ids(in text: String) -> [UUID] {
        marks(in: text).map(\.id)
    }

    /// The text with each mark replaced. A mark alone on its line is replaced as a whole line, so
    /// returning nil for it removes the line; a replacement may span several lines.
    public static func replacing(in text: String, _ replacement: (UUID) -> String?) -> String {
        let found = marks(in: text)
        guard !found.isEmpty else { return text }
        let ns = text as NSString
        var out = ""
        var cursor = 0
        for (range, id) in found {
            let line = ns.lineRange(for: range)
            let alone = ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines) == ns.substring(with: range)
            let new = replacement(id)
            if alone, line.location >= cursor {
                out += ns.substring(with: NSRange(location: cursor, length: line.location - cursor))
                if let new { out += new + (NSMaxRange(line) < ns.length || ns.substring(with: line).hasSuffix("\n") ? "\n" : "") }
                cursor = NSMaxRange(line)
            } else {
                out += ns.substring(with: NSRange(location: cursor, length: range.location - cursor))
                out += new ?? ""
                cursor = NSMaxRange(range)
            }
        }
        out += ns.substring(from: cursor)
        return out
    }

    /// The text as the person wrote it, without any marks.
    public static func strip(_ text: String) -> String {
        replacing(in: text) { _ in nil }
    }

    /// The text with a mark added at the end for each reference that has none.
    public static func placing(_ references: [Reference], in text: String) -> String {
        guard !references.isEmpty else { return text }
        let present = Set(ids(in: text))
        let missing = references.filter { !present.contains($0.id) }
        guard !missing.isEmpty else { return text }
        var out = text
        if !out.isEmpty, !out.hasSuffix("\n") { out += "\n" }
        out += missing.map { mark($0.id) }.joined(separator: "\n")
        return out
    }
}

public extension Note {
    /// The text with a mark for every reference: what the editor shows, cards and all.
    var placedText: String {
        ReferenceMarks.placing(references, in: text)
    }

    /// The text alone, without the marks that say where references sit.
    var plainText: String {
        ReferenceMarks.strip(text)
    }
}
