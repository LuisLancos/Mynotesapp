import Foundation

/// What was typed in the search field, read as words and fields:
///
///     invoice                 anywhere: title, text, cards, topic and group names
///     title:invoice           only in titles
///     body:"late payment"     only in the text of the note (a phrase in quotes)
///     card:example.com        only in cards: their title, address and comment
///     topic:clients           only in topic and group names
///     date:today              edited on a day, or between two: date:1/12..18/12
///     created:2026-11         created in a month (or a year, a week, the last 7 days…)
///     task:open               notes with open tasks; task:done, task:overdue, or task:word for a task's text
///     due:week                notes with an open task due in that time
///     -draft                  leave out notes that have the word (also -title:draft)
public struct SearchQuery: Equatable {
    public enum Field: String, CaseIterable {
        case any, title, body, card, topic, task
    }

    public struct Term: Equatable {
        /// What was typed, as typed: for marking it in the text.
        public var text: String
        /// Folded for comparing: lower case, no accents.
        public var folded: String
        public var field: Field
        public var negated: Bool
    }

    public enum TaskState: Equatable {
        case any, open, done, overdue
    }

    public var terms: [Term] = []
    public var edited: Range<Date>?
    public var created: Range<Date>?
    /// Notes with an open task due in this time.
    public var due: Range<Date>?
    public var tasks: TaskState?
    /// has:picture, has:video…: each entry is the kinds of attachment of which the note must hold one.
    public var has: [Set<AttachmentKind>] = []
    /// -has:…: kinds of attachment the note must not hold.
    public var hasNot: [Set<AttachmentKind>] = []
    /// Parts of the search that could not be understood, said in words for the person searching.
    public var problems: [String] = []

    public init() {}

    /// Plain words that must each be found somewhere.
    public init(anyWords words: [String]) {
        terms = words.map { Term(text: $0, folded: SearchText.fold($0), field: .any, negated: false) }
    }

    public var isEmpty: Bool {
        terms.isEmpty && edited == nil && created == nil && due == nil && tasks == nil && has.isEmpty && hasNot.isEmpty
    }

    /// The kinds of attachment a has: word stands for. Nil when it names none.
    public static func attachmentKinds(_ word: String) -> Set<AttachmentKind>? {
        let files: Set<AttachmentKind> = [.picture, .video, .audio, .pdf, .document, .text, .file]
        switch word.lowercased() {
        case "picture", "pictures", "image", "images", "photo", "photos", "screenshot", "screenshots", "pic", "pics": return [.picture]
        case "video", "videos", "movie", "movies", "film": return [.video]
        case "audio", "sound", "sounds", "recording", "recordings", "voice": return [.audio]
        case "pdf", "pdfs": return [.pdf]
        case "document", "documents", "doc", "docs", "word", "rtf": return [.document]
        case "text", "code", "markdown", "md": return [.text]
        case "file", "files", "attachment", "attachments": return files
        case "folder", "folders", "directory": return [.folder]
        case "link", "links", "web", "url", "urls", "page", "pages", "website": return [.link]
        case "email", "emails", "mail", "message", "messages": return [.email]
        case "card", "cards", "reference", "references", "anything": return Set(AttachmentKind.allCases)
        default: return nil
        }
    }

    /// The words to look for, as opposed to dates and other limits. Results are ranked by these.
    public var positiveTerms: [Term] { terms.filter { !$0.negated } }

    /// What to mark in a note's text and in the list.
    public var highlightWords: [String] {
        positiveTerms.filter { $0.field != .topic && $0.field != .card }.map(\.text)
    }

    /// What to look for in cards.
    public var cardWords: [String] {
        positiveTerms.filter { $0.field == .any || $0.field == .card }.map(\.text)
    }

    private static let fieldNames: [String: Field] = [
        "title": .title, "titles": .title, "name": .title,
        "body": .body, "text": .body, "content": .body,
        "card": .card, "cards": .card, "link": .card, "links": .card,
        "topic": .topic, "topics": .topic, "group": .topic, "groups": .topic, "tag": .topic,
    ]

    public static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> SearchQuery {
        var query = SearchQuery()
        for token in tokens(text) {
            var negated = false
            var body = token.text
            if !token.quotedWhole, body.hasPrefix("-"), body.count > 1 {
                negated = true
                body.removeFirst()
            }
            var key: String?
            var value = body
            if !token.quotedWhole, let colon = body.firstIndex(of: ":") {
                let name = body[..<colon].lowercased()
                if fieldNames[name] != nil || ["date", "edited", "modified", "updated", "created", "task", "tasks", "todo", "due", "has"].contains(name) {
                    key = name
                    value = String(body[body.index(after: colon)...])
                }
            }
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            // "title:" while the word after it is still being typed.
            guard !value.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            switch key {
            case nil:
                query.terms.append(Term(text: value, folded: SearchText.fold(value), field: .any, negated: negated))
            case let name? where fieldNames[name] != nil:
                query.terms.append(Term(text: value, folded: SearchText.fold(value), field: fieldNames[name]!, negated: negated))
            case "date", "edited", "modified", "updated", "created":
                if let range = DateQuery.parse(value, now: now, calendar: calendar) {
                    if key == "created" { query.created = range } else { query.edited = range }
                } else {
                    query.problems.append("“\(value)” isn’t a date MyNotes understands. Try today, yesterday, week, month, 7d, 18/12/2026, 2026-12 or 1/12..18/12.")
                }
            case "has":
                if ["task", "tasks", "todo", "todos"].contains(value.lowercased()) {
                    if !negated { query.tasks = .any }
                } else if let kinds = Self.attachmentKinds(value) {
                    if negated { query.hasNot.append(kinds) } else { query.has.append(kinds) }
                } else {
                    query.problems.append("“has:\(value)” isn’t something MyNotes knows. Try has:picture, has:video, has:pdf, has:document, has:file, has:link, has:email or has:folder.")
                }
            case "due":
                if value.lowercased() == "overdue" {
                    query.tasks = .overdue
                } else if let range = DateQuery.parse(value, now: now, calendar: calendar) {
                    query.due = range
                } else {
                    query.problems.append("“\(value)” isn’t a date MyNotes understands for due:.")
                }
            default:
                switch value.lowercased() {
                case "open", "todo", "to-do", "undone", "left": query.tasks = .open
                case "done", "finished", "complete", "completed", "ticked": query.tasks = .done
                case "overdue", "late": query.tasks = .overdue
                case "any", "all", "yes": query.tasks = .any
                default:
                    query.terms.append(Term(text: value, folded: SearchText.fold(value), field: .task, negated: negated))
                }
            }
        }
        return query
    }

    private struct Token {
        var text: String
        /// The whole token was in quotes: a phrase, never a field or a leaving-out.
        var quotedWhole: Bool
    }

    /// Splits at spaces, keeping text in quotes together: title:"two words" is one token.
    private static func tokens(_ text: String) -> [Token] {
        var result: [Token] = []
        var current = ""
        var inQuotes = false
        var startedQuoted = false
        for ch in text {
            if ch == "\"" || ch == "“" || ch == "”" {
                if current.isEmpty && !inQuotes { startedQuoted = true }
                inQuotes.toggle()
                current.append("\"")
                continue
            }
            if ch.isWhitespace && !inQuotes {
                if !current.isEmpty { result.append(Token(text: current, quotedWhole: startedQuoted)) }
                current = ""
                startedQuoted = false
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty { result.append(Token(text: current, quotedWhole: startedQuoted)) }
        return result
    }
}

/// Days and spans of days, as typed after date:, created: or due:.
public enum DateQuery {
    /// The time a date expression covers: a whole day, week, month or year, or a span between two of them.
    public static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Range<Date>? {
        let value = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !value.isEmpty else { return nil }
        if value.hasPrefix(">"), let after = parse(String(value.dropFirst()), now: now, calendar: calendar) {
            return after.upperBound..<Date.distantFuture
        }
        if value.hasPrefix("<"), let before = parse(String(value.dropFirst()), now: now, calendar: calendar) {
            return Date.distantPast..<before.lowerBound
        }
        if let dots = value.range(of: "..") {
            let from = String(value[..<dots.lowerBound])
            let to = String(value[dots.upperBound...])
            let start = from.isEmpty ? Date.distantPast : parse(from, now: now, calendar: calendar)?.lowerBound
            let end = to.isEmpty ? Date.distantFuture : parse(to, now: now, calendar: calendar)?.upperBound
            guard let start, let end, start < end else { return nil }
            return start..<end
        }
        return single(value, now: now, calendar: calendar)
    }

    private static let months = ["january", "february", "march", "april", "may", "june", "july",
                                 "august", "september", "october", "november", "december"]

    private static func single(_ value: String, now: Date, calendar: Calendar) -> Range<Date>? {
        let today = calendar.startOfDay(for: now)
        func days(_ start: Date, _ count: Int) -> Range<Date>? {
            calendar.date(byAdding: .day, value: count, to: start).map { start..<$0 }
        }
        func span(_ unit: Calendar.Component, back: Int) -> Range<Date>? {
            guard let interval = calendar.dateInterval(of: unit, for: now),
                  let start = calendar.date(byAdding: unit, value: -back, to: interval.start),
                  let end = calendar.date(byAdding: unit, value: 1, to: start) else { return nil }
            return start..<end
        }
        switch value {
        case "today": return days(today, 1)
        case "yesterday": return calendar.date(byAdding: .day, value: -1, to: today).flatMap { days($0, 1) }
        case "tomorrow": return calendar.date(byAdding: .day, value: 1, to: today).flatMap { days($0, 1) }
        case "week", "this-week", "thisweek": return span(.weekOfYear, back: 0)
        case "last-week", "lastweek": return span(.weekOfYear, back: 1)
        case "next-week", "nextweek": return span(.weekOfYear, back: -1)
        case "month", "this-month", "thismonth": return span(.month, back: 0)
        case "last-month", "lastmonth": return span(.month, back: 1)
        case "year", "this-year", "thisyear": return span(.year, back: 0)
        case "last-year", "lastyear": return span(.year, back: 1)
        default: break
        }
        // 7d, 2w, 3m, 1y: that long up to the end of today.
        if let unit = value.last, "dwmy".contains(unit), let count = Int(value.dropLast()), count > 0, count < 10_000 {
            let component: Calendar.Component = ["d": .day, "w": .weekOfYear, "m": .month, "y": .year][String(unit)]!
            guard let end = calendar.date(byAdding: .day, value: 1, to: today),
                  let start = calendar.date(byAdding: component, value: -count, to: end) else { return nil }
            return start..<end
        }
        // A month by name: "dec" or "december" this year, "dec-2025" another year.
        let nameParts = value.split(whereSeparator: { $0 == "-" || $0 == " " }).map(String.init)
        if let name = nameParts.first, name.count >= 3, name.allSatisfy(\.isLetter),
           let index = months.firstIndex(where: { $0.hasPrefix(name) }) {
            let year = nameParts.count > 1 ? Int(nameParts[1]) : calendar.component(.year, from: now)
            guard let year, nameParts.count <= 2 else { return nil }
            return month(year: year, month: index + 1, calendar: calendar)
        }
        // 2026, 2026-12, 2026-12-18
        let dashed = value.split(separator: "-").map(String.init)
        if let first = dashed.first, first.count == 4, let year = Int(first), dashed.allSatisfy({ Int($0) != nil }) {
            switch dashed.count {
            case 1:
                guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
                      let end = calendar.date(byAdding: .year, value: 1, to: start) else { return nil }
                return start..<end
            case 2: return month(year: year, month: Int(dashed[1])!, calendar: calendar)
            case 3: return day(year: year, month: Int(dashed[1])!, day: Int(dashed[2])!, calendar: calendar)
            default: return nil
            }
        }
        // 18/12/2026, 18/12/26, 18/12 (this year), also with dots or dashes: day first.
        let parts = value.split(whereSeparator: { $0 == "/" || $0 == "." || $0 == "-" }).map(String.init)
        // 3/2026: a month and its year.
        if parts.count == 2, parts[1].count == 4, let m = Int(parts[0]), let y = Int(parts[1]) {
            return month(year: y, month: m, calendar: calendar)
        }
        if parts.count == 2 || parts.count == 3, parts.allSatisfy({ Int($0) != nil }) {
            var year = parts.count == 3 ? Int(parts[2])! : calendar.component(.year, from: now)
            if year < 100 { year += 2000 }
            return day(year: year, month: Int(parts[1])!, day: Int(parts[0])!, calendar: calendar)
        }
        return nil
    }

    private static func month(year: Int, month: Int, calendar: Calendar) -> Range<Date>? {
        guard (1...12).contains(month),
              let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let end = calendar.date(byAdding: .month, value: 1, to: start) else { return nil }
        return start..<end
    }

    private static func day(year: Int, month: Int, day: Int, calendar: Calendar) -> Range<Date>? {
        let parts = DateComponents(year: year, month: month, day: day)
        guard (1...12).contains(month), (1...31).contains(day), parts.isValidDate(in: calendar),
              let start = calendar.date(from: parts),
              let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        return start..<end
    }
}
