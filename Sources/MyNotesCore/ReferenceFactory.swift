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
        case .web:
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
