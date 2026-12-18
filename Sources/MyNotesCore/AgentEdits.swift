import Foundation

/// A change an AI agent asked for that cannot be made, in words the agent can pass on.
public struct AgentEditError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// The changes AI agents may make, through the app: new notes, text added to a note, new tasks
/// and changes to tasks. Encrypted notes and notes in the Trash are never changed. Each change is
/// saved at once, so agents reading the notes file see it.
public extension NotesStore {
    private func editableNote(_ id: UUID) throws -> Note {
        guard let note = note(id) else { throw AgentEditError("There is no note with the id \(id.uuidString).") }
        if note.isEncrypted { throw AgentEditError("That note is encrypted, so agents cannot change it.") }
        if note.isTrashed { throw AgentEditError("That note is in the Trash.") }
        return note
    }

    /// One line, without a box an agent may have typed in front.
    private static func taskWords(_ text: String) -> String {
        var words = text.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        for prefix in ["- [ ] ", "- [x] ", "- [X] ", "[ ] ", "[x] ", "- "] where words.hasPrefix(prefix) {
            words = String(words.dropFirst(prefix.count))
            break
        }
        return words.trimmingCharacters(in: .whitespaces)
    }

    /// "2026-12-20" for a date written any way search understands; nil for "" (no date).
    private func dueToken(_ due: String) throws -> String? {
        let trimmed = due.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.lowercased() == "none" { return nil }
        guard let range = DateQuery.parse(trimmed, now: now(), calendar: calendar), range.lowerBound != .distantPast else {
            throw AgentEditError("“\(due)” is not a date MyNotes understands. Use 2026-12-20, 20/12/2026, today, tomorrow or next-week.")
        }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: range.lowerBound)
    }

    /// Adds "- [ ] text" after the note's last task, or at the end. Returns the new task's line.
    @discardableResult
    func agentAddTask(to id: UUID, text: String, due: String? = nil) throws -> NoteTask {
        let note = try editableNote(id)
        let words = Self.taskWords(text)
        guard !words.isEmpty else { throw AgentEditError("The task has no words.") }
        var line = "- [ ] " + words
        if let due, let token = try dueToken(due) { line += " due:" + token }
        var lines = note.text.components(separatedBy: "\n")
        let insertAt: Int
        if let last = Tasks.parse(note.text, now: now(), calendar: calendar).last {
            let indent = lines[last.line].prefix { $0 == " " || $0 == "\t" }
            line = indent + line
            insertAt = last.line + 1
        } else {
            while let end = lines.last, end.trimmingCharacters(in: .whitespaces).isEmpty, lines.count > 1 { lines.removeLast() }
            insertAt = lines.count
        }
        lines.insert(line, at: insertAt)
        setText(id, lines.joined(separator: "\n"))
        flush()
        guard let task = Tasks.task(in: line, number: insertAt, now: now(), calendar: calendar) else {
            throw AgentEditError("The task could not be added.")
        }
        return task
    }

    /// Ticks, unticks, rewords or re-dates the task on `line`. `expected`, when given, must still be
    /// the task's text, so a note that changed meanwhile is not edited in the wrong place.
    @discardableResult
    func agentUpdateTask(in id: UUID, line: Int, expected: String? = nil, done: Bool? = nil, text: String? = nil, due: String? = nil) throws -> NoteTask {
        let note = try editableNote(id)
        var lines = note.text.components(separatedBy: "\n")
        guard lines.indices.contains(line),
              let task = Tasks.task(in: lines[line], number: line, now: now(), calendar: calendar) else {
            throw AgentEditError("Line \(line) of that note is not a task. list_tasks gives the lines of its tasks.")
        }
        if let expected, !expected.isEmpty,
           SearchText.fold(Self.taskWords(expected)) != SearchText.fold(task.text),
           !SearchText.contains(task.text, Self.taskWords(expected)) {
            throw AgentEditError("The task on line \(line) is now “\(task.text)”, not “\(expected)”: the note has changed. Read its tasks again.")
        }
        let raw = lines[line] as NSString
        guard let match = Tasks.pattern.firstMatch(in: lines[line], range: NSRange(location: 0, length: raw.length)) else {
            throw AgentEditError("Line \(line) is not a task.")
        }
        // Keep the indent and the bullet or number; rebuild the box and the words.
        let lead = raw.substring(to: match.range(at: 1).location - 1)
        let isDone = done ?? task.done
        var words = text.map(Self.taskWords) ?? task.text
        if words.isEmpty { throw AgentEditError("The task would have no words.") }
        // Card marks on the line stay with it.
        let marks = ReferenceMarks.marks(in: raw.substring(with: match.range(at: 2))).map { ReferenceMarks.mark($0.id) }
        if !marks.isEmpty { words += " " + marks.joined(separator: " ") }
        var token: String?
        if let due {
            token = try dueToken(due)
        } else if let old = task.due {
            token = try dueToken(ISO8601DateFormatter.string(from: old, timeZone: calendar.timeZone, formatOptions: [.withFullDate]))
        }
        var rebuilt = lead + "[" + (isDone ? "x" : " ") + "] " + words
        if let token { rebuilt += " due:" + token }
        lines[line] = rebuilt
        setText(id, lines.joined(separator: "\n"))
        flush()
        return Tasks.task(in: rebuilt, number: line, now: now(), calendar: calendar) ?? task
    }

    /// A new note whose first line is the title. A topic is used when one has that name.
    func agentCreateNote(title: String, body: String = "", topic: String? = nil, starred: Bool = false) throws -> (id: UUID, filed: String?) {
        let heading = title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard !heading.isEmpty else { throw AgentEditError("A new note needs a title.") }
        var topicID: UUID?
        if let topic, !topic.trimmingCharacters(in: .whitespaces).isEmpty {
            topicID = library.topics.first { $0.name.compare(topic, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }?.id
        }
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? heading : heading + "\n" + body
        let id = createNote(text: text, topicID: topicID)
        if starred { setStarred([id], true) }
        flush()
        return (id, topicID.flatMap { self.topic($0)?.name })
    }

    /// Adds text at the end of a note, after a blank line.
    func agentAppend(to id: UUID, text: String) throws {
        let note = try editableNote(id)
        let addition = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !addition.isEmpty else { throw AgentEditError("There is no text to add.") }
        var current = note.text
        while current.hasSuffix("\n") { current.removeLast() }
        setText(id, current.isEmpty ? addition : current + "\n\n" + addition)
        flush()
    }
}
