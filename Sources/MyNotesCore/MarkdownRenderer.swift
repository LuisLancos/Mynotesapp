import Foundation

/// Turns Markdown into HTML for the file reader's preview.
/// Covers what READMEs and notes use: headings, lists (nested and task lists), tables, fenced code,
/// quotes, rules, links, images, emphasis, strikethrough and front matter.
public enum MarkdownRenderer {
    public static func html(from markdown: String) -> String {
        var lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map(expandTabs)

        var out = ""
        // Front matter: a block between two "---" lines at the very top.
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            let block = lines[1..<end].joined(separator: "\n")
            out += "<pre class=\"frontmatter\">\(escape(block))</pre>\n"
            lines = Array(lines[(end + 1)...])
        }

        var context = Context()
        // Link definitions: [id]: https://example.com "Title"
        lines = lines.filter { line in
            guard let m = firstMatch(#"^ {0,3}\[([^\]]+)\]:\s*<?(\S+?)>?(?:\s+["'(](.*)["')])?\s*$"#, line) else { return true }
            context.definitions[m[1].lowercased()] = m[2]
            return false
        }
        out += renderBlocks(lines, &context)
        return out
    }

    /// A complete HTML page around rendered Markdown, styled for light and dark appearance.
    public static func page(title: String, body: String) -> String {
        """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>\(escape(title))</title>
        <style>\(css)</style></head>
        <body><article>\(body)</article></body></html>
        """
    }

    // MARK: Blocks

    struct Context {
        var definitions: [String: String] = [:]
        var usedSlugs: [String: Int] = [:]
    }

    private struct ListMarker {
        var indent: Int
        var ordered: Bool
        var start: Int
        var contentOffset: Int
        var content: String
    }

    private static func expandTabs(_ line: String) -> String {
        guard line.contains("\t") else { return line }
        var out = ""
        var column = 0
        for ch in line {
            if ch == "\t" {
                let spaces = 4 - (column % 4)
                out += String(repeating: " ", count: spaces)
                column += spaces
            } else {
                out.append(ch)
                column += 1
            }
        }
        return out
    }

    private static func indent(of line: String) -> Int {
        line.prefix { $0 == " " }.count
    }

    private static func isBlank(_ line: String) -> Bool {
        line.allSatisfy { $0 == " " }
    }

    private static func dropIndent(_ line: String, _ count: Int) -> String {
        String(line.dropFirst(min(count, indent(of: line))))
    }

    private static func listMarker(_ line: String) -> ListMarker? {
        if let m = firstMatch(#"^( *)([-*+])( +)(.*)$"#, line) {
            let offset = m[1].count + 1 + min(m[3].count, 4)
            return ListMarker(indent: m[1].count, ordered: false, start: 1, contentOffset: offset, content: m[4])
        }
        if let m = firstMatch(#"^( *)(\d{1,9})([.)])( +)(.*)$"#, line) {
            let offset = m[1].count + m[2].count + 1 + min(m[4].count, 4)
            return ListMarker(indent: m[1].count, ordered: true, start: Int(m[2]) ?? 1, contentOffset: offset, content: m[5])
        }
        return nil
    }

    private static func fence(_ line: String) -> (marker: String, info: String)? {
        guard let m = firstMatch(#"^ {0,3}(`{3,}|~{3,})\s*([^`]*)$"#, line) else { return nil }
        return (m[1], m[2].trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ line: String) -> Bool {
        firstMatch(#"^ {0,3}(?:(?:\* *){3,}|(?:- *){3,}|(?:_ *){3,})$"#, line) != nil
    }

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        guard let m = firstMatch(#"^ {0,3}(#{1,6})(?:\s+(.*?))?(?:\s+#+)?\s*$"#, line) else { return nil }
        return (m[1].count, m[2])
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        line.contains("-") && firstMatch(#"^\s*\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)*\|?\s*$"#, line) != nil
    }

    private static func tableCells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") && !text.hasSuffix("\\|") { text.removeLast() }
        var cells: [String] = []
        var current = ""
        var escaped = false
        var inCode = false
        for ch in text {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                current.append(ch)
                escaped = true
            } else if ch == "`" {
                inCode.toggle()
                current.append(ch)
            } else if ch == "|" && !inCode {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells.map { $0.replacingOccurrences(of: "\\|", with: "|") }
    }

    private static func startsBlock(_ line: String) -> Bool {
        heading(line) != nil || fence(line) != nil || isRule(line)
            || line.drop(while: { $0 == " " }).hasPrefix(">") || listMarker(line) != nil
    }

    private static func slug(_ text: String, _ context: inout Context) -> String {
        let plain = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        var s = ""
        for ch in HTMLEntities.decode(plain).lowercased() {
            if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" {
                s.append(ch)
            } else if ch == " " {
                s.append("-")
            }
        }
        if s.isEmpty { s = "section" }
        let n = context.usedSlugs[s, default: 0]
        context.usedSlugs[s] = n + 1
        return n == 0 ? s : "\(s)-\(n)"
    }

    static func renderBlocks(_ lines: [String], _ context: inout Context) -> String {
        var out = ""
        var i = 0
        let n = lines.count

        while i < n {
            let line = lines[i]
            if isBlank(line) {
                i += 1
                continue
            }

            // Fenced code
            if let open = fence(line) {
                let openIndent = indent(of: line)
                var code: [String] = []
                i += 1
                while i < n {
                    if let close = fence(lines[i]), close.info.isEmpty,
                       close.marker.first == open.marker.first, close.marker.count >= open.marker.count {
                        i += 1
                        break
                    }
                    code.append(dropIndent(lines[i], openIndent))
                    i += 1
                }
                let language = open.info.split(separator: " ").first.map(String.init) ?? ""
                let cls = language.isEmpty ? "" : " class=\"language-\(escape(language))\""
                out += "<pre><code\(cls)>\(escape(code.joined(separator: "\n")))</code></pre>\n"
                continue
            }

            // Heading
            if let h = heading(line) {
                let inner = inline(h.text, context)
                out += "<h\(h.level) id=\"\(slug(inner, &context))\">\(inner)</h\(h.level)>\n"
                i += 1
                continue
            }

            // Rule
            if isRule(line) {
                out += "<hr>\n"
                i += 1
                continue
            }

            // Quote
            if line.drop(while: { $0 == " " }).hasPrefix(">") {
                var inner: [String] = []
                while i < n, !isBlank(lines[i]) {
                    let trimmed = lines[i].drop(while: { $0 == " " })
                    if trimmed.hasPrefix(">") {
                        var rest = trimmed.dropFirst()
                        if rest.hasPrefix(" ") { rest = rest.dropFirst() }
                        inner.append(String(rest))
                    } else if startsBlock(lines[i]) {
                        break
                    } else {
                        inner.append(lines[i])
                    }
                    i += 1
                }
                out += "<blockquote>\n\(renderBlocks(inner, &context))</blockquote>\n"
                continue
            }

            // List
            if let first = listMarker(line) {
                out += renderList(lines, &i, first, &context)
                continue
            }

            // Table
            if line.contains("|"), i + 1 < n, isTableSeparator(lines[i + 1]) {
                let header = tableCells(line)
                let alignments = tableCells(lines[i + 1]).map { cell -> String in
                    let left = cell.hasPrefix(":"), right = cell.hasSuffix(":")
                    if left && right { return " style=\"text-align:center\"" }
                    if right { return " style=\"text-align:right\"" }
                    return ""
                }
                func align(_ column: Int) -> String { column < alignments.count ? alignments[column] : "" }
                out += "<table>\n<thead><tr>"
                for (c, cell) in header.enumerated() {
                    out += "<th\(align(c))>\(inline(cell, context))</th>"
                }
                out += "</tr></thead>\n<tbody>\n"
                i += 2
                while i < n, !isBlank(lines[i]), lines[i].contains("|") {
                    let cells = tableCells(lines[i])
                    out += "<tr>"
                    for c in header.indices {
                        out += "<td\(align(c))>\(inline(c < cells.count ? cells[c] : "", context))</td>"
                    }
                    out += "</tr>\n"
                    i += 1
                }
                out += "</tbody></table>\n"
                continue
            }

            // Indented code
            if indent(of: line) >= 4 {
                var code: [String] = []
                while i < n, isBlank(lines[i]) || indent(of: lines[i]) >= 4 {
                    code.append(dropIndent(lines[i], 4))
                    i += 1
                }
                while let last = code.last, isBlank(last) { code.removeLast() }
                out += "<pre><code>\(escape(code.joined(separator: "\n")))</code></pre>\n"
                continue
            }

            // A block of raw HTML is passed through untouched.
            if firstMatch(#"^ {0,3}<(?:/?[a-zA-Z][\w-]*[\s/>]|!--)"#, line + " ") != nil,
               firstMatch(#"^ {0,3}</?(?:a|b|i|em|strong|code|span|img|kbd|sub|sup|br|del|ins|mark|u|s)[\s/>]"#, line + " ") == nil {
                var html: [String] = []
                while i < n, !isBlank(lines[i]) {
                    html.append(lines[i])
                    i += 1
                }
                out += html.joined(separator: "\n") + "\n"
                continue
            }

            // Paragraph, possibly ending in a "====" or "----" underline that makes it a heading.
            var paragraph: [String] = []
            var setext = 0
            while i < n, !isBlank(lines[i]) {
                if !paragraph.isEmpty {
                    if firstMatch(#"^ {0,3}=+\s*$"#, lines[i]) != nil { setext = 1; i += 1; break }
                    if firstMatch(#"^ {0,3}-+\s*$"#, lines[i]) != nil { setext = 2; i += 1; break }
                    if startsBlock(lines[i]) { break }
                    if lines[i].contains("|"), i + 1 < n, isTableSeparator(lines[i + 1]) { break }
                }
                paragraph.append(lines[i])
                i += 1
            }
            let joined = paragraph.enumerated().map { index, text -> String in
                let hard = text.hasSuffix("  ") || text.hasSuffix("\\")
                var t = text.trimmingCharacters(in: .whitespaces)
                if t.hasSuffix("\\") { t.removeLast() }
                return (hard && index < paragraph.count - 1) ? t + "\u{E002}" : t
            }.joined(separator: "\n")
            let inner = inline(joined, context).replacingOccurrences(of: "\u{E002}", with: "<br>")
            if setext > 0 {
                out += "<h\(setext) id=\"\(slug(inner, &context))\">\(inner)</h\(setext)>\n"
            } else {
                out += "<p>\(inner)</p>\n"
            }
        }
        return out
    }

    private static func renderList(_ lines: [String], _ i: inout Int, _ first: ListMarker, _ context: inout Context) -> String {
        let n = lines.count
        var items: [[String]] = []
        var loose = false

        func sameList(_ m: ListMarker) -> Bool {
            m.ordered == first.ordered && m.indent <= first.indent + 1
        }

        while i < n, let marker = listMarker(lines[i]), sameList(marker) {
            let nest = min(marker.contentOffset, marker.indent + 2)
            var item = [marker.content]
            i += 1
            while i < n {
                let line = lines[i]
                if isBlank(line) {
                    var j = i
                    while j < n, isBlank(lines[j]) { j += 1 }
                    if j < n, indent(of: lines[j]) >= nest {
                        item.append("")
                        i += 1
                        continue
                    }
                    break
                }
                if indent(of: line) >= nest {
                    item.append(dropIndent(line, marker.contentOffset))
                    i += 1
                } else if listMarker(line) != nil || startsBlock(line) {
                    break
                } else {
                    item.append(line.trimmingCharacters(in: .whitespaces))
                    i += 1
                }
            }
            items.append(item)

            // Blank lines between two items of the same list make it a "loose" list.
            var j = i
            while j < n, isBlank(lines[j]) { j += 1 }
            if j > i, j < n, let next = listMarker(lines[j]), sameList(next) {
                loose = true
                i = j
            }
        }

        var out = first.ordered
            ? (first.start == 1 ? "<ol>\n" : "<ol start=\"\(first.start)\">\n")
            : "<ul>\n"
        for var item in items {
            var checkbox = ""
            if let m = firstMatch(#"^\[([ xX])\]\s+(.*)$"#, item[0]) {
                checkbox = "<input type=\"checkbox\" disabled\(m[1] == " " ? "" : " checked")> "
                item[0] = m[2]
            }
            var body = renderBlocks(item, &context)
            if !loose, body.hasPrefix("<p>") {
                // A tight item shows its first paragraph without the paragraph spacing.
                if let close = body.range(of: "</p>\n") {
                    body = String(body[body.index(body.startIndex, offsetBy: 3)..<close.lowerBound]) + "\n" + body[close.upperBound...]
                }
            }
            let cls = checkbox.isEmpty ? "" : " class=\"task\""
            out += "<li\(cls)>\(checkbox)\(body.trimmingCharacters(in: .newlines))</li>\n"
        }
        out += first.ordered ? "</ol>\n" : "</ul>\n"
        return out
    }

    // MARK: Inline

    static func inline(_ source: String, _ context: Context) -> String {
        var stash: [String] = []
        func keep(_ html: String) -> String {
            stash.append(html)
            return "\u{E000}\(stash.count - 1)\u{E001}"
        }

        var text = source

        // Code spans come first so nothing inside them is interpreted.
        text = replace(#"(`+)(.+?)\1(?!`)"#, in: text, dotAll: true) { m in
            keep("<code>\(escape(m[2].trimmingCharacters(in: .whitespaces)))</code>")
        }
        // Backslash escapes.
        text = replace(#"\\([\\`*_{}\[\]()#+\-.!|<>~])"#, in: text) { m in keep(escape(m[1])) }
        // <https://example.com> and <me@example.com>
        text = replace(#"<((?:https?|ftp|mailto):[^\s<>]+)>"#, in: text) { m in
            keep("<a href=\"\(escapeAttribute(m[1]))\">\(escape(m[1]))</a>")
        }
        // Raw inline HTML and comments pass through.
        text = replace(#"<!--.*?-->|</?[a-zA-Z][\w-]*(?:\s+[^<>]*)?/?>"#, in: text, dotAll: true) { m in keep(m[0]) }

        text = escape(text)

        // Images, then links.
        text = replace(#"!\[([^\]]*)\]\(\s*<?([^\s)>]+)>?(?:\s+(?:&quot;|')(.*?)(?:&quot;|'))?\s*\)"#, in: text) { m in
            let title = m[3].isEmpty ? "" : " title=\"\(m[3])\""
            return keep("<img src=\"\(escapeAttribute(unescape(m[2])))\" alt=\"\(m[1])\"\(title)>")
        }
        text = replace(#"\[((?:[^\[\]]|\[[^\]]*\])*)\]\(\s*<?((?:[^\s()<>]|\([^\s()]*\))+)>?(?:\s+(?:&quot;|')(.*?)(?:&quot;|'))?\s*\)"#, in: text) { m in
            let title = m[3].isEmpty ? "" : " title=\"\(m[3])\""
            return keep("<a href=\"\(escapeAttribute(unescape(m[2])))\"\(title)>") + m[1] + keep("</a>")
        }
        text = replace(#"\[([^\[\]]+)\]\[([^\[\]]*)\]"#, in: text) { m in
            let id = (m[2].isEmpty ? m[1] : m[2]).lowercased()
            guard let url = context.definitions[unescape(id)] else { return m[0] }
            return keep("<a href=\"\(escapeAttribute(url))\">") + m[1] + keep("</a>")
        }
        text = replace(#"\[([^\[\]]+)\]"#, in: text) { m in
            guard let url = context.definitions[unescape(m[1]).lowercased()] else { return m[0] }
            return keep("<a href=\"\(escapeAttribute(url))\">") + m[1] + keep("</a>")
        }
        // Bare web addresses.
        text = replace(#"(?<![\w/"=])(https?://[^\s<>\x{E000}\x{E001}]*[^\s<>\x{E000}\x{E001}.,;:!?)\]'"])"#, in: text) { m in
            keep("<a href=\"\(escapeAttribute(unescape(m[1])))\">\(m[1])</a>")
        }

        // Emphasis.
        text = replace(#"\*\*(?=\S)(.+?)(?<=\S)\*\*"#, in: text, dotAll: true) { m in "<strong>\(m[1])</strong>" }
        text = replace(#"(?<![\w_])__(?=\S)(.+?)(?<=\S)__(?![\w_])"#, in: text, dotAll: true) { m in "<strong>\(m[1])</strong>" }
        text = replace(#"\*(?=[^\s*])(.+?)(?<=[^\s*])\*"#, in: text, dotAll: true) { m in "<em>\(m[1])</em>" }
        text = replace(#"(?<![\w_])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![\w_])"#, in: text, dotAll: true) { m in "<em>\(m[1])</em>" }
        text = replace(#"~~(?=\S)(.+?)(?<=\S)~~"#, in: text, dotAll: true) { m in "<del>\(m[1])</del>" }

        // Put the protected pieces back. Stashed pieces can contain earlier ones, so repeat until none are left.
        var rounds = 0
        while text.contains("\u{E000}"), rounds < 8 {
            text = replace("\u{E000}(\\d+)\u{E001}", in: text) { m in
                Int(m[1]).flatMap { $0 < stash.count ? stash[$0] : nil } ?? ""
            }
            rounds += 1
        }
        return text
    }

    // MARK: Helpers

    public static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func escapeAttribute(_ text: String) -> String {
        // Addresses that would run script are not turned into links.
        let lowered = text.trimmingCharacters(in: .whitespaces).lowercased()
        if lowered.hasPrefix("javascript:") || lowered.hasPrefix("vbscript:") || lowered.hasPrefix("data:text/html") {
            return "#"
        }
        return escape(text)
    }

    private static var regexCache: [String: NSRegularExpression] = [:]
    private static let cacheLock = NSLock()

    private static func regex(_ pattern: String, dotAll: Bool) -> NSRegularExpression? {
        let key = (dotAll ? "s:" : "n:") + pattern
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cached = regexCache[key] { return cached }
        let compiled = try? NSRegularExpression(pattern: pattern, options: dotAll ? [.dotMatchesLineSeparators] : [])
        regexCache[key] = compiled
        return compiled
    }

    /// The capture groups of the first match, or nil. Index 0 is the whole match; missing groups are "".
    private static func firstMatch(_ pattern: String, _ text: String) -> [String]? {
        guard let re = regex(pattern, dotAll: false) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }

    private static func replace(_ pattern: String, in text: String, dotAll: Bool = false, _ body: ([String]) -> String) -> String {
        guard let re = regex(pattern, dotAll: dotAll) else { return text }
        let ns = text as NSString
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var out = ""
        var cursor = 0
        for m in matches {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
            out += body(groups)
            cursor = m.range.location + m.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }

    static let css = """
        :root { color-scheme: light dark; --fg: #1f2328; --muted: #59636e; --bg: #ffffff; --soft: #f6f8fa; --line: #d1d9e0; --link: #0969da; }
        @media (prefers-color-scheme: dark) {
          :root { --fg: #e6edf3; --muted: #9198a1; --bg: #1e1f22; --soft: #2a2c30; --line: #3d444d; --link: #6cb0ff; }
        }
        html { background: var(--bg); }
        body { margin: 0; color: var(--fg); font: 15px/1.6 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; -webkit-font-smoothing: antialiased; }
        article { max-width: 820px; margin: 0 auto; padding: 28px 36px 60px; }
        h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.5em 0 0.6em; font-weight: 600; }
        h1 { font-size: 1.9em; padding-bottom: 0.3em; border-bottom: 1px solid var(--line); }
        h2 { font-size: 1.45em; padding-bottom: 0.3em; border-bottom: 1px solid var(--line); }
        h3 { font-size: 1.2em; } h4 { font-size: 1em; } h5 { font-size: 0.9em; } h6 { font-size: 0.85em; color: var(--muted); }
        article > :first-child { margin-top: 0; }
        p, ul, ol, blockquote, pre, table { margin: 0 0 1em; }
        a { color: var(--link); text-decoration: none; } a:hover { text-decoration: underline; }
        ul, ol { padding-left: 1.8em; } li { margin: 0.2em 0; } li > ul, li > ol { margin: 0.2em 0; }
        li.task { list-style: none; margin-left: -1.4em; }
        code { font: 0.88em ui-monospace, SFMono-Regular, Menlo, monospace; background: var(--soft); padding: 0.15em 0.4em; border-radius: 5px; }
        pre { background: var(--soft); padding: 14px 16px; border-radius: 8px; overflow-x: auto; line-height: 1.45; }
        pre code { background: none; padding: 0; font-size: 0.87em; }
        pre.frontmatter { color: var(--muted); font: 0.82em/1.5 ui-monospace, SFMono-Regular, Menlo, monospace; border: 1px solid var(--line); background: none; }
        blockquote { margin-left: 0; padding: 0 1em; color: var(--muted); border-left: 4px solid var(--line); }
        blockquote > :last-child { margin-bottom: 0; }
        table { border-collapse: collapse; display: block; overflow-x: auto; }
        th, td { border: 1px solid var(--line); padding: 6px 13px; } th { background: var(--soft); font-weight: 600; }
        hr { border: 0; border-top: 1px solid var(--line); margin: 1.8em 0; }
        img { max-width: 100%; }
        kbd { font: 0.82em ui-monospace, Menlo, monospace; padding: 0.15em 0.45em; border: 1px solid var(--line); border-radius: 5px; background: var(--soft); }
        """
}
