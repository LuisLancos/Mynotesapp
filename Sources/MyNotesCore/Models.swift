import Foundation

/// A pointer from a note to something outside it: a web page, a document or a folder on this Mac.
/// Each reference carries its own comment, so you can write what matters about that page or file.
public struct Reference: Identifiable, Codable, Hashable {
    public enum Kind: String, Codable, CaseIterable {
        case web, file, folder
        /// A message in Mail. The location is Mail's own link to it, "message:<id>".
        case email
    }

    public var id: UUID
    public var kind: Kind
    public var title: String
    /// The URL string for a web page, the path for a file or folder, or Mail's link to a message.
    public var location: String
    /// Bookmark for a file or folder, so the pointer survives a rename or move.
    public var bookmark: Data?
    public var comment: String
    public var addedAt: Date
    /// How wide a picture is shown in the note, when it has been resized by hand.
    public var displayWidth: Double?

    public init(
        id: UUID = UUID(),
        kind: Kind,
        title: String,
        location: String,
        bookmark: Data? = nil,
        comment: String = "",
        addedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.location = location
        self.bookmark = bookmark
        self.comment = comment
        self.addedAt = addedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decode(Kind.self, forKey: .kind)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        location = try c.decode(String.self, forKey: .location)
        bookmark = try c.decodeIfPresent(Data.self, forKey: .bookmark)
        comment = try c.decodeIfPresent(String.self, forKey: .comment) ?? ""
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        displayWidth = try c.decodeIfPresent(Double.self, forKey: .displayWidth)
    }
}

/// A colour label for a note or a topic.
public enum NoteColor: String, Codable, CaseIterable, Identifiable {
    case red, orange, yellow, green, blue, purple, gray

    public var id: String { rawValue }

    public var label: String {
        self == .gray ? "Grey" : rawValue.capitalized
    }
}

public struct Note: Identifiable, Codable, Hashable {
    public var id: UUID
    /// The whole note. The first non-empty line is the title.
    public var text: String
    public var createdAt: Date
    public var updatedAt: Date
    public var starred: Bool
    /// A VIP note stays at the top of every list, whatever the sort order.
    public var vip: Bool
    /// The topics this note is filed under. A note can carry several.
    public var topicIDs: [UUID]
    /// Groups the note was put in directly. It also counts as being in the group of each of its topics.
    public var groupIDs: [UUID]
    public var color: NoteColor?
    public var references: [Reference]
    /// For an encrypted note: its text and references, encrypted. On disk the readable fields stay empty.
    public var sealed: Data?
    /// For an encrypted note: its title, kept readable so the note can be told apart while locked.
    /// Nil when titles of locked notes are not to be kept (see `LibrarySettings.showsLockedTitles`).
    public var lockedTitle: String?
    /// True while an encrypted note has been unlocked and its contents are readable in memory. Never saved.
    public var isOpen = false
    /// When set, the note disappears at this moment.
    public var expiresAt: Date?
    /// When set, the note is in the Trash.
    public var deletedAt: Date?
    /// Where an imported note came from, e.g. "mininote:<key>". Stops a second import duplicating it.
    public var sourceID: String?

    public init(
        id: UUID = UUID(),
        text: String = "",
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        starred: Bool = false,
        vip: Bool = false,
        topicID: UUID? = nil,
        topicIDs: [UUID] = [],
        groupIDs: [UUID] = [],
        color: NoteColor? = nil,
        references: [Reference] = [],
        expiresAt: Date? = nil,
        deletedAt: Date? = nil,
        sourceID: String? = nil
    ) {
        self.id = id
        self.sourceID = sourceID
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.starred = starred
        self.vip = vip
        self.topicIDs = topicID.map { first in [first] + topicIDs.filter { $0 != first } } ?? topicIDs
        self.groupIDs = groupIDs
        self.color = color
        self.references = references
        self.expiresAt = expiresAt
        self.deletedAt = deletedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        starred = try c.decodeIfPresent(Bool.self, forKey: .starred) ?? false
        vip = try c.decodeIfPresent(Bool.self, forKey: .vip) ?? false
        if let ids = try c.decodeIfPresent([UUID].self, forKey: .topicIDs) {
            topicIDs = ids
        } else {
            // Libraries saved before notes could have several topics.
            topicIDs = (try c.decodeIfPresent(UUID.self, forKey: .topicID)).map { [$0] } ?? []
        }
        groupIDs = try c.decodeIfPresent([UUID].self, forKey: .groupIDs) ?? []
        color = (try? c.decodeIfPresent(NoteColor.self, forKey: .color)) ?? nil
        references = try c.decodeIfPresent([Reference].self, forKey: .references) ?? []
        expiresAt = try c.decodeIfPresent(Date.self, forKey: .expiresAt)
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        sourceID = try c.decodeIfPresent(String.self, forKey: .sourceID)
        sealed = try c.decodeIfPresent(Data.self, forKey: .sealed)
        lockedTitle = sealed == nil ? nil : try c.decodeIfPresent(String.self, forKey: .lockedTitle)
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, createdAt, updatedAt, starred, vip, topicID, topicIDs, groupIDs, color, references, expiresAt, deletedAt, sourceID, sealed, lockedTitle
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        // An encrypted note never has its readable text or references written to disk.
        try c.encode(sealed == nil ? text : "", forKey: .text)
        try c.encode(sealed == nil ? references : [], forKey: .references)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(starred, forKey: .starred)
        if vip { try c.encode(vip, forKey: .vip) }
        try c.encode(topicIDs, forKey: .topicIDs)
        if !groupIDs.isEmpty { try c.encode(groupIDs, forKey: .groupIDs) }
        try c.encodeIfPresent(color, forKey: .color)
        try c.encodeIfPresent(expiresAt, forKey: .expiresAt)
        try c.encodeIfPresent(deletedAt, forKey: .deletedAt)
        try c.encodeIfPresent(sourceID, forKey: .sourceID)
        try c.encodeIfPresent(sealed, forKey: .sealed)
        if sealed != nil { try c.encodeIfPresent(lockedTitle, forKey: .lockedTitle) }
    }

    /// The first topic, for places that show or use only one.
    public var topicID: UUID? { topicIDs.first }

    public var isEncrypted: Bool { sealed != nil }
    /// Encrypted and still locked: the text cannot be shown.
    public var isConcealed: Bool { sealed != nil && !isOpen }

    /// The lines that have writing on them. The marks that place references are not writing.
    private var nonEmptyLines: [Substring] {
        plainText.split(whereSeparator: \.isNewline)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    public var title: String {
        if isConcealed { return lockedTitle ?? "Encrypted note" }
        guard let first = nonEmptyLines.first else {
            return references.first?.title.isEmpty == false ? references[0].title : "New Note"
        }
        return Self.withoutHeadingMarks(first)
    }

    /// A title or preview line without the "#" marks that make it a heading.
    private static func withoutHeadingMarks(_ line: Substring) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let hashes = trimmed.prefix { $0 == "#" }
        guard !hashes.isEmpty, hashes.count <= 6, trimmed.dropFirst(hashes.count).first == " " else { return trimmed }
        let rest = trimmed.dropFirst(hashes.count).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? trimmed : rest
    }

    /// The second non-empty line, shown under the title in the list.
    public var preview: String {
        let lines = nonEmptyLines
        guard lines.count > 1 else { return "" }
        let line = String(lines[1])
        // A task shows as a box and its words, not as "- [ ]".
        if let match = Tasks.pattern.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
            let ns = line as NSString
            let done = ns.substring(with: match.range(at: 1)) != " "
            return (done ? "☑ " : "☐ ") + ns.substring(with: match.range(at: 2)).replacingOccurrences(of: "**", with: "")
        }
        return Self.withoutHeadingMarks(lines[1])
            .replacingOccurrences(of: "**", with: "")
    }

    /// The text after the title line.
    public var bodyWithoutTitle: String {
        let plain = plainText
        guard let first = plain.split(whereSeparator: \.isNewline)
            .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return "" }
        return plain[first.endIndex...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isEmpty: Bool {
        sealed == nil && references.isEmpty && plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var isTrashed: Bool { deletedAt != nil }
}

public struct Topic: Identifiable, Codable, Hashable {
    public var id: UUID
    public var name: String
    public var groupID: UUID?
    public var color: NoteColor?

    public init(id: UUID = UUID(), name: String, groupID: UUID? = nil, color: NoteColor? = nil) {
        self.id = id
        self.name = name
        self.groupID = groupID
        self.color = color
    }
}

/// A group collects several topics, for example "Work" holding one topic per project.
public struct TopicGroup: Identifiable, Codable, Hashable {
    public var id: UUID
    public var name: String

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }
}

public enum ExpiredAction: String, Codable, CaseIterable {
    /// Expired notes go to the Trash, which empties itself after the retention period.
    case trash
    /// Expired notes are removed at once and cannot be recovered.
    case delete
}

public struct LibrarySettings: Codable, Equatable {
    public var expiredAction: ExpiredAction
    public var trashRetentionDays: Int
    /// Whether an encrypted note keeps its title readable, so it shows in the list while locked.
    /// The title is then stored without encryption; the rest of the note never is.
    public var showsLockedTitles: Bool

    public init(expiredAction: ExpiredAction = .trash, trashRetentionDays: Int = 30, showsLockedTitles: Bool = true) {
        self.expiredAction = expiredAction
        self.trashRetentionDays = trashRetentionDays
        self.showsLockedTitles = showsLockedTitles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        expiredAction = try c.decodeIfPresent(ExpiredAction.self, forKey: .expiredAction) ?? .trash
        trashRetentionDays = try c.decodeIfPresent(Int.self, forKey: .trashRetentionDays) ?? 30
        showsLockedTitles = try c.decodeIfPresent(Bool.self, forKey: .showsLockedTitles) ?? true
    }
}

/// Everything the app stores, as one document.
public struct Library: Codable, Equatable {
    public var version: Int
    public var notes: [Note]
    public var topics: [Topic]
    public var groups: [TopicGroup]
    public var settings: LibrarySettings
    /// Present once a password for encrypted notes has been set.
    public var vault: VaultRecord?

    public init(
        version: Int = 1,
        notes: [Note] = [],
        topics: [Topic] = [],
        groups: [TopicGroup] = [],
        settings: LibrarySettings = LibrarySettings(),
        vault: VaultRecord? = nil
    ) {
        self.vault = vault
        self.version = version
        self.notes = notes
        self.topics = topics
        self.groups = groups
        self.settings = settings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        notes = try c.decodeIfPresent([Note].self, forKey: .notes) ?? []
        topics = try c.decodeIfPresent([Topic].self, forKey: .topics) ?? []
        groups = try c.decodeIfPresent([TopicGroup].self, forKey: .groups) ?? []
        settings = try c.decodeIfPresent(LibrarySettings.self, forKey: .settings) ?? LibrarySettings()
        vault = try c.decodeIfPresent(VaultRecord.self, forKey: .vault)
    }
}

public enum TextFormats {
    /// JSON laid out with indentation, or nil when the text is not JSON.
    public static func prettyJSON(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first == "{" || first == "[",
              let object = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let pretty = String(data: data, encoding: .utf8)
        else { return nil }
        return pretty
    }
}

public enum LibraryCoding {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let whole: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func encode(_ library: Library) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(fractional.string(from: date))
        }
        return try encoder.encode(library)
    }

    public static func decode(_ data: Data) throws -> Library {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            if let d = fractional.date(from: s) ?? whole.date(from: s) { return d }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unreadable date: \(s)")
        }
        return try decoder.decode(Library.self, from: data)
    }

    public static func isoString(_ date: Date) -> String {
        whole.string(from: date)
    }
}
