import Foundation

/// A task written in a note as a checklist line: "- [ ] Call the bank" or, once done, "- [x] Call the bank".
/// A task can say when it is due by ending with "due:" and a date, as in "- [ ] Send the invoice due:20/12".
public struct NoteTask: Equatable {
    public var text: String
    public var done: Bool
    /// Which line of the note's text it is on, counted from 0.
    public var line: Int
    public var due: Date?

    public init(text: String, done: Bool, line: Int, due: Date? = nil) {
        self.text = text
        self.done = done
        self.line = line
        self.due = due
    }
}

/// How far the tasks of a note have got.
public struct TaskProgress: Equatable {
    public var done = 0
    public var total = 0
    /// Open tasks whose due date has passed.
    public var overdue = 0
    /// The soonest due date among the open tasks.
    public var nextDue: Date?

    public var open: Int { total - done }
    public var isEmpty: Bool { total == 0 }

    public init(done: Int = 0, total: Int = 0, overdue: Int = 0, nextDue: Date? = nil) {
        self.done = done
        self.total = total
        self.overdue = overdue
        self.nextDue = nextDue
    }
}

public enum Tasks {
    /// "- [ ] ", "* [x] ", "+ [X] " or "1. [ ] ", with any indent before it.
    public static let pattern = try! NSRegularExpression(pattern: #"^[ \t]*(?:[-*+]|\d+\.) \[([ xX])\] (.*)$"#)
    private static let duePattern = try! NSRegularExpression(pattern: #"(?:^|\s)due:(\S+)\s*$"#, options: .caseInsensitive)

    /// The tasks in a note's text, skipping anything inside a ``` code block.
    public static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> [NoteTask] {
        guard text.contains("[") else { return [] }
        var tasks: [NoteTask] = []
        var inCode = false
        for (number, raw) in text.components(separatedBy: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inCode.toggle()
                continue
            }
            guard !inCode, let task = task(in: line, number: number, now: now, calendar: calendar) else { continue }
            tasks.append(task)
        }
        return tasks
    }

    static func task(in line: String, number: Int, now: Date, calendar: Calendar) -> NoteTask? {
        let ns = line as NSString
        guard let match = pattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var body = ReferenceMarks.strip(ns.substring(with: match.range(at: 2))).trimmingCharacters(in: .whitespaces)
        // "- [ ] - Call the bank": the second bullet is not part of the task's words.
        for bullet in ["- ", "* ", "• ", "– "] where body.hasPrefix(bullet) {
            body = String(body.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        var due: Date?
        let bodyNS = body as NSString
        if let found = duePattern.firstMatch(in: body, range: NSRange(location: 0, length: bodyNS.length)),
           let range = DateQuery.parse(bodyNS.substring(with: found.range(at: 1)), now: now, calendar: calendar) {
            due = range.lowerBound
            body = bodyNS.replacingCharacters(in: found.range, with: "").trimmingCharacters(in: .whitespaces)
        }
        return NoteTask(text: body, done: ns.substring(with: match.range(at: 1)) != " ", line: number, due: due)
    }

    public static func progress(of tasks: [NoteTask], now: Date = Date(), calendar: Calendar = .current) -> TaskProgress {
        var progress = TaskProgress()
        let today = calendar.startOfDay(for: now)
        for task in tasks {
            progress.total += 1
            if task.done { progress.done += 1; continue }
            if let due = task.due {
                if due < today { progress.overdue += 1 }
                progress.nextDue = min(progress.nextDue ?? due, due)
            }
        }
        return progress
    }

    /// The text with the task on `line` ticked or unticked. Nil when that line is not a task.
    public static func toggling(line: Int, in text: String) -> String? {
        var lines = text.components(separatedBy: "\n")
        guard lines.indices.contains(line) else { return nil }
        let ns = lines[line] as NSString
        guard let match = pattern.firstMatch(in: lines[line], range: NSRange(location: 0, length: ns.length)) else { return nil }
        let box = match.range(at: 1)
        let ticked = ns.substring(with: box) == " " ? "x" : " "
        lines[line] = ns.replacingCharacters(in: box, with: ticked)
        return lines.joined(separator: "\n")
    }
}

public extension Note {
    /// The tasks written in this note. A locked note shows none.
    func tasks(now: Date = Date(), calendar: Calendar = .current) -> [NoteTask] {
        isConcealed ? [] : Tasks.parse(text, now: now, calendar: calendar)
    }

    func taskProgress(now: Date = Date(), calendar: Calendar = .current) -> TaskProgress {
        Tasks.progress(of: tasks(now: now, calendar: calendar), now: now, calendar: calendar)
    }
}
