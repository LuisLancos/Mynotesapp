import Combine
import CryptoKit
import Foundation

public enum NoteFilter: Hashable {
    case all
    case vip
    case starred
    case expiring
    case unfiled
    case trash
    case encrypted
    /// Notes with tasks still to do.
    case tasks
    case color(NoteColor)
    case topic(UUID)
    case group(UUID)
}

public enum NoteSort: String, CaseIterable, Identifiable {
    case updated, created, title

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .updated: return "Date Edited"
        case .created: return "Date Created"
        case .title: return "Title"
        }
    }
}

public enum NoteGrouping: String, CaseIterable, Identifiable {
    case none, created, topic, group

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .none: return "None"
        case .created: return "Date Created"
        case .topic: return "Topic"
        case .group: return "Group"
        }
    }
}

public struct NoteSection: Identifiable {
    public var id: String
    public var title: String
    public var notes: [Note]
}

public struct NoteCounts {
    public var all = 0
    public var vip = 0
    public var starred = 0
    public var expiring = 0
    public var unfiled = 0
    public var trash = 0
    public var encrypted = 0
    /// Tasks still to do, across all notes, and how many of them are late.
    public var openTasks = 0
    public var overdueTasks = 0
    /// The same, only in VIP and starred notes.
    public var importantOpenTasks = 0
    public var importantOverdueTasks = 0
    public var byColor: [NoteColor: Int] = [:]
    public var byTopic: [UUID: Int] = [:]
    public var byGroup: [UUID: Int] = [:]
}

public struct SweepResult: Equatable {
    public var expired = 0
    public var purged = 0
}

/// Holds the library in memory and keeps the JSON file on disk in step with it.
public final class NotesStore: ObservableObject {
    @Published public private(set) var library: Library
    @Published public var lastError: String?

    public let fileURL: URL
    /// True when no library file existed at launch.
    public let isNewLibrary: Bool
    public var now: () -> Date
    public var calendar: Calendar

    private let saveDelay: TimeInterval
    private var pendingSave: DispatchWorkItem?

    /// The key for encrypted notes, held only in memory and only while they are unlocked.
    private var vaultKey: SymmetricKey?
    /// True while encrypted notes can be read and edited.
    @Published public private(set) var isUnlocked = false
    /// How much work turning the password into a key takes. Tests lower it to stay quick.
    public var passwordIterations = NoteVault.defaultIterations

    /// True when this store only reads the library, as the helper for AI agents does: it never
    /// writes the notes file, its backup or anything else.
    public let isReadOnly: Bool

    public init(
        fileURL: URL,
        saveDelay: TimeInterval = 0.6,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .current,
        readOnly: Bool = false
    ) {
        self.fileURL = fileURL
        self.saveDelay = saveDelay
        self.now = now
        self.calendar = calendar
        self.isReadOnly = readOnly

        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        if !readOnly { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }

        var loaded = Library()
        var isNew = false
        var problem: String?
        if fm.fileExists(atPath: fileURL.path) {
            do {
                loaded = try LibraryCoding.decode(try Data(contentsOf: fileURL))
                if readOnly { throw ReadOnlyLoaded() }
                // Keep the last file that loaded cleanly, in case a later save goes wrong.
                let backup = dir.appendingPathComponent("notes.backup.json")
                try? fm.removeItem(at: backup)
                try? fm.copyItem(at: fileURL, to: backup)
            } catch is ReadOnlyLoaded {
                // Loaded for reading only: no backup is made.
            } catch {
                if readOnly {
                    problem = "Your notes file could not be read. (\(error.localizedDescription))"
                    self.library = loaded
                    self.isNewLibrary = false
                    self.lastError = problem
                    return
                }
                // Never overwrite a file we could not read: set it aside and start empty.
                let aside = dir.appendingPathComponent("notes.unreadable-\(Int(now().timeIntervalSince1970)).json")
                try? fm.moveItem(at: fileURL, to: aside)
                problem = "Your notes file could not be read. It was kept as \(aside.lastPathComponent) and a new, empty library was started. (\(error.localizedDescription))"
            }
        } else {
            isNew = true
        }
        self.library = loaded
        self.isNewLibrary = isNew
        self.lastError = problem
    }

    // MARK: Saving

    private struct ReadOnlyLoaded: Error {}

    private func scheduleSave() {
        guard !isReadOnly else { return }
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + saveDelay, execute: work)
    }

    /// Writes any pending change to disk now.
    public func flush() {
        guard pendingSave != nil else { return }
        saveNow()
    }

    private func saveNow() {
        guard !isReadOnly else { return }
        pendingSave?.cancel()
        pendingSave = nil
        do {
            try LibraryCoding.encode(library).write(to: fileURL, options: .atomic)
        } catch {
            lastError = "Could not save your notes: \(error.localizedDescription)"
        }
    }

    // MARK: Lookup

    private func index(of id: UUID) -> Int? {
        library.notes.firstIndex { $0.id == id }
    }

    public func note(_ id: UUID) -> Note? {
        index(of: id).map { library.notes[$0] }
    }

    public func notes(withIDs ids: Set<UUID>) -> [Note] {
        library.notes.filter { ids.contains($0.id) }
    }

    /// Every note that is not in the Trash.
    public var activeNotes: [Note] {
        library.notes.filter { !$0.isTrashed }
    }

    public func topic(_ id: UUID?) -> Topic? {
        guard let id else { return nil }
        return library.topics.first { $0.id == id }
    }

    public var topicNames: [UUID: String] {
        Dictionary(library.topics.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
    }

    public var sortedGroups: [TopicGroup] {
        library.groups.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Topics in the given group, or the topics that belong to no group when `groupID` is nil.
    public func topics(inGroup groupID: UUID?) -> [Topic] {
        let known = Set(library.groups.map(\.id))
        return library.topics
            .filter { topic in
                if let groupID { return topic.groupID == groupID }
                return topic.groupID == nil || !known.contains(topic.groupID!)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Notes

    @discardableResult
    public func createNote(text: String = "", topicID: UUID? = nil, groupID: UUID? = nil) -> UUID {
        let note = Note(text: text, createdAt: now(), topicID: topicID, groupIDs: groupID.map { [$0] } ?? [])
        library.notes.append(note)
        scheduleSave()
        return note.id
    }

    /// Changes one note. `touch` marks it as edited, which moves it up a list sorted by edit date.
    public func updateNote(_ id: UUID, touch: Bool = true, _ body: (inout Note) -> Void) {
        guard let i = index(of: id) else { return }
        var note = library.notes[i]
        body(&note)
        settle(&note, from: library.notes[i])
        guard note != library.notes[i] else { return }
        if touch { note.updatedAt = now() }
        library.notes[i] = note
        scheduleSave()
    }

    public func setText(_ id: UUID, _ text: String) {
        updateNote(id) { $0.text = text }
    }

    /// References taken out of a note by deleting their card, kept until the app quits so that
    /// Undo, or pasting the card somewhere else, can bring them back.
    private var removedReferences: [UUID: Reference] = [:]

    /// Sets a note's text as the editor holds it, where a mark stands for each reference.
    /// A reference whose mark is gone was deleted along with it; a mark that comes back
    /// (Undo, or a card cut from another note) brings its reference back.
    public func setBody(_ id: UUID, _ text: String) {
        guard let current = note(id) else { return }
        let marked = ReferenceMarks.ids(in: text)
        let kept = Set(marked)
        let dropped = current.references.filter { !kept.contains($0.id) }
        let have = Set(current.references.map(\.id))
        var returning: [Reference] = []
        for refID in marked where !have.contains(refID) && !returning.contains(where: { $0.id == refID }) {
            if let back = removedReferences[refID] ?? reference(anywhere: refID) { returning.append(back) }
        }
        updateNote(id) { note in
            note.text = text
            note.references.removeAll { !kept.contains($0.id) }
            note.references.append(contentsOf: returning)
        }
        // Only forget and remember once the change has really been made (a locked note refuses it).
        guard let after = self.note(id), after.text == text else { return }
        for reference in dropped { removedReferences[reference.id] = reference }
    }

    private func reference(anywhere refID: UUID) -> Reference? {
        for note in library.notes where !note.isConcealed {
            if let found = note.references.first(where: { $0.id == refID }) { return found }
        }
        return nil
    }

    private func updateNotes(_ ids: Set<UUID>, _ body: (inout Note) -> Void) {
        guard !ids.isEmpty else { return }
        var notes = library.notes
        var changed = false
        for i in notes.indices where ids.contains(notes[i].id) {
            let before = notes[i]
            body(&notes[i])
            settle(&notes[i], from: before)
            if notes[i] != before { changed = true }
        }
        guard changed else { return }
        library.notes = notes
        scheduleSave()
    }

    public func setStarred(_ ids: Set<UUID>, _ starred: Bool) {
        updateNotes(ids) { $0.starred = starred }
    }

    /// VIP notes stay at the top of every list.
    public func setVIP(_ ids: Set<UUID>, _ vip: Bool) {
        updateNotes(ids) { $0.vip = vip }
    }

    /// Files the notes under this one topic only, or under none.
    public func setTopic(_ ids: Set<UUID>, _ topicID: UUID?) {
        updateNotes(ids) { $0.topicIDs = topicID.map { [$0] } ?? [] }
    }

    /// Takes the notes out of every topic and group.
    public func clearTopicsAndGroups(_ ids: Set<UUID>) {
        updateNotes(ids) {
            $0.topicIDs = []
            $0.groupIDs = []
        }
    }

    /// Puts the notes in a group directly, keeping the topics and groups they already have.
    public func assignGroup(_ groupID: UUID, to ids: Set<UUID>) {
        guard library.groups.contains(where: { $0.id == groupID }) else { return }
        updateNotes(ids) { if !$0.groupIDs.contains(groupID) { $0.groupIDs.append(groupID) } }
    }

    public func unassignGroup(_ groupID: UUID, from ids: Set<UUID>) {
        updateNotes(ids) { $0.groupIDs.removeAll { $0 == groupID } }
    }

    /// Adds a topic to the notes, keeping the topics they already have.
    public func assignTopic(_ topicID: UUID, to ids: Set<UUID>) {
        guard library.topics.contains(where: { $0.id == topicID }) else { return }
        updateNotes(ids) { if !$0.topicIDs.contains(topicID) { $0.topicIDs.append(topicID) } }
    }

    public func unassignTopic(_ topicID: UUID, from ids: Set<UUID>) {
        updateNotes(ids) { $0.topicIDs.removeAll { $0 == topicID } }
    }

    public func setColor(_ ids: Set<UUID>, _ color: NoteColor?) {
        updateNotes(ids) { $0.color = color }
    }

    /// Makes the notes disappear at `date`, or keeps them for good when `date` is nil.
    /// A locked encrypted note cannot be set to disappear: that would delete it unread.
    public func setExpiry(_ ids: Set<UUID>, _ date: Date?) {
        updateNotes(ids) { note in
            if date != nil, note.isConcealed { return }
            note.expiresAt = date
        }
    }

    /// Removes a note that has no text and no references. Returns true if it was removed.
    @discardableResult
    public func discardIfEmpty(_ id: UUID) -> Bool {
        guard let i = index(of: id), library.notes[i].isEmpty else { return false }
        library.notes.remove(at: i)
        scheduleSave()
        return true
    }

    // MARK: Trash

    /// True when any of the notes is encrypted and locked. Those cannot be deleted until they are unlocked.
    public func hasLockedNotes(among ids: Set<UUID>) -> Bool {
        library.notes.contains { ids.contains($0.id) && $0.isConcealed }
    }

    /// Moves the notes to the Trash. A locked encrypted note stays where it is: deleting it needs the password.
    public func trash(_ ids: Set<UUID>) {
        let t = now()
        updateNotes(ids) { if $0.deletedAt == nil, !$0.isConcealed { $0.deletedAt = t } }
    }

    public func restore(_ ids: Set<UUID>) {
        let t = now()
        updateNotes(ids) { note in
            note.deletedAt = nil
            // A note that expired would vanish again at the next sweep, so restoring keeps it.
            if let e = note.expiresAt, e <= t { note.expiresAt = nil }
        }
    }

    /// Deletes the notes for good. A locked encrypted note is kept: deleting it needs the password.
    public func deletePermanently(_ ids: Set<UUID>) {
        let before = library.notes.count
        library.notes.removeAll { ids.contains($0.id) && !$0.isConcealed }
        if library.notes.count != before { scheduleSave() }
    }

    public func emptyTrash() {
        deletePermanently(Set(library.notes.filter(\.isTrashed).map(\.id)))
    }

    /// Makes expired notes disappear and empties old Trash. Safe to call often.
    @discardableResult
    public func sweep() -> SweepResult {
        let t = now()
        var result = SweepResult()
        var notes = library.notes
        let action = library.settings.expiredAction
        let retention = TimeInterval(max(library.settings.trashRetentionDays, 0)) * 86_400

        notes.removeAll { note in
            if let deleted = note.deletedAt {
                if t.timeIntervalSince(deleted) >= retention {
                    result.purged += 1
                    return true
                }
                return false
            }
            if let e = note.expiresAt, e <= t, action == .delete {
                result.expired += 1
                return true
            }
            return false
        }
        if action == .trash {
            for i in notes.indices where notes[i].deletedAt == nil {
                if let e = notes[i].expiresAt, e <= t {
                    notes[i].deletedAt = t
                    result.expired += 1
                }
            }
        }
        if result != SweepResult() {
            library.notes = notes
            scheduleSave()
        }
        return result
    }

    // MARK: Topics and groups

    @discardableResult
    public func addTopic(name: String, groupID: UUID? = nil) -> UUID {
        let topic = Topic(name: name.trimmingCharacters(in: .whitespacesAndNewlines), groupID: groupID)
        library.topics.append(topic)
        scheduleSave()
        return topic.id
    }

    public func renameTopic(_ id: UUID, to name: String) {
        guard let i = library.topics.firstIndex(where: { $0.id == id }) else { return }
        library.topics[i].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        scheduleSave()
    }

    public func moveTopic(_ id: UUID, toGroup groupID: UUID?) {
        guard let i = library.topics.firstIndex(where: { $0.id == id }) else { return }
        library.topics[i].groupID = groupID
        scheduleSave()
    }

    /// Removes the topic. Its notes are kept and end up with no topic.
    public func deleteTopic(_ id: UUID) {
        var lib = library
        lib.topics.removeAll { $0.id == id }
        for i in lib.notes.indices where lib.notes[i].topicIDs.contains(id) {
            lib.notes[i].topicIDs.removeAll { $0 == id }
        }
        library = lib
        scheduleSave()
    }

    /// Turns a topic into a group of its own, outside any other group. Its notes move into the new group.
    @discardableResult
    public func convertTopicToGroup(_ id: UUID) -> UUID? {
        guard let topic = library.topics.first(where: { $0.id == id }) else { return nil }
        var lib = library
        // A group with the same name already exists: the notes join it rather than making a twin.
        let group = lib.groups.first { $0.name.compare(topic.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            ?? TopicGroup(name: topic.name)
        if !lib.groups.contains(where: { $0.id == group.id }) { lib.groups.append(group) }
        lib.topics.removeAll { $0.id == id }
        for i in lib.notes.indices where lib.notes[i].topicIDs.contains(id) {
            lib.notes[i].topicIDs.removeAll { $0 == id }
            if !lib.notes[i].groupIDs.contains(group.id) { lib.notes[i].groupIDs.append(group.id) }
        }
        library = lib
        scheduleSave()
        return group.id
    }

    public func setTopicColor(_ id: UUID, _ color: NoteColor?) {
        guard let i = library.topics.firstIndex(where: { $0.id == id }), library.topics[i].color != color else { return }
        library.topics[i].color = color
        scheduleSave()
    }

    @discardableResult
    public func addGroup(name: String) -> UUID {
        let group = TopicGroup(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        library.groups.append(group)
        scheduleSave()
        return group.id
    }

    public func renameGroup(_ id: UUID, to name: String) {
        guard let i = library.groups.firstIndex(where: { $0.id == id }) else { return }
        library.groups[i].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        scheduleSave()
    }

    /// Removes the group. Its topics are kept and end up outside any group.
    public func deleteGroup(_ id: UUID) {
        var lib = library
        lib.groups.removeAll { $0.id == id }
        for i in lib.topics.indices where lib.topics[i].groupID == id {
            lib.topics[i].groupID = nil
        }
        for i in lib.notes.indices where lib.notes[i].groupIDs.contains(id) {
            lib.notes[i].groupIDs.removeAll { $0 == id }
        }
        library = lib
        scheduleSave()
    }

    // MARK: References

    public func addReference(_ reference: Reference, to noteID: UUID) {
        updateNote(noteID) { $0.references.append(reference) }
    }

    public func updateReference(noteID: UUID, refID: UUID, touch: Bool = true, _ body: (inout Reference) -> Void) {
        updateNote(noteID, touch: touch) { note in
            guard let i = note.references.firstIndex(where: { $0.id == refID }) else { return }
            body(&note.references[i])
        }
    }

    public func removeReference(noteID: UUID, refID: UUID) {
        if let reference = note(noteID)?.references.first(where: { $0.id == refID }) {
            removedReferences[refID] = reference
        }
        updateNote(noteID) { note in
            note.references.removeAll { $0.id == refID }
            note.text = ReferenceMarks.replacing(in: note.text) { $0 == refID ? nil : ReferenceMarks.mark($0) }
        }
    }

    // MARK: Encrypted notes

    /// True once a password for encrypted notes has been set.
    public var hasVault: Bool { library.vault != nil }

    /// Keeps an encrypted note's ciphertext in step with its contents, and refuses changes while it is locked.
    /// The title an open encrypted note keeps readable for when it is locked, if titles are kept at all.
    private func titleToKeep(of note: Note) -> String? {
        library.settings.showsLockedTitles ? note.title : nil
    }

    private func settle(_ note: inout Note, from before: Note) {
        guard note.sealed != nil, before.sealed != nil else { return }
        guard note.text != before.text || note.references != before.references else { return }
        if note.isOpen, let key = vaultKey,
           let sealed = try? NoteVault.seal(text: note.text, references: note.references, key: key) {
            note.sealed = sealed
            note.lockedTitle = titleToKeep(of: note)
        } else {
            note.text = before.text
            note.references = before.references
        }
    }

    /// Replaces the file kept from the last clean load, so it cannot hold text that has since been encrypted.
    private func refreshBackup() {
        saveNow()
        let backup = fileURL.deletingLastPathComponent().appendingPathComponent("notes.backup.json")
        guard FileManager.default.fileExists(atPath: backup.path) else { return }
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.copyItem(at: fileURL, to: backup)
    }

    /// Sets the password for encrypted notes. Only for a library that has none yet.
    @discardableResult
    public func createVault(password: String) -> Bool {
        guard library.vault == nil, !password.isEmpty,
              let made = try? NoteVault.create(password: password, iterations: passwordIterations)
        else { return false }
        library.vault = made.record
        vaultKey = made.key
        isUnlocked = true
        saveNow()
        return true
    }

    /// Opens every encrypted note for reading and editing. Returns false when the password is wrong.
    @discardableResult
    public func unlock(password: String) -> Bool {
        guard let record = library.vault, let key = NoteVault.open(record, password: password) else { return false }
        vaultKey = key
        var notes = library.notes
        var titlesChanged = false
        for i in notes.indices {
            guard let sealed = notes[i].sealed, !notes[i].isOpen,
                  let content = try? NoteVault.unseal(sealed, key: key)
            else { continue }
            notes[i].text = content.text
            notes[i].references = content.references
            notes[i].isOpen = true
            // A note encrypted before titles were kept gets its title now.
            let title = titleToKeep(of: notes[i])
            if notes[i].lockedTitle != title {
                notes[i].lockedTitle = title
                titlesChanged = true
            }
        }
        library.notes = notes
        isUnlocked = true
        if titlesChanged { scheduleSave() }
        return true
    }

    /// Closes every encrypted note again and forgets the key until the password is next entered.
    public func lock() {
        guard isUnlocked else { return }
        flush()
        var notes = library.notes
        for i in notes.indices where notes[i].sealed != nil {
            notes[i].text = ""
            notes[i].references = []
            notes[i].isOpen = false
        }
        library.notes = notes
        // Search must not keep the readable text of a locked note either.
        for note in notes where note.sealed != nil { searchIndex[note.id] = nil }
        vaultKey = nil
        isUnlocked = false
    }

    /// Encrypts the notes. Needs the notes to be unlocked. Returns how many were encrypted.
    @discardableResult
    public func encrypt(_ ids: Set<UUID>) -> Int {
        guard let key = vaultKey else { return 0 }
        var notes = library.notes
        var count = 0
        for i in notes.indices where ids.contains(notes[i].id) && notes[i].sealed == nil {
            guard let sealed = try? NoteVault.seal(text: notes[i].text, references: notes[i].references, key: key) else { continue }
            notes[i].sealed = sealed
            notes[i].isOpen = true
            notes[i].lockedTitle = titleToKeep(of: notes[i])
            count += 1
        }
        guard count > 0 else { return 0 }
        library.notes = notes
        refreshBackup()
        return count
    }

    /// Turns encrypted notes back into ordinary ones. Needs the notes to be unlocked.
    @discardableResult
    public func removeEncryption(_ ids: Set<UUID>) -> Int {
        guard vaultKey != nil else { return 0 }
        var notes = library.notes
        var count = 0
        for i in notes.indices where ids.contains(notes[i].id) && notes[i].sealed != nil && notes[i].isOpen {
            notes[i].sealed = nil
            notes[i].lockedTitle = nil
            notes[i].isOpen = false
            count += 1
        }
        guard count > 0 else { return 0 }
        library.notes = notes
        scheduleSave()
        return count
    }

    /// Changes the password. Returns false when the current password is wrong.
    @discardableResult
    public func changePassword(from current: String, to new: String) -> Bool {
        guard let record = library.vault, !new.isEmpty,
              let key = NoteVault.open(record, password: current),
              let rewrapped = try? NoteVault.rewrap(key, password: new, iterations: passwordIterations)
        else { return false }
        library.vault = rewrapped
        refreshBackup()
        return true
    }

    // MARK: Settings

    /// Chooses whether encrypted notes keep their titles readable while locked. Turning it off removes
    /// the titles kept so far; turning it on keeps them from the next time the notes are unlocked.
    public func setShowsLockedTitles(_ shows: Bool) {
        guard library.settings.showsLockedTitles != shows else { return }
        library.settings.showsLockedTitles = shows
        var notes = library.notes
        for i in notes.indices where notes[i].sealed != nil {
            if !shows {
                notes[i].lockedTitle = nil
            } else if notes[i].isOpen {
                notes[i].lockedTitle = notes[i].title
            }
        }
        library.notes = notes
        // The copy kept from the last clean load must not keep titles that were just removed.
        refreshBackup()
    }

    public func setExpiredAction(_ action: ExpiredAction) {
        guard library.settings.expiredAction != action else { return }
        library.settings.expiredAction = action
        scheduleSave()
    }

    // MARK: Import

    /// Adds imported notes, skipping any that were imported before. Returns how many were added and skipped.
    @discardableResult
    public func importNotes(_ imported: [ImportedNote], source: String) -> (added: Int, skipped: Int) {
        var known = Set(library.notes.compactMap(\.sourceID))
        var added: [Note] = []
        var skipped = 0
        for item in imported {
            let sourceID = "\(source):\(item.key)"
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if known.contains(sourceID) || text.isEmpty {
                skipped += 1
                continue
            }
            known.insert(sourceID)
            added.append(Note(
                text: text,
                createdAt: item.created,
                updatedAt: item.modified,
                starred: item.starred,
                sourceID: sourceID
            ))
        }
        if !added.isEmpty {
            library.notes.append(contentsOf: added)
            scheduleSave()
        }
        return (added.count, skipped)
    }

    // MARK: Queries

    private func matches(_ note: Note, _ filter: NoteFilter, groupOfTopic: [UUID: UUID]) -> Bool {
        if case .trash = filter { return note.isTrashed }
        guard !note.isTrashed else { return false }
        switch filter {
        case .all, .trash: return true
        case .vip: return note.vip
        case .starred: return note.starred
        case .expiring: return note.expiresAt != nil
        case .encrypted: return note.isEncrypted
        case .tasks: return !note.isConcealed
        case .color(let color): return note.color == color
        case .unfiled: return note.topicIDs.isEmpty && note.groupIDs.isEmpty
        case .topic(let id): return note.topicIDs.contains(id)
        case .group(let id): return note.groupIDs.contains(id) || note.topicIDs.contains { groupOfTopic[$0] == id }
        }
    }

    private var groupOfTopic: [UUID: UUID] {
        var map: [UUID: UUID] = [:]
        for topic in library.topics {
            if let g = topic.groupID { map[topic.id] = g }
        }
        return map
    }

    /// Every group the note is in: the ones it was put in directly and the groups of its topics.
    public func groupIDs(of note: Note) -> Set<UUID> {
        let map = groupOfTopic
        let known = Set(library.groups.map(\.id))
        return Set(note.groupIDs + note.topicIDs.compactMap { map[$0] }).intersection(known)
    }

    /// What search looks through for one note, folded once and kept until the note changes.
    private struct Searchable {
        let text: String
        let references: [Reference]
        let lockedTitle: String?
        let concealed: Bool
        /// Folded for comparing: lower case, no accents.
        let title: NSString
        let body: NSString
        let cards: NSString
        let tasks: [NoteTask]
        let taskText: NSString
        /// The day the tasks were read on: "due:20/12" means this year, so a new year reads them again.
        let day: Date

        func text(of field: SearchQuery.Field) -> NSString {
            switch field {
            case .title: return title
            case .body: return body
            case .card: return cards
            case .task: return taskText
            case .any, .topic: return ""
            }
        }
    }

    private var searchIndex: [UUID: Searchable] = [:]

    /// The note's title, text, cards and tasks, folded. Folding 1,000 notes on every key typed made
    /// search slow; this does it once per note and again only when the note changes.
    private func searchable(_ note: Note) -> Searchable {
        let day = calendar.startOfDay(for: now())
        if let kept = searchIndex[note.id], kept.concealed == note.isConcealed, kept.text == note.text,
           kept.lockedTitle == note.lockedTitle, kept.references == note.references, kept.day == day {
            return kept
        }
        // A locked note can be found by its title, when it keeps one, and by its topics and groups.
        let concealed = note.isConcealed
        let cards = note.references.map { "\($0.title)\n\($0.location)\n\($0.comment)" }.joined(separator: "\n")
        let tasks = note.tasks(now: now(), calendar: calendar)
        let made = Searchable(
            text: note.text, references: note.references, lockedTitle: note.lockedTitle, concealed: concealed,
            title: SearchText.fold(note.title) as NSString,
            body: concealed ? "" : SearchText.fold(note.bodyWithoutTitle) as NSString,
            cards: concealed ? "" : SearchText.fold(cards) as NSString,
            tasks: tasks,
            taskText: SearchText.fold(tasks.map(\.text).joined(separator: "\n")) as NSString,
            day: day
        )
        searchIndex[note.id] = made
        return made
    }

    /// The tasks written in a note, read once and kept until the note changes.
    public func tasks(of note: Note) -> [NoteTask] {
        searchable(note).tasks
    }

    public func taskProgress(of note: Note) -> TaskProgress {
        Tasks.progress(of: tasks(of: note), now: now(), calendar: calendar)
    }

    /// Ticks or unticks the task on a line of the note's text.
    public func toggleTask(_ noteID: UUID, line: Int) {
        guard let note = note(noteID), !note.isConcealed, let text = Tasks.toggling(line: line, in: note.text) else { return }
        setText(noteID, text)
    }

    /// Gives the task on a line of the note's text a due date, or takes its date away when `date` is nil.
    public func setTaskDue(_ noteID: UUID, line: Int, to date: Date?) {
        guard let note = note(noteID), !note.isConcealed, !note.isTrashed,
              let text = Tasks.settingDue(date, line: line, in: note.text, now: now(), calendar: calendar),
              text != note.text else { return }
        setText(noteID, text)
    }

    /// The folded names of each topic (with its group's name) and of each group.
    private var searchableNames: (topics: [UUID: String], groups: [UUID: String]) {
        var groups: [UUID: String] = [:]
        for group in library.groups { groups[group.id] = SearchText.fold(group.name) }
        var topics: [UUID: String] = [:]
        for topic in library.topics {
            topics[topic.id] = SearchText.fold(topic.name) + "\n" + (topic.groupID.flatMap { groups[$0] } ?? "")
        }
        return (topics, groups)
    }

    private typealias Names = (topics: [UUID: String], groups: [UUID: String])

    private func names(of note: Note, _ names: Names) -> String {
        (note.topicIDs.compactMap { names.topics[$0] } + note.groupIDs.compactMap { names.groups[$0] }).joined(separator: "\n")
    }

    /// How many times the word is in the text (up to 10), and whether once at the start of a word.
    private static func occurrences(of word: String, in text: NSString) -> (count: Int, atWordStart: Bool) {
        guard text.length > 0 else { return (0, false) }
        var count = 0
        var atStart = false
        var from = 0
        while count < 10, from < text.length {
            let found = text.range(of: word, options: .literal, range: NSRange(location: from, length: text.length - from))
            guard found.location != NSNotFound else { break }
            count += 1
            if !atStart {
                if found.location == 0 {
                    atStart = true
                } else if let before = Unicode.Scalar(text.character(at: found.location - 1)) {
                    atStart = !CharacterSet.alphanumerics.contains(before)
                }
            }
            from = found.location + max(found.length, 1)
        }
        return (count, atStart)
    }

    /// Nil when the note does not match; otherwise how well it does, for ranking.
    private func score(_ note: Note, _ query: SearchQuery, names allNames: Names, today: Date) -> Double? {
        if let range = query.edited, !range.contains(note.updatedAt) { return nil }
        if let range = query.created, !range.contains(note.createdAt) { return nil }
        if !query.has.isEmpty || !query.hasNot.isEmpty {
            let held = Set(note.references.map(\.attachmentKind))
            if query.has.contains(where: { held.isDisjoint(with: $0) }) { return nil }
            if query.hasNot.contains(where: { !held.isDisjoint(with: $0) }) { return nil }
        }
        let item = searchable(note)
        if query.tasks != nil || query.due != nil {
            let open = item.tasks.filter { !$0.done }
            switch query.tasks {
            case .open?: if open.isEmpty { return nil }
            case .done?: if item.tasks.isEmpty || !open.isEmpty { return nil }
            case .overdue?: if !open.contains(where: { ($0.due ?? .distantFuture) < today }) { return nil }
            case .any?: if item.tasks.isEmpty { return nil }
            case nil: break
            }
            if let range = query.due, !open.contains(where: { $0.due.map(range.contains) ?? false }) { return nil }
        }
        guard !query.terms.isEmpty else { return 0 }
        let topicNames = names(of: note, allNames) as NSString
        var total = 0.0
        var allInTitle = true
        for term in query.terms {
            let word = term.folded
            func found(_ text: NSString) -> Bool { text.range(of: word, options: .literal).location != NSNotFound }
            let fields: [SearchQuery.Field] = term.field == .any ? [.title, .body, .card, .topic] : [term.field]
            let present = fields.contains { found($0 == .topic ? topicNames : item.text(of: $0)) }
            if term.negated {
                if present { return nil }
                continue
            }
            guard present else { return nil }
            // Where a word is found says how much it counts: a title most, then the text and cards.
            for field in fields {
                let hits = Self.occurrences(of: word, in: field == .topic ? topicNames : item.text(of: field))
                guard hits.count > 0 else {
                    if field == .title { allInTitle = false }
                    continue
                }
                switch field {
                case .title:
                    total += 40 + (hits.atWordStart ? 15 : 0)
                    if (item.title as String).trimmingCharacters(in: .whitespaces) == word { total += 30 }
                case .body: total += 10 + Double(min(hits.count, 6) - 1) * 2 + (hits.atWordStart ? 5 : 0)
                case .card: total += 12 + (hits.atWordStart ? 3 : 0)
                case .task: total += 12 + (hits.atWordStart ? 3 : 0)
                case .topic: total += 8
                case .any: break
                }
            }
            if !fields.contains(.title) { allInTitle = false }
        }
        if allInTitle, !query.positiveTerms.isEmpty { total += 25 }
        // Between equally good matches, the newer and the more important note goes first.
        let age = max(0, today.timeIntervalSince(note.updatedAt) / 86_400)
        total += 6 * max(0, 1 - age / 365)
        if note.starred { total += 2 }
        if note.vip { total += 3 }
        return total
    }

    /// The notes to show for a filter and search text. With words to look for, the best matches come
    /// first; otherwise the chosen order is kept.
    public func notes(filter: NoteFilter, search: String = "", sort: NoteSort = .updated) -> [Note] {
        notes(filter: filter, query: SearchQuery.parse(search, now: now(), calendar: calendar), sort: sort)
    }

    public func notes(filter: NoteFilter, query: SearchQuery, sort: NoteSort = .updated) -> [Note] {
        let groups = groupOfTopic
        let names: Names = query.terms.isEmpty ? ([:], [:]) : searchableNames
        if !query.isEmpty, searchIndex.count > library.notes.count + 200 {
            let present = Set(library.notes.map(\.id))
            searchIndex = searchIndex.filter { present.contains($0.key) }
        }
        let today = calendar.startOfDay(for: now())
        var scores: [UUID: Double] = [:]
        var result = library.notes.filter { note in
            guard matches(note, filter, groupOfTopic: groups) else { return false }
            if case .tasks = filter, taskProgress(of: note).open == 0 { return false }
            guard !query.isEmpty else { return true }
            guard let score = score(note, query, names: names, today: today) else { return false }
            scores[note.id] = score
            return true
        }
        if !query.positiveTerms.isEmpty {
            result.sort { a, b in
                let x = scores[a.id] ?? 0, y = scores[b.id] ?? 0
                return x != y ? x > y : a.updatedAt > b.updatedAt
            }
            return result
        }
        if case .expiring = filter {
            // Soonest to disappear first.
            result.sort { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
            return Self.vipFirst(result)
        }
        if case .trash = filter {
            result.sort { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
            return result
        }
        if case .tasks = filter {
            // Late tasks first, then the soonest due, then the rest by when they were edited.
            result.sort { a, b in
                let x = taskProgress(of: a), y = taskProgress(of: b)
                if (x.overdue > 0) != (y.overdue > 0) { return x.overdue > 0 }
                if x.nextDue != y.nextDue { return (x.nextDue ?? .distantFuture) < (y.nextDue ?? .distantFuture) }
                return a.updatedAt > b.updatedAt
            }
            return result
        }
        switch sort {
        case .updated: result.sort { $0.updatedAt > $1.updatedAt }
        case .created: result.sort { $0.createdAt > $1.createdAt }
        case .title:
            result.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
        return Self.vipFirst(result)
    }

    /// VIP notes first, each part keeping the order it already had.
    private static func vipFirst(_ notes: [Note]) -> [Note] {
        guard notes.contains(where: \.vip) else { return notes }
        return notes.filter(\.vip) + notes.filter { !$0.vip }
    }

    public func counts() -> NoteCounts {
        let groups = groupOfTopic
        var c = NoteCounts()
        for note in library.notes {
            if note.isTrashed {
                c.trash += 1
                continue
            }
            c.all += 1
            if note.vip { c.vip += 1 }
            if note.starred { c.starred += 1 }
            if note.expiresAt != nil { c.expiring += 1 }
            if note.isEncrypted { c.encrypted += 1 }
            let progress = taskProgress(of: note)
            c.openTasks += progress.open
            c.overdueTasks += progress.overdue
            if note.vip || note.starred {
                c.importantOpenTasks += progress.open
                c.importantOverdueTasks += progress.overdue
            }
            if let color = note.color { c.byColor[color, default: 0] += 1 }
            if note.topicIDs.isEmpty && note.groupIDs.isEmpty { c.unfiled += 1 }
            for topicID in Set(note.topicIDs) { c.byTopic[topicID, default: 0] += 1 }
            // A note with two topics in the same group still counts once for that group.
            for g in Set(note.groupIDs + note.topicIDs.compactMap { groups[$0] }) { c.byGroup[g, default: 0] += 1 }
        }
        return c
    }

    /// Splits notes into titled sections. The order of notes inside a section is kept.
    public func sections(_ all: [Note], grouping: NoteGrouping) -> [NoteSection] {
        if grouping == .none { return [NoteSection(id: "all", title: "", notes: all)] }
        // VIP notes get the first section to themselves, so they stay on top of any grouping.
        let vips = all.filter { $0.vip && !$0.isTrashed }
        guard !vips.isEmpty else { return grouped(all, grouping: grouping) }
        let rest = all.filter { !($0.vip && !$0.isTrashed) }
        return [NoteSection(id: "vip", title: "VIP", notes: vips)] + (rest.isEmpty ? [] : grouped(rest, grouping: grouping))
    }

    private func grouped(_ notes: [Note], grouping: NoteGrouping) -> [NoteSection] {
        switch grouping {
        case .none:
            return [NoteSection(id: "all", title: "", notes: notes)]

        case .created:
            let today = calendar.startOfDay(for: now())
            let monthFormatter = DateFormatter()
            monthFormatter.calendar = calendar
            monthFormatter.timeZone = calendar.timeZone
            monthFormatter.dateFormat = "MMMM yyyy"
            var order: [String] = []
            var newest: [String: Date] = [:]
            var buckets: [String: [Note]] = [:]
            for note in notes {
                let day = calendar.startOfDay(for: note.createdAt)
                let age = calendar.dateComponents([.day], from: day, to: today).day ?? 0
                let title: String
                switch age {
                case ...0: title = "Today"
                case 1: title = "Yesterday"
                case 2..<7: title = "Previous 7 Days"
                case 7..<30: title = "Previous 30 Days"
                default: title = monthFormatter.string(from: note.createdAt)
                }
                if buckets[title] == nil { order.append(title) }
                buckets[title, default: []].append(note)
                newest[title] = max(newest[title] ?? .distantPast, note.createdAt)
            }
            return order
                .sorted { (newest[$0] ?? .distantPast) > (newest[$1] ?? .distantPast) }
                .map { NoteSection(id: "created-\($0)", title: $0, notes: buckets[$0] ?? []) }

        case .topic:
            let names = topicNames
            // A note with several topics is listed once, under the first of them by name.
            return namedSections(notes, prefix: "topic", fallback: "No Topic") { note in
                note.topicIDs.compactMap { id in names[id].map { (id, $0) } }
                    .min { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
            }

        case .group:
            let groupOf = groupOfTopic
            let groupNames = Dictionary(library.groups.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            return namedSections(notes, prefix: "group", fallback: "No Group") { note in
                (note.groupIDs + note.topicIDs.compactMap { groupOf[$0] })
                    .compactMap { g in groupNames[g].map { (g, $0) } }
                    .min { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
            }
        }
    }

    private func namedSections(
        _ notes: [Note],
        prefix: String,
        fallback: String,
        key: (Note) -> (UUID, String)?
    ) -> [NoteSection] {
        var named: [UUID: (name: String, notes: [Note])] = [:]
        var rest: [Note] = []
        for note in notes {
            if let (id, name) = key(note) {
                named[id, default: (name, [])].notes.append(note)
            } else {
                rest.append(note)
            }
        }
        var sections = named
            .sorted { $0.value.name.localizedCaseInsensitiveCompare($1.value.name) == .orderedAscending }
            .map { NoteSection(id: "\(prefix)-\($0.key.uuidString)", title: $0.value.name, notes: $0.value.notes) }
        if !rest.isEmpty {
            sections.append(NoteSection(id: "\(prefix)-none", title: fallback, notes: rest))
        }
        return sections
    }
}
