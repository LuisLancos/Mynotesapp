import Foundation

/// A table written in a note the Markdown way:
///
///     | Name | Role     |
///     | ---- | -------- |
///     | Ana  | Designer |
///
/// The note keeps it as text, so the Formatted view, export and agents read it as a table.
/// This lays one out neatly, and adds or takes away rows and columns.
public struct MarkdownTable: Equatable {
    public enum Alignment: Equatable { case none, left, center, right }

    public var header: [String]
    public var rows: [[String]]
    public var alignments: [Alignment]

    public init(header: [String], rows: [[String]] = [], alignments: [Alignment] = []) {
        self.header = header
        self.rows = rows
        self.alignments = alignments
        normalise()
    }

    /// A table from rows of cells, the first row being the header. Line breaks in a cell become <br>.
    public init(cells: [[String]]) {
        let clean = cells.map { $0.map(Self.cellText) }
        self.init(header: clean.first ?? [], rows: Array(clean.dropFirst()))
    }

    public var columnCount: Int { header.count }

    /// Every row the same length, and an alignment for every column.
    private mutating func normalise() {
        let count = max(1, max(header.count, rows.map(\.count).max() ?? 0))
        func pad(_ row: [String]) -> [String] { row.count < count ? row + Array(repeating: "", count: count - row.count) : row }
        header = pad(header)
        rows = rows.map(pad)
        alignments = Array(alignments.prefix(count)) + Array(repeating: .none, count: max(0, count - alignments.count))
    }

    // MARK: Reading

    /// "| --- | :---: |": the line under a table's header.
    public static func isSeparator(_ line: String) -> Bool {
        line.contains("-") && line.range(of: #"^\s*\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)*\|?\s*$"#, options: .regularExpression) != nil
    }

    /// The cells of one row, without the outer pipes. "\|" stays in the cell, as does a pipe inside `code`.
    public static func cells(of line: String) -> [String] {
        cellRanges(inLine: line).map { (line as NSString).substring(with: $0).trimmingCharacters(in: .whitespaces) }
    }

    /// Where each cell of a row is, between its pipes (the spaces around the words included).
    public static func cellRanges(inLine line: String) -> [NSRange] {
        let ns = line as NSString
        var pipes: [Int] = []
        var escaped = false
        var inCode = false
        for i in 0..<ns.length {
            let c = ns.character(at: i)
            if escaped { escaped = false; continue }
            if c == 92 { escaped = true; continue }          // \
            if c == 96 { inCode.toggle(); continue }        // `
            if c == 124, !inCode { pipes.append(i) }         // |
        }
        let start = ns.substring(to: pipes.first ?? ns.length).trimmingCharacters(in: .whitespaces).isEmpty ? (pipes.first.map { $0 + 1 } ?? 0) : 0
        var bounds = pipes.filter { $0 >= start }
        var end = ns.length
        if let last = bounds.last, ns.substring(from: last + 1).trimmingCharacters(in: .whitespaces).isEmpty {
            end = last
            bounds.removeLast()
        }
        var ranges: [NSRange] = []
        var from = start
        for pipe in bounds where pipe >= from {
            ranges.append(NSRange(location: from, length: pipe - from))
            from = pipe + 1
        }
        ranges.append(NSRange(location: from, length: max(0, end - from)))
        return ranges
    }

    /// The table written on these lines: a header line, a separator line, then rows. Nil when they are not one.
    public static func parse(_ lines: [String]) -> MarkdownTable? {
        guard lines.count >= 2, lines[0].contains("|"), isSeparator(lines[1]) else { return nil }
        let alignments = cells(of: lines[1]).map { cell -> Alignment in
            let left = cell.hasPrefix(":"), right = cell.hasSuffix(":")
            return left && right ? .center : right ? .right : left ? .left : .none
        }
        return MarkdownTable(header: cells(of: lines[0]), rows: lines.dropFirst(2).map(cells), alignments: alignments)
    }

    /// The lines of the table that line `index` belongs to, if it is in one.
    public static func block(containing index: Int, in lines: [String]) -> Range<Int>? {
        blocks(in: lines).first { $0.contains(index) }
    }

    /// Every table in a text, as ranges of lines.
    public static func blocks(in lines: [String]) -> [Range<Int>] {
        var found: [Range<Int>] = []
        var i = 0
        var inCode = false
        while i < lines.count {
            if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { inCode.toggle(); i += 1; continue }
            if !inCode, i + 1 < lines.count, lines[i].contains("|"), !isSeparator(lines[i]), isSeparator(lines[i + 1]) {
                var end = i + 2
                while end < lines.count, isRow(lines[end]), !isSeparator(lines[end]) { end += 1 }
                found.append(i..<end)
                i = end
            } else {
                i += 1
            }
        }
        return found
    }

    private static func isRow(_ line: String) -> Bool {
        line.contains("|") && !line.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: Writing

    /// Text made safe for one cell: no pipes that would split it, line breaks as <br>, single spaces.
    public static func cellText(_ text: String) -> String {
        var out = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        out = out.components(separatedBy: "\n")
            .map { $0.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" }).joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: "<br>")
        var escaped = ""
        var previous: Character?
        for ch in out {
            if ch == "|", previous != "\\" { escaped.append("\\") }
            escaped.append(ch)
            previous = ch
        }
        return escaped
    }

    /// The table as Markdown. Columns are lined up with spaces when the widest row fits in `maxWidth`
    /// characters (or always, when there is no limit); otherwise each cell is written once, plainly.
    public func markdown(maxWidth: Int? = nil) -> String {
        let all = [header] + rows
        var widths = (0..<columnCount).map { c in max(3, all.map { Self.width(of: $0[c]) }.max() ?? 0) }
        let full = widths.reduce(0, +) + 3 * columnCount + 1
        let lined = maxWidth.map { full <= $0 } ?? true
        if !lined { widths = Array(repeating: 3, count: columnCount) }
        func row(_ cells: [String]) -> String {
            "| " + cells.enumerated().map { c, cell in
                lined ? cell + String(repeating: " ", count: max(0, widths[c] - Self.width(of: cell))) : cell
            }.joined(separator: " | ") + " |"
        }
        let rule = "| " + (0..<columnCount).map { c -> String in
            let w = widths[c]
            switch alignments[c] {
            case .none: return String(repeating: "-", count: w)
            case .left: return ":" + String(repeating: "-", count: w - 1)
            case .right: return String(repeating: "-", count: w - 1) + ":"
            case .center: return ":" + String(repeating: "-", count: w - 2) + ":"
            }
        }.joined(separator: " | ") + " |"
        return ([row(header), rule] + rows.map(row)).joined(separator: "\n")
    }

    /// How many columns of a fixed-width font a cell takes: wide letters (Chinese, Japanese, Korean) and
    /// emoji take two.
    public static func width(of text: String) -> Int {
        text.reduce(0) { total, ch in
            guard let scalar = ch.unicodeScalars.first else { return total }
            let v = scalar.value
            let wide = (0x1100...0x115F).contains(v) || (0x2E80...0xA4CF).contains(v) || (0xAC00...0xD7A3).contains(v)
                || (0xF900...0xFAFF).contains(v) || (0xFE30...0xFE4F).contains(v) || (0xFF00...0xFF60).contains(v)
                || (0xFFE0...0xFFE6).contains(v) || (0x1F300...0x1FAFF).contains(v) || (0x20000...0x3FFFD).contains(v)
            return total + (wide ? 2 : 1)
        }
    }

    // MARK: Changing

    /// A new empty row after row `index` (0 is the first row under the header; -1 puts it first).
    public mutating func insertRow(after index: Int) {
        let at = min(max(index + 1, 0), rows.count)
        rows.insert(Array(repeating: "", count: columnCount), at: at)
    }

    /// A new empty column after column `index` (-1 puts it first).
    public mutating func insertColumn(after index: Int, title: String = "") {
        let at = min(max(index + 1, 0), columnCount)
        header.insert(title, at: at)
        alignments.insert(.none, at: at)
        for i in rows.indices { rows[i].insert("", at: at) }
    }

    public mutating func removeRow(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        rows.remove(at: index)
    }

    /// Takes a column away. The last column stays: a table needs one.
    public mutating func removeColumn(_ index: Int) {
        guard columnCount > 1, header.indices.contains(index) else { return }
        header.remove(at: index)
        alignments.remove(at: index)
        for i in rows.indices { rows[i].remove(at: index) }
    }

    // MARK: From other text

    /// Lines with tabs between their cells, as spreadsheets and some apps copy them. Nil unless there are at
    /// least two lines and every one has the same number of cells, two or more.
    public static func fromTabSeparated(_ text: String) -> MarkdownTable? {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count >= 2 else { return nil }
        let rows = lines.map { $0.components(separatedBy: "\t") }
        guard let count = rows.first?.count, count >= 2, rows.allSatisfy({ $0.count == count }) else { return nil }
        return MarkdownTable(cells: rows)
    }

    /// The text with every table in it laid out neatly. Text that is not a table is left as it is.
    public static func tidyingTables(in text: String, maxWidth: Int? = nil) -> String {
        var lines = text.components(separatedBy: "\n")
        for block in blocks(in: lines).reversed() {
            guard let table = parse(Array(lines[block])) else { continue }
            lines.replaceSubrange(block, with: table.markdown(maxWidth: maxWidth).components(separatedBy: "\n"))
        }
        return lines.joined(separator: "\n")
    }
}
