import Foundation

public enum ExportFormat: String, CaseIterable, Identifiable {
    /// One Markdown file per note, in folders named after groups and topics.
    case markdownFolder
    /// Every note in a single Markdown file.
    case markdownFile
    /// A complete backup, including topics and groups.
    case json

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .markdownFolder: return "Markdown Files in Folders…"
        case .markdownFile: return "Single Markdown File…"
        case .json: return "JSON Backup…"
        }
    }
}

public struct Exporter {
    public let library: Library
    private let topics: [UUID: Topic]
    private let groups: [UUID: TopicGroup]

    public init(library: Library) {
        self.library = library
        topics = Dictionary(library.topics.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        groups = Dictionary(library.groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// The note's topics, by name.
    private func topics(of note: Note) -> [Topic] {
        note.topicIDs.compactMap { topics[$0] }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The topic that decides the note's folder: the first by name.
    private func topic(of note: Note) -> Topic? {
        topics(of: note).first
    }

    /// Every group the note is in, by name: its own and those of its topics.
    private func groups(of note: Note) -> [TopicGroup] {
        var seen = Set<UUID>()
        return (note.groupIDs + topics(of: note).compactMap(\.groupID))
            .filter { seen.insert($0).inserted }
            .compactMap { groups[$0] }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The group that decides the note's folder: that of its first topic, else its first own group.
    private func group(of note: Note) -> TopicGroup? {
        if let topic = topic(of: note) { return topic.groupID.flatMap { groups[$0] } }
        return groups(of: note).first
    }

    // MARK: Markdown

    private func yaml(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private func referenceLines(_ references: [Reference]) -> [String] {
        var lines: [String] = []
        for ref in references {
            let title = ref.title.isEmpty ? ref.location : ref.title
            switch ref.kind {
            case .web:
                lines.append("- [\(title)](\(ref.location))")
            case .email:
                lines.append("- ✉️ [\(title)](\(ref.location))")
            case .file:
                lines.append("- 📄 **\(title)** — `\(ref.location)`")
            case .folder:
                lines.append("- 📁 **\(title)** — `\(ref.location)`")
            }
            let comment = ref.comment.trimmingCharacters(in: .whitespacesAndNewlines)
            if !comment.isEmpty {
                for line in comment.split(separator: "\n", omittingEmptySubsequences: false) {
                    lines.append("  > \(line)")
                }
            }
        }
        return lines
    }

    /// A note's text as Markdown, with each reference written out where it sits in the note:
    /// a link (or a picture) followed by your comments as a quote.
    public static func body(of note: Note, pictures: Bool = false) -> String {
        ReferenceMarks.replacing(in: note.text) { id in
            guard let ref = note.references.first(where: { $0.id == id }) else { return nil }
            return "\n" + markdown(for: ref, pictures: pictures) + "\n"
        }
    }

    /// References that have no place in the text; they are listed after it.
    public static func unplacedReferences(of note: Note) -> [Reference] {
        let placed = Set(ReferenceMarks.ids(in: note.text))
        return note.references.filter { !placed.contains($0.id) }
    }

    private static let pictureExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "svg"]

    public static func markdown(for ref: Reference, pictures: Bool = false) -> String {
        let title = (ref.title.isEmpty ? ref.location : ref.title)
            .replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        var lines: [String] = []
        switch ref.kind {
        case .web:
            lines.append("[\(title)](\(ref.location))")
        case .email:
            lines.append("✉️ [\(title)](\(ref.location))")
        case .file, .folder:
            let address = URL(fileURLWithPath: ref.location).absoluteString
            if pictures, ref.kind == .file, pictureExtensions.contains((ref.location as NSString).pathExtension.lowercased()) {
                lines.append("![\(title)](\(address))")
                lines.append("")
            }
            lines.append("\(ref.kind == .folder ? "📁" : "📄") [\(title)](\(address)) — `\(ref.location)`")
        }
        let comment = ref.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !comment.isEmpty {
            lines.append("")
            for line in comment.split(separator: "\n", omittingEmptySubsequences: false) {
                lines.append("> \(line)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// One note as a Markdown document with its details in a header block.
    public func markdown(for note: Note) -> String {
        var out = ["---", "title: \(yaml(note.title))"]
        out.append("created: \(LibraryCoding.isoString(note.createdAt))")
        out.append("updated: \(LibraryCoding.isoString(note.updatedAt))")
        let noteTopics = topics(of: note)
        if noteTopics.count == 1 {
            out.append("topic: \(yaml(noteTopics[0].name))")
        } else if noteTopics.count > 1 {
            out.append("topics: [\(noteTopics.map { yaml($0.name) }.joined(separator: ", "))]")
        }
        let noteGroups = groups(of: note)
        if noteGroups.count == 1 {
            out.append("group: \(yaml(noteGroups[0].name))")
        } else if noteGroups.count > 1 {
            out.append("groups: [\(noteGroups.map { yaml($0.name) }.joined(separator: ", "))]")
        }
        if let color = note.color { out.append("colour: \(color.rawValue)") }
        if note.vip { out.append("vip: true") }
        if note.starred { out.append("starred: true") }
        if let e = note.expiresAt { out.append("disappears: \(LibraryCoding.isoString(e))") }
        out.append("---")
        out.append("")
        out.append(Self.body(of: note).trimmingCharacters(in: .whitespacesAndNewlines))
        let loose = Self.unplacedReferences(of: note)
        if !loose.isEmpty {
            out.append("")
            out.append("## References")
            out.append("")
            out.append(contentsOf: referenceLines(loose))
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// Every given note in one Markdown document.
    public func combinedMarkdown(_ notes: [Note], exportedAt: Date = Date()) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .short

        var out = ["# MyNotes Export", "", "\(notes.count) notes · exported \(dateFormatter.string(from: exportedAt))", ""]
        for note in notes {
            out.append("---")
            out.append("")
            out.append("## \(note.title)")
            out.append("")
            var details = ["Created \(dateFormatter.string(from: note.createdAt))", "edited \(dateFormatter.string(from: note.updatedAt))"]
            let noteTopics = topics(of: note)
            if noteTopics.count == 1, let group = group(of: note) {
                details.append("topic: \(group.name) / \(noteTopics[0].name)")
            } else {
                if !noteTopics.isEmpty {
                    details.append("topic\(noteTopics.count == 1 ? "" : "s"): \(noteTopics.map(\.name).joined(separator: ", "))")
                }
                let noteGroups = groups(of: note)
                if !noteGroups.isEmpty {
                    details.append("group\(noteGroups.count == 1 ? "" : "s"): \(noteGroups.map(\.name).joined(separator: ", "))")
                }
            }
            if note.starred { details.append("starred") }
            if let e = note.expiresAt { details.append("disappears \(dateFormatter.string(from: e))") }
            out.append("*" + details.joined(separator: " · ") + "*")
            let body = note.bodyWithoutTitle
            if !body.isEmpty {
                out.append("")
                out.append(body)
            }
            if !note.references.isEmpty {
                out.append("")
                out.append("**References**")
                out.append("")
                out.append(contentsOf: referenceLines(note.references))
            }
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    // MARK: JSON

    /// A library holding only the given notes plus the topics and groups they use.
    public func json(_ notes: [Note]) throws -> Data {
        let usedTopics = Set(notes.flatMap(\.topicIDs))
        let keptTopics = library.topics.filter { usedTopics.contains($0.id) }
        let usedGroups = Set(keptTopics.compactMap(\.groupID) + notes.flatMap(\.groupIDs))
        let subset = Library(
            version: library.version,
            notes: notes,
            topics: keptTopics,
            groups: library.groups.filter { usedGroups.contains($0.id) },
            settings: library.settings,
            // Encrypted notes stay encrypted in a backup, so it needs what opens them.
            vault: notes.contains(where: \.isEncrypted) ? library.vault : nil
        )
        return try LibraryCoding.encode(subset)
    }

    // MARK: Folder of files

    public static func safeFileName(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines).union(.controlCharacters)
        var cleaned = name.unicodeScalars
            .map { forbidden.contains($0) ? "-" : String($0) }
            .joined()
            .trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.count > 80 {
            cleaned = String(cleaned.prefix(80)).trimmingCharacters(in: .whitespaces)
        }
        return cleaned.isEmpty ? "Untitled" : cleaned
    }

    /// Writes one Markdown file per note under `directory`, as Group/Topic/Title.md.
    /// Returns the files written, in the order of `notes`.
    @discardableResult
    public func writeMarkdownFolder(_ notes: [Note], to directory: URL) throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var used = Set<String>()
        var written: [URL] = []
        for note in notes {
            var folder = directory
            if let group = group(of: note) {
                folder.appendPathComponent(Self.safeFileName(group.name), isDirectory: true)
            }
            if let topic = topic(of: note) {
                folder.appendPathComponent(Self.safeFileName(topic.name), isDirectory: true)
            }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)

            let base = Self.safeFileName(note.title)
            var candidate = folder.appendingPathComponent(base + ".md")
            var n = 2
            // Compare without case: the default Mac file system treats "A.md" and "a.md" as one file.
            while used.contains(candidate.path.lowercased()) || fm.fileExists(atPath: candidate.path) {
                candidate = folder.appendingPathComponent("\(base) \(n).md")
                n += 1
            }
            used.insert(candidate.path.lowercased())
            try markdown(for: note).write(to: candidate, atomically: true, encoding: .utf8)
            written.append(candidate)
        }
        return written
    }
}
