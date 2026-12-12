import Foundation
import SQLite3

public struct ImportedNote: Equatable {
    public var key: String
    public var text: String
    public var created: Date
    public var modified: Date
    public var starred: Bool

    public init(key: String, text: String, created: Date, modified: Date, starred: Bool) {
        self.key = key
        self.text = text
        self.created = created
        self.modified = modified
        self.starred = starred
    }
}

public enum HTMLEntities {
    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "ndash": "–", "mdash": "—", "hellip": "…", "copy": "©", "reg": "®", "trade": "™",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "pound": "£", "euro": "€",
    ]

    /// Replaces entities such as `&amp;` and `&#37;` with the characters they stand for.
    public static func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            if let semi = after.firstIndex(of: ";"), after.distance(from: after.startIndex, to: semi) <= 10 {
                let name = String(after[..<semi])
                var replacement: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else if name.hasPrefix("#") {
                    replacement = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else {
                    replacement = named[name]
                }
                if let replacement {
                    out += replacement
                    rest = after[after.index(after: semi)...]
                    continue
                }
            }
            out += "&"
            rest = after
        }
        out += rest
        return out
    }
}

/// Mini Note Pro stores each note as simple HTML: one `<p>` per line, with `<a>`, `<b>`, `<i>` and `<u>` inside.
public enum MiniNoteHTML {
    /// Converts a stored note to plain text. Bold becomes `**bold**`, italic becomes `*italic*`,
    /// and a link whose text differs from its address is written as "text (address)".
    public static func plainText(from html: String) -> String {
        var lines: [String] = []
        var line = ""
        var wantBold = false, wantItalic = false
        var openBold = false, openItalic = false
        var linkHref: String?
        var linkText = ""

        func closeMarkers() {
            guard openBold || openItalic else { return }
            // Keep trailing spaces outside the markers so "**word **" comes out as "**word** ".
            var tail = ""
            while let last = line.last, last == " " || last == "\t" {
                tail.insert(last, at: tail.startIndex)
                line.removeLast()
            }
            if openItalic { line += "*" }
            if openBold { line += "**" }
            line += tail
            openBold = false
            openItalic = false
        }

        func append(_ text: String) {
            guard !text.isEmpty else { return }
            if text.allSatisfy(\.isWhitespace) {
                line += text
                return
            }
            if openBold != wantBold || openItalic != wantItalic {
                closeMarkers()
                let lead = text.prefix(while: \.isWhitespace)
                line += lead
                if wantBold { line += "**"; openBold = true }
                if wantItalic { line += "*"; openItalic = true }
                line += text.dropFirst(lead.count)
            } else {
                line += text
            }
        }

        func comparable(_ s: String) -> String {
            var t = s.lowercased()
            for prefix in ["https://", "http://", "mailto:", "www."] where t.hasPrefix(prefix) {
                t.removeFirst(prefix.count)
            }
            while t.hasSuffix("/") { t.removeLast() }
            return t
        }

        func finishLink() {
            guard let href = linkHref else { return }
            linkHref = nil
            let text = linkText.trimmingCharacters(in: .whitespaces)
            linkText = ""
            if text.isEmpty {
                append(href)
            } else if href.isEmpty || comparable(text) == comparable(href) {
                append(text)
            } else {
                append("\(text) (\(href))")
            }
        }

        func endLine() {
            finishLink()
            closeMarkers()
            lines.append(line)
            line = ""
        }

        func emit(_ raw: Substring) {
            guard !raw.isEmpty else { return }
            let text = HTMLEntities.decode(String(raw))
            if linkHref != nil { linkText += text } else { append(text) }
        }

        var rest = Substring(html)
        while let lt = rest.firstIndex(of: "<") {
            emit(rest[..<lt])
            guard let gt = rest[lt...].firstIndex(of: ">") else {
                // A stray "<" with no closing ">" is text.
                emit(rest[lt...])
                rest = ""
                break
            }
            let tag = rest[rest.index(after: lt)..<gt].trimmingCharacters(in: .whitespaces)
            rest = rest[rest.index(after: gt)...]
            let closing = tag.hasPrefix("/")
            let name = tag.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }.lowercased()
            switch name {
            case "p", "div":
                if closing { endLine() }
            case "br":
                endLine()
            case "b", "strong":
                wantBold = !closing
            case "i", "em":
                wantItalic = !closing
            case "a":
                if closing {
                    finishLink()
                } else {
                    finishLink()
                    linkHref = HTMLEntities.decode(attribute("href", in: tag) ?? "")
                    linkText = ""
                }
            default:
                break
            }
        }
        emit(rest)
        finishLink()
        if !line.isEmpty || openBold || openItalic { endLine() }

        // Drop blank lines at the end; keep the ones inside the note.
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let range = tag.range(of: "\(name)=", options: .caseInsensitive) else { return nil }
        let after = tag[range.upperBound...]
        guard let quote = after.first, quote == "\"" || quote == "'" else {
            return String(after.prefix { !$0.isWhitespace })
        }
        let value = after.dropFirst()
        guard let end = value.firstIndex(of: quote) else { return String(value) }
        return String(value[..<end])
    }
}

public enum MiniNoteImportError: LocalizedError {
    case notFound
    case cannotOpen(String)
    case notMiniNote

    public var errorDescription: String? {
        switch self {
        case .notFound: return "No Mini Note database was found."
        case .cannotOpen(let detail): return "The Mini Note database could not be opened. \(detail)"
        case .notMiniNote: return "That file is not a Mini Note database."
        }
    }
}

/// Reads notes out of Mini Note / Mini Note Pro (FIPLAB). The original database is never opened:
/// it is copied to a temporary folder first and the copy is read.
public enum MiniNoteImporter {
    public static let source = "mininote"

    /// Where Mini Note Pro, then the free Mini Note, keep their notes.
    public static var defaultDatabaseURLs: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["com.fiplab.notestabpro", "com.fiplab.notetab"].map {
            home.appendingPathComponent("Library/Containers/\($0)/Data/Library/Application Support/com.fiplab.notestab/Notes.sqlite")
        }
    }

    public static func readNotes(from database: URL) throws -> [ImportedNote] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: database.path) else { throw MiniNoteImportError.notFound }

        let temp = fm.temporaryDirectory.appendingPathComponent("MyNotes-import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        let copy = temp.appendingPathComponent("Notes.sqlite")
        do {
            try fm.copyItem(at: database, to: copy)
        } catch {
            throw MiniNoteImportError.cannotOpen(error.localizedDescription)
        }
        // Recent changes live in the write-ahead log next to the database, so bring it along.
        for suffix in ["-wal", "-shm"] {
            let side = URL(fileURLWithPath: database.path + suffix)
            if fm.fileExists(atPath: side.path) {
                try? fm.copyItem(at: side, to: URL(fileURLWithPath: copy.path + suffix))
            }
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            let detail = db.map { String(cString: sqlite3_errmsg($0)) } ?? ""
            sqlite3_close(db)
            throw MiniNoteImportError.cannotOpen(detail)
        }
        defer { sqlite3_close(db) }

        let sql = """
            SELECT ZSIMPERIUMKEY, ZNOTE, ZDATECREATED, ZDATEMODIFIED, ZSTARRED, Z_PK
            FROM ZSPMANAGEDOBJECT WHERE ZNOTE IS NOT NULL ORDER BY ZDATECREATED
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw MiniNoteImportError.notMiniNote
        }
        defer { sqlite3_finalize(statement) }

        func text(_ column: Int32) -> String? {
            sqlite3_column_text(statement, column).map { String(cString: $0) }
        }
        // Core Data stores dates as seconds since 1 January 2001.
        func date(_ column: Int32) -> Date? {
            guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return nil }
            return Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, column))
        }

        var notes: [ImportedNote] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let html = text(1) else { continue }
            let key = text(0) ?? "row-\(sqlite3_column_int64(statement, 5))"
            let created = date(2) ?? date(3) ?? Date()
            notes.append(ImportedNote(
                key: key,
                text: MiniNoteHTML.plainText(from: html),
                created: created,
                modified: date(3) ?? created,
                starred: sqlite3_column_int(statement, 4) != 0
            ))
        }
        return notes
    }
}
