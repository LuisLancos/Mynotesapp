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

    // MARK: Due dates

    /// What may follow a task's date at the end of its line: cards, as marks in the notes file or as
    /// pictures in the editor, and spaces.
    private static let tail = #"(?:[ \t]*(?:\[\[ref:[0-9A-Fa-f-]{36}\]\]|\x{FFFC}))*[ \t\r]*$"#
    private static let dueOnLine = try! NSRegularExpression(pattern: #"[ \t]*\bdue:(\S+)(?="# + tail + ")", options: .caseInsensitive)
    private static let tailOnLine = try! NSRegularExpression(pattern: tail)

    /// Whether the line starts like a task: "- [ ] ", "1. [x] "…
    public static func isTask(_ line: String) -> Bool {
        line.range(of: #"^[ \t]*(?:[-*+]|\d+\.) \[[ xX]\] "#, options: .regularExpression) != nil
    }

    /// How a due date is written: "due:2026-12-21", which reads the same in every country.
    public static func dueToken(for date: Date, calendar: Calendar = .current) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "due:%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    /// Where a task line's due date is written, with the space before it. Nil when it has none.
    public static func dueRange(inLine line: String, now: Date = Date(), calendar: Calendar = .current) -> NSRange? {
        let ns = line as NSString
        guard isTask(line),
              let match = dueOnLine.matches(in: line, range: NSRange(location: 0, length: ns.length)).last,
              DateQuery.parse(ns.substring(with: match.range(at: 1)), now: now, calendar: calendar) != nil
        else { return nil }
        return match.range
    }

    /// The smallest change to a task line that sets its due date to `date`, or takes it away when `date` is nil:
    /// the part of the line to replace and what to put there. Cards on the line are never touched.
    /// Nil when the line is not a task, or nothing needs to change.
    public static func dueEdit(_ date: Date?, onLine line: String, now: Date = Date(), calendar: Calendar = .current) -> (range: NSRange, replacement: String)? {
        guard isTask(line) else { return nil }
        let ns = line as NSString
        let old = dueRange(inLine: line, now: now, calendar: calendar)
        guard let date else { return old.map { ($0, "") } }
        let token = " " + dueToken(for: date, calendar: calendar)
        if let old { return ns.substring(with: old) == token ? nil : (old, token) }
        let at = tailOnLine.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))?.range.location ?? ns.length
        return (NSRange(location: at, length: 0), token)
    }

    /// A task line with its due date set to `date`, or taken away when `date` is nil. Cards at the end
    /// of the line stay at the end. Nil when the line is not a task.
    public static func settingDue(_ date: Date?, onLine line: String, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard isTask(line) else { return nil }
        guard let edit = dueEdit(date, onLine: line, now: now, calendar: calendar) else { return line }
        return (line as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    /// The text with the due date of the task on `line` set or taken away. Nil when that line is not a task.
    public static func settingDue(_ date: Date?, line: Int, in text: String, now: Date = Date(), calendar: Calendar = .current) -> String? {
        var lines = text.components(separatedBy: "\n")
        guard lines.indices.contains(line), let changed = settingDue(date, onLine: lines[line], now: now, calendar: calendar) else { return nil }
        lines[line] = changed
        return lines.joined(separator: "\n")
    }

    /// The dates offered first when giving a task a date: today, tomorrow, next Monday, in a week.
    public static func quickDates(now: Date = Date(), calendar: Calendar = .current) -> [(label: String, date: Date)] {
        let today = calendar.startOfDay(for: now)
        let day = { (n: Int) in calendar.date(byAdding: .day, value: n, to: today) ?? today }
        let monday = calendar.nextDate(after: today, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime) ?? day(7)
        return [("Today", today), ("Tomorrow", day(1)), ("Next Monday", monday), ("In a Week", day(7))]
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
