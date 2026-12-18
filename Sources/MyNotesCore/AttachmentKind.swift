import Foundation
import UniformTypeIdentifiers

/// What a note's card points to, as an agent is told about it.
public enum AttachmentKind: String, CaseIterable {
    case picture, video, audio, pdf, text, document, file, folder, link, email

    public var label: String {
        switch self {
        case .picture: return "Picture"
        case .video: return "Video"
        case .audio: return "Audio"
        case .pdf: return "PDF"
        case .text: return "Text file"
        case .document: return "Document"
        case .file: return "File"
        case .folder: return "Folder"
        case .link: return "Link"
        case .email: return "Email"
        }
    }

    public static func of(path: String) -> AttachmentKind {
        let ext = (path as NSString).pathExtension.lowercased()
        if ["env", "md", "markdown", "txt", "log", "csv", "tsv", "yaml", "yml", "toml", "ini", "conf", "json", "xml", "sql", "sh", "py", "swift", "js", "ts", "tsx", "jsx", "java", "kt", "go", "rs", "rb", "php", "c", "h", "cpp", "hpp", "cs", "css", "scss", "html", "htm", "hujson", "ipynb"].contains(ext) {
            return .text
        }
        if ["rtf", "rtfd", "doc", "docx", "odt", "webarchive"].contains(ext) { return .document }
        guard let type = UTType(filenameExtension: ext) else { return .file }
        if type.conforms(to: .image) { return .picture }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .text) || type.conforms(to: .sourceCode) { return .text }
        return .file
    }
}

public extension Reference {
    /// What this card points to: a picture, a video, a PDF, a link, an email…
    var attachmentKind: AttachmentKind {
        switch kind {
        case .web: return .link
        case .email: return .email
        case .folder: return .folder
        case .file: return AttachmentKind.of(path: location)
        }
    }

    /// The title without leftovers of the web page it came from, such as "<!-- -->".
    var cleanTitle: String { WebText.cleanTitle(title) }
}

public enum WebText {
    private static let leftovers = try! NSRegularExpression(pattern: #"<!--.*?-->|&lt;!--.*?--&gt;|!--\s*--|<[^>]{1,80}>"#)

    /// A page title as people read it: no HTML comments or tags, single spaces.
    public static func cleanTitle(_ title: String) -> String {
        let ns = title as NSString
        let stripped = leftovers.stringByReplacingMatches(in: title, range: NSRange(location: 0, length: ns.length), withTemplate: " ")
        return stripped.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
