import Foundation

/// Search looks at a note's title, its body, its cards (title, address and comment) and the names of
/// its topics and groups. Every word typed must be found somewhere; case and accents do not matter.
public enum SearchText {
    /// Text made ready for comparing: lower case, accents removed.
    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The words of what was typed in the search field.
    public static func words(_ search: String) -> [String] {
        search.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public static func contains(_ text: String, _ word: String) -> Bool {
        text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// Where the words occur in the text, in order and without overlaps. For highlighting.
    public static func ranges(of words: [String], in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        for word in words where !word.isEmpty {
            var from = text.startIndex
            while from < text.endIndex,
                  let range = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
                found.append(range)
                from = range.upperBound
            }
        }
        found.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for range in found {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// A long line cut down to the part around the first word found, so the match shows in a short row.
    public static func excerpt(of line: String, around words: [String], lead: Int = 24) -> String {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard let first = ranges(of: words, in: line).first else { return line }
        let before = line.distance(from: line.startIndex, to: first.lowerBound)
        guard before > lead + 8 else { return line }
        var start = line.index(first.lowerBound, offsetBy: -lead)
        // Start at a word, not in the middle of one.
        if let space = line[start..<first.lowerBound].firstIndex(of: " ") { start = line.index(after: space) }
        return "…" + line[start...]
    }
}

/// Where a search found a note, and the line to show for it in the list.
public struct SearchMatch: Equatable {
    public enum Place: Equatable { case title, body, card, task }
    public var place: Place
    /// The line with the match. Empty for a match in the title, which the list shows anyway.
    public var line: String

    public init(place: Place, line: String = "") {
        self.place = place
        self.line = line
    }
}

public extension Note {
    /// Where the searched words are in this note: the first line of the body or the first card that
    /// has a word the title does not. Nil when they are only in its topic and group names.
    func searchMatch(words: [String]) -> SearchMatch? {
        searchMatch(query: SearchQuery(anyWords: words))
    }

    /// The line to show in the list for a search: where its words were found, or for a search of
    /// tasks alone (task:open, due:week) the first task it found.
    func searchMatch(query: SearchQuery, now: Date = Date(), calendar: Calendar = .current) -> SearchMatch? {
        let terms = query.positiveTerms
        if terms.isEmpty {
            guard query.tasks != nil || query.due != nil, !isConcealed else { return nil }
            let today = calendar.startOfDay(for: now)
            let tasks = self.tasks(now: now, calendar: calendar)
            let pick: NoteTask?
            switch query.tasks {
            case .done?: pick = tasks.last(where: \.done)
            case .overdue?: pick = tasks.first { !$0.done && ($0.due ?? .distantFuture) < today }
            default:
                pick = tasks.first { task in
                    guard !task.done else { return false }
                    guard let range = query.due else { return true }
                    return task.due.map(range.contains) ?? false
                }
            }
            return pick.map { SearchMatch(place: .task, line: $0.text) }
        }
        let title = self.title
        let inTitle = terms.filter { ($0.field == .any || $0.field == .title) && SearchText.contains(title, $0.text) }
        // A locked note has nothing but its title to look in.
        if isConcealed { return inTitle.isEmpty ? nil : SearchMatch(place: .title) }
        let elsewhere = terms.filter { $0.field == .any && !inTitle.contains($0) }.map(\.text)
        let inText = elsewhere + terms.filter { $0.field == .body || $0.field == .task }.map(\.text)
        let inCards = elsewhere + terms.filter { $0.field == .card }.map(\.text)
        if !inText.isEmpty {
            let lines = plainText.split(whereSeparator: \.isNewline).map(String.init)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            for line in lines.dropFirst() where inText.contains(where: { SearchText.contains(line, $0) }) {
                let isTask = Tasks.pattern.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
                return SearchMatch(place: isTask ? .task : .body, line: SearchText.excerpt(of: Self.unmarked(line), around: inText))
            }
        }
        if !inCards.isEmpty {
            for reference in references {
                for field in [reference.title, reference.comment, reference.location] {
                    for line in field.split(whereSeparator: \.isNewline).map(String.init)
                    where inCards.contains(where: { SearchText.contains(line, $0) }) {
                        return SearchMatch(place: .card, line: SearchText.excerpt(of: line, around: inCards))
                    }
                }
            }
        }
        return inTitle.isEmpty ? nil : SearchMatch(place: .title)
    }

    /// A body line without the "#" of a heading or the "- " of a list item in front.
    private static func unmarked(_ line: String) -> String {
        var rest = Substring(line.trimmingCharacters(in: .whitespaces))
        let hashes = rest.prefix { $0 == "#" }
        if !hashes.isEmpty, hashes.count <= 6, rest.dropFirst(hashes.count).first == " " {
            rest = rest.dropFirst(hashes.count)
        } else if rest.hasPrefix("- ") || rest.hasPrefix("* ") {
            rest = rest.dropFirst(2)
            // A task's box: the list shows the task's own words.
            if rest.hasPrefix("[ ] ") || rest.hasPrefix("[x] ") || rest.hasPrefix("[X] ") { rest = rest.dropFirst(4) }
        }
        return rest.trimmingCharacters(in: .whitespaces)
    }
}
