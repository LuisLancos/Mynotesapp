import AppKit

/// Turns what other apps copy (rich text from Word or Pages, HTML from Claude, a browser or Excel, tabbed
/// text from a spreadsheet, Markdown) into Markdown for a note: headings, bold, italics, strikethrough,
/// links, lists, code and tables stay what they were. And the other way: a note's Markdown as HTML and
/// rich text for other apps.
public enum PastedText {
    /// Markdown for HTML. Nil when it has no formatting worth keeping, so the plain text is pasted as before.
    public static func markdown(html: Data, maxWidth: Int? = nil) -> String? {
        guard let attributed = try? NSAttributedString(data: html, options: [
                  .documentType: NSAttributedString.DocumentType.html,
                  .characterEncoding: String.Encoding.utf8.rawValue,
              ], documentAttributes: nil)
        else { return nil }
        return markdown(rich: attributed, maxWidth: maxWidth)
    }

    /// Markdown for rich text (RTF). Nil when it has no formatting worth keeping.
    public static func markdown(rtf: Data, maxWidth: Int? = nil) -> String? {
        guard let attributed = try? NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        else { return nil }
        return markdown(rich: attributed, maxWidth: maxWidth)
    }

    /// Plain text that is a table: Markdown tables, laid out neatly, or lines with tabs between cells.
    /// Nil when there is no table in it.
    public static func markdown(plain: String, maxWidth: Int? = nil) -> String? {
        let lines = plain.components(separatedBy: "\n")
        if !MarkdownTable.blocks(in: lines).isEmpty {
            return MarkdownTable.tidyingTables(in: plain, maxWidth: maxWidth)
        }
        return MarkdownTable.fromTabSeparated(plain)?.markdown(maxWidth: maxWidth)
    }

    /// Markdown for rich text: tables become Markdown tables, and the writing keeps its headings, lists, bold,
    /// italics, strikethrough, links and code. Nil when nothing in it needs Markdown (then the plain text is
    /// pasted as it is), or when all of it is in a fixed-width font, as code and terminal output are.
    public static func markdown(rich: NSAttributedString, maxWidth: Int? = nil) -> String? {
        let ns = rich.string as NSString
        guard ns.length > 0, !isAllFixedWidth(rich) else { return nil }

        let bodySize = typicalFontSize(of: rich)
        var out: [String] = []
        var table: (id: ObjectIdentifier, cells: [Int: [Int: [String]]])?
        var lastWasItem = false

        func finishTable() {
            guard let current = table else { return }
            table = nil
            let rowNumbers = current.cells.keys.sorted()
            let columns = (current.cells.values.flatMap(\.keys).max() ?? 0) + 1
            let rows = rowNumbers.map { r in (0..<columns).map { c in (current.cells[r]?[c] ?? []).joined(separator: "\n") } }
            // A row of nothing but empty cells says nothing.
            let kept = rows.filter { $0.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
            guard !kept.isEmpty else { return }
            if let last = out.last, !last.isEmpty { out.append("") }
            out.append(MarkdownTable(cells: kept).markdown(maxWidth: maxWidth))
            out.append("")
        }

        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in
            let style = rich.attribute(.paragraphStyle, at: min(range.location, ns.length - 1), effectiveRange: nil) as? NSParagraphStyle
            if let block = style?.textBlocks.first(where: { $0 is NSTextTableBlock }) as? NSTextTableBlock {
                let id = ObjectIdentifier(block.table)
                if table?.id != id {
                    finishTable()
                    table = (id, [:])
                }
                let text = plainText(rich, range)
                table?.cells[block.startingRow, default: [:]][block.startingColumn, default: []].append(text)
                return
            }
            finishTable()
            let written = line(rich, range, style: style, bodySize: bodySize)
            // Paragraphs are kept apart by an empty line, as Markdown needs; the items of a list are not.
            let isItem = !(style?.textLists.isEmpty ?? true)
            if !written.isEmpty, let last = out.last, !last.isEmpty, !(isItem && lastWasItem) { out.append("") }
            out.append(written)
            if !written.isEmpty { lastWasItem = isItem }
        }
        finishTable()

        // No more than one empty line in a row, none at the ends.
        var lines: [String] = []
        for line in out {
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if blank, lines.last?.isEmpty ?? true { continue }
            lines.append(blank ? "" : line)
        }
        while lines.last == "" { lines.removeLast() }
        let result = lines.joined(separator: "\n")
        // Nothing gained over the plain text: let it paste as it always has.
        let plain = rich.string.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let mine = result.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return plain == mine ? nil : result
    }

    /// Whether every letter is in a fixed-width font: code from an editor, or a terminal.
    private static func isAllFixedWidth(_ rich: NSAttributedString) -> Bool {
        var fixed = true
        let ns = rich.string as NSString
        rich.enumerateAttribute(.font, in: NSRange(location: 0, length: rich.length)) { value, run, stop in
            guard !ns.substring(with: run).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if !((value as? NSFont)?.isFixedPitch ?? false) {
                fixed = false
                stop.pointee = true
            }
        }
        return fixed
    }

    // MARK: Pieces

    /// The words of a table cell: links kept, no other marks.
    private static func plainText(_ rich: NSAttributedString, _ range: NSRange) -> String {
        var text = ""
        rich.enumerateAttribute(.link, in: range) { value, run, _ in
            let words = (rich.string as NSString).substring(with: run)
            if let url = (value as? URL)?.absoluteString ?? (value as? String), !words.trimmingCharacters(in: .whitespaces).isEmpty {
                text += "[\(words.trimmingCharacters(in: .whitespaces))](\(url))"
            } else {
                text += words
            }
        }
        return text.replacingOccurrences(of: "\u{2028}", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One paragraph outside a table, as a line of Markdown.
    private static func line(_ rich: NSAttributedString, _ range: NSRange, style: NSParagraphStyle?, bodySize: CGFloat) -> String {
        let ns = rich.string as NSString
        guard range.length > 0, !ns.substring(with: range).trimmingCharacters(in: .whitespaces).isEmpty else { return "" }
        var text = ""
        var allBold = true
        var biggest: CGFloat = 0
        rich.enumerateAttributes(in: range) { attributes, run, _ in
            var words = ns.substring(with: run).replacingOccurrences(of: "\u{2028}", with: " ")
            let font = attributes[.font] as? NSFont
            let traits = font?.fontDescriptor.symbolicTraits ?? []
            biggest = max(biggest, font?.pointSize ?? 0)
            let trimmed = words.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, !traits.contains(.bold) { allBold = false }
            if let link = attributes[.link], !trimmed.isEmpty {
                let url = (link as? URL)?.absoluteString ?? "\(link)"
                words = words.replacingOccurrences(of: trimmed, with: "[\(trimmed)](\(url))")
            } else if !trimmed.isEmpty, font?.isFixedPitch == true {
                words = words.replacingOccurrences(of: trimmed, with: "`" + trimmed + "`")
            } else if !trimmed.isEmpty {
                var mark = traits.contains(.bold) && traits.contains(.italic) ? "***" : traits.contains(.bold) ? "**" : traits.contains(.italic) ? "*" : ""
                if (attributes[.strikethroughStyle] as? Int ?? 0) != 0 { mark += "~~" }
                if !mark.isEmpty {
                    words = words.replacingOccurrences(of: trimmed, with: mark + trimmed + String(mark.reversed()))
                }
            }
            text += words
        }
        // Lists: the importer writes the bullet or number itself, between tabs.
        if let lists = style?.textLists, let list = lists.last {
            let body = text.replacingOccurrences(of: #"^\t*[^\t]{0,6}\t"#, with: "", options: .regularExpression)
            let indent = String(repeating: "  ", count: max(0, lists.count - 1))
            let numbered = list.markerFormat.rawValue.contains("decimal")
            return indent + (numbered ? "1. " : "- ") + body.trimmingCharacters(in: .whitespaces)
        }
        // Big bold lines are headings.
        if bodySize > 0, biggest >= bodySize * 1.15, allBold || biggest >= bodySize * 1.4 {
            let plain = ns.substring(with: range).trimmingCharacters(in: .whitespaces)
            return (biggest >= bodySize * 1.7 ? "# " : biggest >= bodySize * 1.3 ? "## " : "### ") + plain
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// The font size most of the text is in.
    private static func typicalFontSize(of rich: NSAttributedString) -> CGFloat {
        var counts: [CGFloat: Int] = [:]
        rich.enumerateAttribute(.font, in: NSRange(location: 0, length: rich.length)) { value, run, _ in
            if let font = value as? NSFont { counts[font.pointSize, default: 0] += run.length }
        }
        return counts.max { $0.value < $1.value }?.key ?? 0
    }

    // MARK: Copying out

    /// What a stretch of a note becomes for other apps that take formatting (Word, Mail, Pages, web pages):
    /// HTML and rich text, as the Formatted view shows it. Nil when it is too long to turn quickly.
    public static func richCopy(ofMarkdown text: String) -> (html: String, rtf: Data?)? {
        guard (text as NSString).length < 200_000, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let body = MarkdownRenderer.html(from: text)
        let html = """
        <html><head><meta charset="utf-8"><style>
        body { font-family: -apple-system, Helvetica, sans-serif; font-size: 13px; }
        h1 { font-size: 20px; } h2 { font-size: 17px; } h3 { font-size: 15px; }
        code { font-family: Menlo, monospace; font-size: 12px; }
        table { border-collapse: collapse; }
        th, td { border: 1px solid #c8c8c8; padding: 4px 8px; text-align: left; vertical-align: top; }
        th { background: #f2f2f2; font-weight: bold; }
        </style></head><body>\(body)</body></html>
        """
        let rtf = (try? NSAttributedString(data: Data(html.utf8), options: [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
        ], documentAttributes: nil)).flatMap { attributed in
            try? attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        }
        return (html, rtf)
    }
}
