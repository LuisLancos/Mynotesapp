import AppKit
import MyNotesCore

enum ReaderMode: String, CaseIterable, Identifiable {
    case preview, split, source

    var id: String { rawValue }

    var label: String {
        switch self {
        case .preview: return "Preview"
        case .split: return "Split"
        case .source: return "Source"
        }
    }
}

/// A text file open in the notes panel.
final class FileDocument: ObservableObject {
    let url: URL
    let language: LanguageDefinition?
    let isMarkdown: Bool

    @Published var text = ""
    @Published var savedText = ""
    @Published var mode: ReaderMode {
        didSet { if isMarkdown { UserDefaults.standard.set(mode.rawValue, forKey: "readerMarkdownMode") } }
    }
    @Published var wrapLines: Bool {
        didSet { UserDefaults.standard.set(wrapLines, forKey: "readerWrapLines") }
    }
    @Published var problem: String?
    /// False when the file could not be read as UTF-8 text, so saving could damage it.
    @Published var isEditable = false

    static let sizeLimit = 20_000_000

    var isDirty: Bool { text != savedText }
    var languageName: String { language?.name ?? "Plain Text" }

    init(url: URL) {
        self.url = url
        language = Languages.language(forFileNamed: url.lastPathComponent)
        isMarkdown = Languages.isMarkdown(fileNamed: url.lastPathComponent)
        // Markdown opens with the text and its preview side by side, or however it was last left.
        let saved = ReaderMode(rawValue: UserDefaults.standard.string(forKey: "readerMarkdownMode") ?? "")
        mode = isMarkdown ? (saved ?? .split) : .source
        wrapLines = UserDefaults.standard.object(forKey: "readerWrapLines") as? Bool ?? true
        load()
    }

    func load() {
        problem = nil
        isEditable = false
        do {
            let size = (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= Self.sizeLimit else {
                problem = "This file is \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)), which is too large to open here."
                return
            }
            let data = try Data(contentsOf: url)
            if data.prefix(8_192).contains(0) {
                problem = "This doesn’t look like a text file."
                return
            }
            if let utf8 = String(data: data, encoding: .utf8) {
                text = utf8
                isEditable = true
            } else if let other = String(data: data, encoding: .isoLatin1) {
                // Shown read-only: saving it back as UTF-8 would change the file's encoding.
                text = other
            } else {
                problem = "This file’s text encoding could not be read."
                return
            }
            savedText = text
        } catch {
            problem = error.localizedDescription
        }
    }

    func save() throws {
        guard isEditable, isDirty else { return }
        try text.write(to: url, atomically: true, encoding: .utf8)
        savedText = text
    }

    var lineCount: Int {
        var count = 1
        for unit in text.utf16 where unit == 10 { count += 1 }
        return count
    }

    var wordCount: Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    /// The preview page for a Markdown file, with pictures that sit beside the file embedded.
    func previewBody() -> String {
        Self.embedLocalImages(in: MarkdownRenderer.html(from: text), relativeTo: url.deletingLastPathComponent())
    }

    private static let imagePattern = try? NSRegularExpression(pattern: #"(<img\b[^>]*?\bsrc=")([^"]+)(")"#)

    /// The preview cannot read files from disk itself, so local pictures are placed inside the page.
    static func embedLocalImages(in html: String, relativeTo folder: URL) -> String {
        guard let re = imagePattern else { return html }
        let ns = html as NSString
        var out = ""
        var cursor = 0
        var budget = 30_000_000
        for match in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let src = HTMLEntities.decode(ns.substring(with: match.range(at: 2)))
            guard !src.hasPrefix("data:"), !src.hasPrefix("#") else { continue }
            let file: URL
            if src.hasPrefix("file://"), let local = URL(string: src) {
                file = local
            } else if src.contains("://") {
                continue
            } else {
                let path = src.removingPercentEncoding ?? src
                file = path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)
            }
            let mime: String
            switch file.pathExtension.lowercased() {
            case "png": mime = "image/png"
            case "jpg", "jpeg": mime = "image/jpeg"
            case "gif": mime = "image/gif"
            case "svg": mime = "image/svg+xml"
            case "webp": mime = "image/webp"
            default: continue
            }
            guard let data = try? Data(contentsOf: file), data.count <= budget else { continue }
            budget -= data.count
            out += ns.substring(with: NSRange(location: cursor, length: match.range(at: 2).location - cursor))
            out += "data:\(mime);base64,\(data.base64EncodedString())"
            cursor = NSMaxRange(match.range(at: 2))
        }
        out += ns.substring(from: cursor)
        return out
    }
}
