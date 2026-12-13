import Foundation

/// Builds references from what the user typed, picked or dropped, and finds files again later.
public enum ReferenceFactory {
    /// Turns typed or pasted text into a web address. "example.com/page" becomes "https://example.com/page".
    public static func webURL(from input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") {
            guard text.contains("."), !text.hasPrefix(".") else { return nil }
            text = "https://" + text
        }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    /// The web addresses in pasted text, when the text is nothing but addresses, one per line.
    /// Returns nil for anything else, so ordinary text is pasted as text.
    public static func webAddresses(inPasted text: String) -> [URL]? {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty, lines.count <= 50 else { return nil }
        var urls: [URL] = []
        for line in lines {
            let lower = line.lowercased()
            // Only text that is clearly an address counts; "notes.txt" or "e.g." must stay text.
            guard lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www."),
                  let url = webURL(from: line)
            else { return nil }
            urls.append(url)
        }
        return urls
    }

    /// The files and folders named in pasted text, when the text is nothing but the paths of things
    /// that exist on this Mac, one per line: `/Users/me/Projects/App` or `~/Documents/plan.md`.
    /// Returns nil for anything else, so ordinary text is pasted as text.
    public static func existingPaths(inPasted text: String) -> [URL]? {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty, lines.count <= 50 else { return nil }
        var urls: [URL] = []
        for var line in lines {
            // Paths copied from a terminal may be quoted, or have their spaces escaped.
            for quote in ["\"", "'"] where line.count >= 2 && line.hasPrefix(quote) && line.hasSuffix(quote) {
                line = String(line.dropFirst().dropLast())
            }
            let url: URL
            if line.lowercased().hasPrefix("file://"), let parsed = URL(string: line), parsed.isFileURL {
                url = parsed
            } else if line.hasPrefix("/") || line == "~" || line.hasPrefix("~/") {
                let expanded = (line as NSString).expandingTildeInPath
                if FileManager.default.fileExists(atPath: expanded) {
                    url = URL(fileURLWithPath: expanded)
                } else {
                    url = URL(fileURLWithPath: (line.replacingOccurrences(of: "\\ ", with: " ") as NSString).expandingTildeInPath)
                }
            } else {
                return nil
            }
            guard url.path != "/", FileManager.default.fileExists(atPath: url.path) else { return nil }
            urls.append(url.standardizedFileURL)
        }
        return urls
    }

    /// Mail's link to a message, as it comes with a message dragged out of Mail: "message:%3Cid%3E".
    public static func messageURL(from input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace), let url = URL(string: text),
              url.scheme?.lowercased() == "message", text.count > "message:".count
        else { return nil }
        return url
    }

    /// The link Mail opens for the message with this id (the "Message-ID" of the email, without "<" and ">").
    public static func messageLink(id: String) -> String? {
        let id = id.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>")))
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "@.-_~")
        guard !id.isEmpty, let escaped = id.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return "message://%3C\(escaped)%3E"
    }

    /// The message links in pasted text, when the text is nothing but such links, one per line.
    public static func messageAddresses(inPasted text: String) -> [URL]? {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty, lines.count <= 50 else { return nil }
        var urls: [URL] = []
        for line in lines {
            guard let url = messageURL(from: line) else { return nil }
            urls.append(url)
        }
        return urls
    }

    /// A pointer to an email in Mail. The title is the subject when Mail gave one.
    public static func email(from input: String, title: String? = nil, now: Date = Date()) -> Reference? {
        guard let url = messageURL(from: input) else { return nil }
        let shown = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Reference(
            kind: .email,
            title: (shown?.isEmpty == false ? shown! : "Email"),
            location: url.absoluteString,
            addedAt: now
        )
    }

    public static func web(from input: String, title: String? = nil, now: Date = Date()) -> Reference? {
        guard let url = webURL(from: input) else { return nil }
        let fallback = url.host ?? url.absoluteString
        let shown = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Reference(
            kind: .web,
            title: (shown?.isEmpty == false ? shown! : fallback),
            location: url.absoluteString,
            addedAt: now
        )
    }

    /// A pointer to a document or folder on this Mac.
    public static func file(at url: URL, now: Date = Date()) -> Reference {
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        // A package such as a .app or .pages document looks like a folder on disk but opens like a file.
        let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
        let kind: Reference.Kind = (isDirectory.boolValue && !isPackage) ? .folder : .file
        return Reference(
            kind: kind,
            title: url.lastPathComponent,
            location: url.path,
            bookmark: try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil),
            addedAt: now
        )
    }

    public struct Resolved {
        public var url: URL?
        public var exists: Bool
    }

    /// Where the reference points now. A file that was moved or renamed is followed through its bookmark.
    public static func resolve(_ reference: Reference) -> Resolved {
        switch reference.kind {
        case .web, .email:
            let url = URL(string: reference.location)
            return Resolved(url: url, exists: url != nil)
        case .file, .folder:
            if let bookmark = reference.bookmark {
                var stale = false
                if let url = try? URL(
                    resolvingBookmarkData: bookmark,
                    options: [.withoutUI, .withoutMounting],
                    relativeTo: nil,
                    bookmarkDataIsStale: &stale
                ), FileManager.default.fileExists(atPath: url.path) {
                    return Resolved(url: url, exists: true)
                }
            }
            let url = URL(fileURLWithPath: reference.location)
            return Resolved(url: url, exists: FileManager.default.fileExists(atPath: url.path))
        }
    }
}
