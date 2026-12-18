import CryptoKit
import Foundation
import MyNotesCore

/// One piece of what a tool gives back: words, or a picture.
public enum ContentBlock: Equatable {
    case text(String)
    case image(Data, mimeType: String)
}

public struct ToolResult {
    public var content: [ContentBlock]
    public var isError: Bool

    public init(_ content: [ContentBlock], isError: Bool = false) {
        self.content = content
        self.isError = isError
    }

    public static func error(_ message: String) -> ToolResult { ToolResult([.text(message)], isError: true) }

    public var text: String {
        content.compactMap { if case .text(let t) = $0 { return t } else { return nil } }.joined(separator: "\n")
    }
    public var imageCount: Int {
        content.filter { if case .image = $0 { return true } else { return false } }.count
    }
}

/// What agents can do with the notes: search them, read one with everything in it, and open
/// one of its attachments. It only reads. Encrypted notes and notes in the Trash are never shown.
public final class NotesConnector {
    public let dataDirectory: URL
    private let now: () -> Date
    private var store: NotesStore?
    private var loadedStamp: Date?
    /// Words read from pictures, by file and its date, so a picture is read once.
    private var pictureText: [String: String] = [:]

    /// The most pictures, and video frames, put in one answer to read_note.
    public var picturesPerNote = 6
    public var videoFramesPerNote = 3

    public init(dataDirectory: URL, now: @escaping () -> Date = Date.init) {
        self.dataDirectory = dataDirectory
        self.now = now
    }

    public var notesFile: URL { dataDirectory.appendingPathComponent("notes.json") }

    /// The library as it is on disk now: read again whenever the app has saved it since.
    private func current() -> NotesStore? {
        let stamp = (try? notesFile.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if store == nil || stamp != loadedStamp {
            guard FileManager.default.fileExists(atPath: notesFile.path) else { return nil }
            let fresh = NotesStore(fileURL: notesFile, now: now, readOnly: true)
            if fresh.lastError != nil, store != nil { return store }
            store = fresh
            loadedStamp = stamp
        }
        return store
    }

    /// Notes an agent may see.
    private static func shareable(_ note: Note) -> Bool {
        !note.isEncrypted && !note.isTrashed
    }

    // MARK: Search

    public func search(_ text: String, limit: Int = 10) -> ToolResult {
        guard let store = current() else { return .error("No notes were found on this Mac.") }
        let limit = max(1, min(limit, 50))
        let query = SearchQuery.parse(text, now: store.now(), calendar: store.calendar)
        var found = store.notes(filter: .all, query: query).filter(Self.shareable)
        // With no words to rank by, the newest first: the app's own order puts VIP notes on top,
        // which agents asking for recent notes do not expect.
        if query.positiveTerms.isEmpty { found.sort { $0.updatedAt > $1.updatedAt } }
        var lines: [String] = []
        if !query.problems.isEmpty { lines.append("Note: " + query.problems.joined(separator: " ")) }
        if found.isEmpty {
            lines.append(query.isEmpty ? "There are no notes." : "No notes match “\(text)”.")
            return ToolResult([.text(lines.joined(separator: "\n"))])
        }
        let shown = Array(found.prefix(limit))
        let order = query.positiveTerms.isEmpty ? "most recently edited first" : "best match first"
        lines.append("\(found.count) note\(found.count == 1 ? "" : "s") \(query.isEmpty ? "in all" : "match “\(text)”") (\(order)\(found.count > shown.count ? ", showing \(shown.count)" : "")):")
        for (i, note) in shown.enumerated() {
            lines.append("")
            lines.append("\(i + 1). \(note.title)")
            lines.append("   id: \(note.id.uuidString)")
            lines.append("   " + details(of: note, in: store).joined(separator: " · "))
            if !query.isEmpty, let match = note.searchMatch(query: query, now: store.now(), calendar: store.calendar), !match.line.isEmpty {
                let place: String
                switch match.place {
                case .title: place = "title"
                case .body: place = "text"
                case .card: place = "attachment"
                case .task: place = "task"
                }
                lines.append("   found in the \(place): “\(match.line)”")
            } else if !note.preview.isEmpty {
                lines.append("   begins: “\(Redact.preview(note.preview))”")
            }
            let holds = contents(of: note)
            if !holds.isEmpty { lines.append("   holds: " + holds) }
        }
        lines.append("")
        lines.append("Use read_note with an id to read a whole note, with its pictures, videos, files and links.")
        return ToolResult([.text(lines.joined(separator: "\n"))])
    }

    private func details(of note: Note, in store: NotesStore) -> [String] {
        var parts = ["edited \(Self.date(note.updatedAt))", "created \(Self.date(note.createdAt))"]
        let topics = note.topicIDs.compactMap { store.topic($0)?.name }
        if !topics.isEmpty { parts.append("topics: " + topics.joined(separator: ", ")) }
        let groups = note.groupIDs.compactMap { id in store.library.groups.first { $0.id == id }?.name }
        if !groups.isEmpty { parts.append("groups: " + groups.joined(separator: ", ")) }
        if note.vip { parts.append("VIP") }
        if note.starred { parts.append("starred") }
        let progress = store.taskProgress(of: note)
        if !progress.isEmpty {
            parts.append("tasks: \(progress.done) of \(progress.total) done" + (progress.overdue > 0 ? ", \(progress.overdue) late" : ""))
        }
        return parts
    }

    /// "2 pictures, 1 video, 3 links"
    private func contents(of note: Note) -> String {
        var counts: [AttachmentKind: Int] = [:]
        for ref in note.references { counts[kind(of: ref), default: 0] += 1 }
        let order: [AttachmentKind] = [.picture, .video, .audio, .pdf, .document, .text, .file, .folder, .link, .email]
        return order.compactMap { kind in
            guard let n = counts[kind] else { return nil }
            let name = kind.label.lowercased()
            return "\(n) \(name)\(n == 1 ? "" : (name.hasSuffix("s") ? "es" : "s"))"
        }.joined(separator: ", ")
    }

    private func kind(of ref: Reference) -> AttachmentKind { ref.attachmentKind }

    /// The note's attachments in the order they sit in its text; any without a place come last.
    private func ordered(_ note: Note) -> [Reference] {
        let byID = Dictionary(note.references.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<UUID>()
        var out: [Reference] = []
        for id in ReferenceMarks.ids(in: note.placedText) where !seen.contains(id) {
            if let ref = byID[id] { out.append(ref); seen.insert(id) }
        }
        out += note.references.filter { !seen.contains($0.id) }
        return out
    }

    // MARK: Reading a note

    private func find(_ id: String, in store: NotesStore) -> Note? {
        let wanted = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if let uuid = UUID(uuidString: wanted) { return store.note(uuid) }
        let lower = wanted.lowercased()
        if lower.count >= 6, let note = store.library.notes.first(where: { $0.id.uuidString.lowercased().hasPrefix(lower) }) {
            return note
        }
        // A title works too, when only one note has it.
        let titled = store.library.notes.filter { Self.shareable($0) && $0.title.compare(wanted, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        return titled.count == 1 ? titled[0] : nil
    }

    public func readNote(_ id: String, includeMedia: Bool = true) async -> ToolResult {
        guard let store = current() else { return .error("No notes were found on this Mac.") }
        guard let note = find(id, in: store) else { return .error("There is no note with the id “\(id)”. Search first, then use an id from the results.") }
        guard Self.shareable(note) else {
            return .error(note.isEncrypted ? "That note is encrypted, so it is not shared with agents." : "That note is in the Trash.")
        }
        var text = ["# \(note.title)", "", "id: \(note.id.uuidString)", details(of: note, in: store).joined(separator: " · ")]
        if let expires = note.expiresAt { text.append("disappears: \(Self.date(expires))") }

        let refs = ordered(note)
        let numbers = Dictionary(uniqueKeysWithValues: refs.enumerated().map { ($1.id, $0 + 1) })
        text.append("")
        text.append("---")
        text.append("")
        // The text, with each card shown where it sits.
        let body = ReferenceMarks.replacing(in: note.placedText) { id in
            guard let ref = refs.first(where: { $0.id == id }), let n = numbers[id] else { return nil }
            return "[\(self.kind(of: ref).label) \(n): \(Self.name(of: ref))]"
        }
        text.append(body.trimmingCharacters(in: .whitespacesAndNewlines))

        var blocks: [ContentBlock] = []
        var media: [ContentBlock] = []
        var picturesSent = 0
        var framesSent = 0
        if !refs.isEmpty {
            text.append("")
            text.append("---")
            text.append("")
            text.append("Attachments (get_attachment with the note id and an attachment id gives the full file):")
            for (i, ref) in refs.enumerated() {
                let kind = self.kind(of: ref)
                var entry = ["", "\(i + 1). \(kind.label): \(Self.name(of: ref))", "   attachment id: \(ref.id.uuidString)"]
                let resolved = ReferenceFactory.resolve(ref)
                switch ref.kind {
                case .web:
                    entry.append("   address: \(ref.location)")
                    if includeMedia, picturesSent < picturesPerNote, let preview = websitePreview(for: ref.location),
                       let picture = Media.picture(at: preview, maxSide: 800) {
                        media.append(.text("Preview of link \(i + 1), \(Self.name(of: ref)):"))
                        media.append(.image(picture.data, mimeType: picture.mimeType))
                        picturesSent += 1
                        entry.append("   a preview picture of the page is included below")
                    }
                case .email:
                    entry.append("   Mail's link to the message: \(ref.location)")
                    entry.append("   (the message itself stays in Mail; only its subject is here)")
                case .file, .folder:
                    let path = resolved.url?.path ?? ref.location
                    entry.append("   path: \(Redact.path(path))")
                    if !resolved.exists {
                        entry.append("   (the file is no longer there)")
                    } else if let url = resolved.url {
                        if let size = Media.size(ofFileAt: url), ref.kind == .file { entry.append("   size: \(size)") }
                        switch kind {
                        case .picture:
                            let words = readPicture(url)
                            if !words.isEmpty { entry.append("   words in the picture: " + Self.clip(words, 1500).replacingOccurrences(of: "\n", with: " / ")) }
                            if includeMedia, picturesSent < picturesPerNote, let picture = Media.picture(at: url, maxSide: 1200) {
                                media.append(.text("Picture \(i + 1), \(Self.name(of: ref)):"))
                                media.append(.image(picture.data, mimeType: picture.mimeType))
                                picturesSent += 1
                                entry.append("   the picture is included below")
                            }
                        case .video:
                            let wanted = includeMedia && framesSent < videoFramesPerNote ? 1 : 0
                            if let video = await Media.video(at: url, frames: wanted, maxSide: 960) {
                                entry.append("   length: \(Media.duration(video.seconds))" + (video.pixelWidth > 0 ? ", \(video.pixelWidth)×\(video.pixelHeight)" : ""))
                                for frame in video.frames {
                                    media.append(.text("A frame of video \(i + 1), \(Self.name(of: ref)), at \(Media.duration(frame.seconds)):"))
                                    media.append(.image(frame.picture.data, mimeType: frame.picture.mimeType))
                                    framesSent += 1
                                    entry.append("   a frame is included below; get_attachment gives more")
                                }
                            }
                        case .audio:
                            if let seconds = await Media.duration(ofAudioAt: url) { entry.append("   length: \(Media.duration(seconds))") }
                        case .pdf:
                            if let pdf = Media.pdf(at: url) { entry.append("   \(pdf.pages) page\(pdf.pages == 1 ? "" : "s"); get_attachment gives its text") }
                        case .text, .document:
                            entry.append("   get_attachment gives its text")
                        default:
                            break
                        }
                    }
                }
                let comment = ref.comment.trimmingCharacters(in: .whitespacesAndNewlines)
                if !comment.isEmpty {
                    entry.append("   comment: " + comment.replacingOccurrences(of: "\n", with: "\n   "))
                }
                text.append(contentsOf: entry)
            }
            let pictures = refs.filter { kind(of: $0) == .picture }.count
            if includeMedia, pictures > picturesSent, picturesSent >= picturesPerNote {
                text.append("")
                text.append("Only \(picturesPerNote) pictures are included here; get_attachment gives the others.")
            }
        }
        blocks.append(.text(text.joined(separator: "\n")))
        blocks.append(contentsOf: media)
        return ToolResult(blocks)
    }

    // MARK: Tasks

    /// The note an agent means, if it may be changed: its id and title, or why not.
    public func editableNote(_ id: String) -> (id: UUID, title: String)? {
        guard let store = current(), let note = find(id, in: store), Self.shareable(note) else { return nil }
        return (note.id, note.title)
    }

    public enum TaskScope: String { case all, important }
    public enum TaskState: String { case open, done, all }

    /// Tasks, note by note: each note is an epic. Late notes first, then by the next date due.
    public func tasks(query text: String = "", scope: TaskScope = .all, state: TaskState = .open, limit: Int = 30) -> ToolResult {
        guard let store = current() else { return .error("No notes were found on this Mac.") }
        let query = SearchQuery.parse(text, now: store.now(), calendar: store.calendar)
        let today = store.calendar.startOfDay(for: store.now())
        var epics: [(note: Note, tasks: [NoteTask], progress: TaskProgress)] = []
        for note in store.notes(filter: .all, query: query) where Self.shareable(note) {
            if scope == .important, !(note.vip || note.starred) { continue }
            let all = store.tasks(of: note)
            let shown = all.filter { state == .all || (state == .open ? !$0.done : $0.done) }
            guard !shown.isEmpty else { continue }
            epics.append((note, shown, store.taskProgress(of: note)))
        }
        epics.sort { a, b in
            if a.note.vip != b.note.vip { return a.note.vip }
            if (a.progress.overdue > 0) != (b.progress.overdue > 0) { return a.progress.overdue > 0 }
            if a.progress.nextDue != b.progress.nextDue { return (a.progress.nextDue ?? .distantFuture) < (b.progress.nextDue ?? .distantFuture) }
            return a.note.updatedAt > b.note.updatedAt
        }
        let count = epics.reduce(0) { $0 + $1.tasks.count }
        let late = epics.reduce(0) { $0 + $1.tasks.filter { !$0.done && ($0.due ?? .distantFuture) < today }.count }
        let which = state == .all ? "" : state.rawValue + " "
        let whose = scope == .important ? " in VIP and starred notes" : ""
        guard !epics.isEmpty else { return ToolResult([.text("No \(which)tasks\(whose)\(text.isEmpty ? "" : " in notes matching “\(text)”").")]) }
        let shown = epics.prefix(max(1, min(limit, 100)))
        let lateWords = state == .done ? "" : (late > 0 ? " (\(late) late)" : " (none late)")
        var lines = ["\(count) \(which)task\(count == 1 ? "" : "s")\(lateWords) in \(epics.count) note\(epics.count == 1 ? "" : "s")\(whose)\(epics.count > shown.count ? ", showing \(shown.count) notes" : ""):"]
        for epic in shown {
            lines.append("")
            var head = "\(epic.note.title) — id \(epic.note.id.uuidString) · \(epic.progress.done) of \(epic.progress.total) done"
            if epic.note.vip { head += " · VIP" }
            if epic.note.starred { head += " · starred" }
            lines.append(head)
            for task in epic.tasks {
                var line = "  line \(task.line): [\(task.done ? "x" : " ")] \(task.text)"
                if let due = task.due {
                    line += " — due \(Self.day(due))"
                    if !task.done, due < today { line += ", late" }
                }
                lines.append(line)
            }
        }
        lines.append("")
        lines.append("update_task changes a task by its note id and line; add_task adds one.")
        return ToolResult([.text(lines.joined(separator: "\n"))])
    }

    static func day(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd (EEE)"
        return f.string(from: date)
    }

    // MARK: One attachment

    public func attachment(noteID: String, attachmentID: String) async -> ToolResult {
        guard let store = current() else { return .error("No notes were found on this Mac.") }
        guard let note = find(noteID, in: store), Self.shareable(note) else {
            return .error("There is no note with the id “\(noteID)” that can be shared.")
        }
        let wanted = attachmentID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let refs = ordered(note)
        let index: Int? = {
            if let n = Int(wanted), n >= 1, n <= refs.count { return n - 1 }
            return refs.firstIndex { $0.id.uuidString.lowercased() == wanted || (wanted.count >= 6 && $0.id.uuidString.lowercased().hasPrefix(wanted)) }
        }()
        guard let index else { return .error("That note has no attachment “\(attachmentID)”. read_note lists them.") }
        let ref = refs[index]
        let kind = self.kind(of: ref)
        var head = ["\(kind.label) \(index + 1) of “\(note.title)”: \(Self.name(of: ref))"]
        let comment = ref.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !comment.isEmpty { head.append("comment: \(comment)") }

        switch ref.kind {
        case .web:
            head.append("address: \(ref.location)")
            head.append("(MyNotes keeps the address, not the page; open the address to read the page.)")
            var blocks: [ContentBlock] = [.text(head.joined(separator: "\n"))]
            if let preview = websitePreview(for: ref.location), let picture = Media.picture(at: preview, maxSide: 1200) {
                blocks.append(.image(picture.data, mimeType: picture.mimeType))
            }
            return ToolResult(blocks)
        case .email:
            head.append("Mail's link to the message: \(ref.location)")
            head.append("(The message itself stays in Mail and is not shared.)")
            return ToolResult([.text(head.joined(separator: "\n"))])
        case .file, .folder:
            let resolved = ReferenceFactory.resolve(ref)
            guard resolved.exists, let url = resolved.url else {
                head.append("path: \(Redact.path(ref.location))")
                head.append("(The file is no longer there.)")
                return ToolResult([.text(head.joined(separator: "\n"))], isError: true)
            }
            head.append("path: \(Redact.path(url.path))")
            if let size = Media.size(ofFileAt: url), ref.kind == .file { head.append("size: \(size)") }
            switch kind {
            case .folder:
                let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
                let names = items.map { $0.lastPathComponent + ((try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? "/" : "") }.sorted()
                head.append("\(names.count) item\(names.count == 1 ? "" : "s") in the folder:")
                head.append(contentsOf: names.prefix(300).map { "- \($0)" })
                if names.count > 300 { head.append("… and \(names.count - 300) more") }
                return ToolResult([.text(head.joined(separator: "\n"))])
            case .picture:
                guard let picture = Media.picture(at: url, maxSide: 1568) else {
                    return ToolResult([.text(head.joined(separator: "\n") + "\n(The picture could not be read.)")], isError: true)
                }
                head.append("sent at \(picture.pixelWidth)×\(picture.pixelHeight)")
                let words = readPicture(url)
                if !words.isEmpty { head.append("words in the picture:\n" + Self.clip(words, 8000)) }
                return ToolResult([.text(head.joined(separator: "\n")), .image(picture.data, mimeType: picture.mimeType)])
            case .video:
                guard let video = await Media.video(at: url, frames: 4, maxSide: 1024) else {
                    return ToolResult([.text(head.joined(separator: "\n") + "\n(The video could not be read.)")], isError: true)
                }
                head.append("length: \(Media.duration(video.seconds))" + (video.pixelWidth > 0 ? ", \(video.pixelWidth)×\(video.pixelHeight)" : ""))
                head.append("\(video.frames.count) frames from through the video follow.")
                var blocks: [ContentBlock] = [.text(head.joined(separator: "\n"))]
                for frame in video.frames {
                    blocks.append(.text("At \(Media.duration(frame.seconds)):"))
                    blocks.append(.image(frame.picture.data, mimeType: frame.picture.mimeType))
                }
                return ToolResult(blocks)
            case .audio:
                if let seconds = await Media.duration(ofAudioAt: url) { head.append("length: \(Media.duration(seconds))") }
                head.append("(Sound is not sent; the file is at the path above.)")
                return ToolResult([.text(head.joined(separator: "\n"))])
            case .pdf:
                guard let pdf = Media.pdf(at: url) else { return ToolResult([.text(head.joined(separator: "\n") + "\n(The PDF could not be read.)")], isError: true) }
                head.append("\(pdf.pages) page\(pdf.pages == 1 ? "" : "s")")
                head.append("")
                head.append(pdf.text.isEmpty ? "(No text in this PDF: it may be scanned pages.)" : Self.clip(pdf.text, 100_000))
                return ToolResult([.text(head.joined(separator: "\n"))])
            case .text, .document:
                guard let body = Media.text(ofFileAt: url, kind: kind) else { return ToolResult([.text(head.joined(separator: "\n") + "\n(The file could not be read.)")], isError: true) }
                head.append("")
                head.append(Self.clip(body, 100_000))
                return ToolResult([.text(head.joined(separator: "\n"))])
            default:
                head.append("(This kind of file is not read here; it is at the path above.)")
                return ToolResult([.text(head.joined(separator: "\n"))])
            }
        }
    }

    // MARK: Helpers

    private func readPicture(_ url: URL) -> String {
        let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(stamp)"
        if let known = pictureText[key] { return known }
        let words = Media.text(inPictureAt: url).trimmingCharacters(in: .whitespacesAndNewlines)
        pictureText[key] = words
        return words
    }

    /// The picture the app saved for a link's preview, if it has one.
    private func websitePreview(for address: String) -> URL? {
        let name = SHA256.hash(data: Data(address.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let url = dataDirectory.appendingPathComponent("Previews", isDirectory: true).appendingPathComponent(name + ".jpg")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private static func name(of ref: Reference) -> String {
        let title = ref.cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        return ref.kind == .file || ref.kind == .folder ? (ref.location as NSString).lastPathComponent : ref.location
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "\n… (cut at \(limit) characters)"
    }

    static func date(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }
}
