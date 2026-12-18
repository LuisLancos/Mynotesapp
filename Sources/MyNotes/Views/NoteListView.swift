import MyNotesCore
import SwiftUI

/// Search, sorting and the list of notes for the chosen topic or filter.
struct NoteListView: View {
    @EnvironmentObject var store: NotesStore
    @EnvironmentObject var state: AppState
    @EnvironmentObject var actions: AppActions
    @FocusState private var searchFocused: Bool

    var body: some View {
        let query = SearchQuery.parse(state.search, now: store.now(), calendar: store.calendar)
        let notes = store.notes(filter: state.filter, query: query, sort: state.sort)
        let words = query.highlightWords
        // How many more notes the search finds outside the part of the library that is on show.
        let elsewhere: Int = {
            guard !query.isEmpty else { return 0 }
            switch state.filter {
            case .all, .trash: return 0
            default: return max(0, store.notes(filter: .all, query: query).count - notes.count)
            }
        }()
        // Best matches first: grouping by date or topic would split that order up.
        let sections = store.sections(notes, grouping: query.positiveTerms.isEmpty ? state.grouping : .none)
        let topicNames = store.topicNames
        let now = store.now()
        let showTopic: Bool = {
            if case .topic = state.filter { return false }
            return state.grouping != .topic
        }()

        VStack(spacing: 0) {
            header
            if !query.problems.isEmpty {
                Label(query.problems.joined(separator: " "), systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
            }
            Divider()
            if notes.isEmpty {
                emptyState(elsewhere: elsewhere)
            } else {
                ScrollViewReader { proxy in
                List(selection: $state.selection) {
                    ForEach(sections) { section in
                        if section.title.isEmpty {
                            rows(section.notes, topicNames: topicNames, now: now, showTopic: showTopic, words: words, query: query)
                        } else {
                            Section("\(section.title) · \(section.notes.count)") {
                                rows(section.notes, topicNames: topicNames, now: now, showTopic: showTopic, words: words, query: query)
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .contextMenu(forSelectionType: UUID.self) { ids in
                    NoteMenuItems(ids: ids, store: store, actions: actions).all
                } primaryAction: { _ in
                    state.focusEditorToken += 1
                }
                .onDeleteCommand {
                    let ids = state.selection
                    if case .trash = state.filter { actions.deleteForever(ids) } else { actions.trash(ids) }
                }
                // The note being worked on stays in sight: a new note, or one that moved when it changed,
                // would otherwise sit just above the rows on show.
                .onChange(of: state.selection) { reveal(proxy) }
                .onChange(of: notes.first?.id) { reveal(proxy) }
                }
            }
            Divider()
            footer(count: notes.count, elsewhere: elsewhere)
        }
        .onChange(of: state.focusSearchToken) {
            searchFocused = true
        }
    }

    /// The magnifying glass: a menu of the ways to narrow a search, each added to the search field.
    private var searchHelp: some View {
        Menu {
            Section("Search only in") {
                Button("Titles — title:") { addToSearch("title:") }
                Button("The text of notes — body:") { addToSearch("body:") }
                Button("Cards: links, files, emails — card:") { addToSearch("card:") }
                Button("Topic and group names — topic:") { addToSearch("topic:") }
                Button("Tasks — task:") { addToSearch("task:") }
            }
            Section("Edited or created") {
                Button("Edited today — date:today") { addToSearch("date:today") }
                Button("Edited this week — date:week") { addToSearch("date:week") }
                Button("Edited in the last 30 days — date:30d") { addToSearch("date:30d") }
                Button("Edited between two dates — date:1/12..18/12") { addToSearch("date:1/12..18/12") }
                Button("Created this month — created:month") { addToSearch("created:month") }
            }
            Section("Tasks") {
                Button("Notes with tasks to do — task:open") { addToSearch("task:open") }
                Button("Notes with late tasks — task:overdue") { addToSearch("task:overdue") }
                Button("Tasks due this week — due:week") { addToSearch("due:week") }
            }
            Divider()
            Text("Other words are looked for anywhere; every one must be found.")
            Text("\"Quotes\" keep words together; -word leaves out notes that have it.")
        } label: {
            Image(systemName: "magnifyingglass")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help("Ways to narrow the search")
    }

    private func addToSearch(_ part: String) {
        let current = state.search.trimmingCharacters(in: .whitespaces)
        state.search = current.isEmpty ? part : current + " " + part
        searchFocused = true
    }

    private func reveal(_ proxy: ScrollViewProxy) {
        guard state.selection.count == 1, let id = state.selection.first else { return }
        DispatchQueue.main.async { proxy.scrollTo(id) }
    }

    private func rows(_ notes: [Note], topicNames: [UUID: String], now: Date, showTopic: Bool, words: [String], query: SearchQuery) -> some View {
        ForEach(notes) { note in
            NoteRow(
                note: note,
                topicName: showTopic ? filedUnder(note, topicNames: topicNames) : nil,
                now: now,
                words: words,
                match: query.isEmpty ? nil : note.searchMatch(query: query, now: store.now(), calendar: store.calendar),
                progress: store.taskProgress(of: note),
                toggleStar: { store.setStarred([note.id], !note.starred) }
            )
            .tag(note.id)
        }
    }

    /// The note's topics and groups, as one short line.
    private func filedUnder(_ note: Note, topicNames: [UUID: String]) -> String? {
        let names = note.topicIDs.compactMap { topicNames[$0] }
            + note.groupIDs.compactMap { id in store.library.groups.first { $0.id == id }?.name }
        return names.isEmpty ? nil : names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.joined(separator: ", ")
    }

    private var header: some View {
        HStack(spacing: 7) {
            Button {
                state.sidebarVisible.toggle()
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(.borderless)
            .help("Show or hide topics")

            HStack(spacing: 5) {
                searchHelp
                TextField("Search   title: body: date: task:", text: $state.search)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                if !state.search.isEmpty {
                    Button {
                        state.search = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: .separatorColor)))

            Menu {
                Picker("Sort By", selection: $state.sort) {
                    ForEach(NoteSort.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("Group By", selection: $state.grouping) {
                    ForEach(NoteGrouping.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Sort and group notes")

            Button {
                state.pinned.toggle()
            } label: {
                Image(systemName: state.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(state.pinned ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.borderless)
            .help(state.pinned ? "Pinned: stays open while you use other apps" : "Pin to keep this panel open")

            Button {
                actions.newNote()
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.borderless)
            .help("New note (⌘N, or ⌃⌥N from anywhere)")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .windowDragArea()
    }

    private func emptyState(elsewhere: Int) -> some View {
        VStack(spacing: 8) {
            Spacer()
            if !state.search.isEmpty {
                Text(elsewhere > 0 ? "No notes here match “\(state.search)”" : "No notes match “\(state.search)”")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if elsewhere > 0 {
                    Button("Show \(elsewhere) in All Notes") { state.filter = .all }
                }
            } else if case .trash = state.filter {
                Text("The Trash is empty").foregroundStyle(.secondary)
            } else {
                Text("No notes here yet").foregroundStyle(.secondary)
                Button("New Note") { actions.newNote() }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func footer(count: Int, elsewhere: Int) -> some View {
        HStack {
            if state.selection.count > 1 {
                Text("\(state.selection.count) of \(count) selected")
            } else if !state.search.isEmpty {
                Text("\(count) found")
            } else {
                Text("\(count) note\(count == 1 ? "" : "s")")
            }
            Spacer()
            if elsewhere > 0 {
                Button("\(elsewhere) more in All Notes") { state.filter = .all }
                    .buttonStyle(.link)
                    .help("The search looks in the part of your notes chosen on the left. Click to search all of them.")
            } else if count > 1, state.listWidth >= 290 {
                Text("⌘-click or ⇧-click to select several")
            }
        }
        .lineLimit(1)
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .windowDragArea()
    }
}

struct NoteRow: View {
    let note: Note
    let topicName: String?
    let now: Date
    /// The words being searched for, marked wherever the row shows them.
    var words: [String] = []
    /// Where the search found the note.
    var match: SearchMatch?
    /// How far the note's tasks have got.
    var progress = TaskProgress()
    let toggleStar: () -> Void

    /// The text with the searched words marked.
    private func marked(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        guard !words.isEmpty else { return out }
        for range in SearchText.ranges(of: words, in: text) {
            guard let from = AttributedString.Index(range.lowerBound, within: out),
                  let to = AttributedString.Index(range.upperBound, within: out) else { continue }
            out[from..<to].backgroundColor = .yellow
            out[from..<to].foregroundColor = .black
        }
        return out
    }

    private var dateLabel: String {
        let date = note.updatedAt
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year(.twoDigits))
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Button(action: toggleStar) {
                Image(systemName: note.starred ? "star.fill" : "star")
                    .font(.caption)
                    .foregroundStyle(note.starred ? Color.yellow : Color.secondary.opacity(0.45))
            }
            .buttonStyle(.plain)
            .disabled(note.isTrashed)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if note.vip, !note.isTrashed {
                        Image(systemName: "crown.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .help("VIP: always at the top")
                    }
                    if let color = note.color {
                        Circle().fill(color.color).frame(width: 9, height: 9)
                    }
                    if note.isEncrypted {
                        Image(systemName: note.isConcealed ? "lock.fill" : "lock.open.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(marked(note.title))
                        .fontWeight(.semibold)
                        .foregroundStyle(note.isConcealed ? Color.secondary : Color.primary)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(dateLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                let preview = note.preview
                // While searching, the line that has the match takes the place of the usual second line.
                if let match, match.place != .title {
                    HStack(spacing: 4) {
                        if match.place == .task {
                            Image(systemName: "square")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .help("Found in a task of this note")
                        }
                        if match.place == .card {
                            Image(systemName: "paperclip")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .help("Found in a card of this note")
                        }
                        Text(marked(match.line))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else if !preview.isEmpty {
                    Text(marked(preview))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if note.expiresAt != nil || !note.references.isEmpty || topicName != nil || !progress.isEmpty {
                    HStack(spacing: 8) {
                        if !progress.isEmpty {
                            Label("\(progress.done)/\(progress.total)", systemImage: progress.open == 0 ? "checkmark.circle.fill" : "checklist")
                                .foregroundStyle(progress.overdue > 0 ? Color.red : progress.open == 0 ? Color.green : Color.secondary)
                                .help(progress.overdue > 0
                                      ? "\(progress.done) of \(progress.total) tasks done, \(progress.overdue) late"
                                      : "\(progress.done) of \(progress.total) tasks done")
                        }
                        if let topicName {
                            Label(topicName, systemImage: "tag")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if !note.references.isEmpty {
                            Label("\(note.references.count)", systemImage: "paperclip")
                                .foregroundStyle(.secondary)
                        }
                        if let expires = note.expiresAt, !note.isTrashed {
                            Label(ExpiryText.remaining(until: expires, now: now), systemImage: "hourglass")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption2)
                    .labelStyle(.titleAndIcon)
                }
            }
        }
        .padding(.vertical, 3)
    }
}
