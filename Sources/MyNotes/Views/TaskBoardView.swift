import MyNotesCore
import SwiftUI

/// Which notes the task board looks at.
enum TaskScope: String, CaseIterable, Identifiable {
    case important, all
    var id: String { rawValue }
    var label: String { self == .important ? "VIP & Starred" : "All Notes" }
}

/// Every task still to do, note by note: each note is an epic and its checklist lines are its tasks.
/// Ticking a task here ticks it in the note.
struct TaskBoardView: View {
    @EnvironmentObject var store: NotesStore
    @EnvironmentObject var state: AppState
    @AppStorage("taskScope") private var scope = TaskScope.important
    @AppStorage("taskShowDone") private var showDone = false
    @State private var filterText = ""

    struct Epic: Identifiable {
        let note: Note
        let tasks: [NoteTask]
        let progress: TaskProgress
        var id: UUID { note.id }
    }

    private func epics(today: Date) -> (epics: [Epic], lockedImportant: Int) {
        let words = SearchText.words(filterText)
        var found: [Epic] = []
        var locked = 0
        for note in store.library.notes where !note.isTrashed {
            if scope == .important, !(note.vip || note.starred) { continue }
            if note.isConcealed {
                if note.vip || note.starred { locked += 1 }
                continue
            }
            let all = store.tasks(of: note)
            let progress = Tasks.progress(of: all, now: store.now(), calendar: store.calendar)
            guard progress.open > 0 || (showDone && !all.isEmpty) else { continue }
            var shown = showDone ? all : all.filter { !$0.done }
            if !words.isEmpty {
                // The title of the epic, or the text of a task, has every word.
                if !words.allSatisfy({ SearchText.contains(note.title, $0) }) {
                    shown = shown.filter { task in words.allSatisfy { SearchText.contains(task.text, $0) } }
                }
                if shown.isEmpty { continue }
            }
            found.append(Epic(note: note, tasks: shown, progress: progress))
        }
        found.sort { a, b in
            if a.note.vip != b.note.vip { return a.note.vip }
            if (a.progress.overdue > 0) != (b.progress.overdue > 0) { return a.progress.overdue > 0 }
            if a.progress.nextDue != b.progress.nextDue {
                return (a.progress.nextDue ?? .distantFuture) < (b.progress.nextDue ?? .distantFuture)
            }
            return a.note.updatedAt > b.note.updatedAt
        }
        return (found, locked)
    }

    var body: some View {
        let today = store.calendar.startOfDay(for: store.now())
        let (epics, locked) = epics(today: today)
        let open = epics.reduce(0) { $0 + $1.progress.open }
        let late = epics.reduce(0) { $0 + $1.progress.overdue }
        VStack(spacing: 0) {
            header(open: open, late: late, epics: epics.count)
            Divider()
            if epics.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(epics) { epic in
                            EpicCard(epic: epic, today: today)
                        }
                        if locked > 0 {
                            Text("\(locked) locked encrypted note\(locked == 1 ? " is" : "s are") not shown. Unlock to see \(locked == 1 ? "its" : "their") tasks.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func header(open: Int, late: Int, epics: Int) -> some View {
        HStack(spacing: 10) {
            Button {
                state.sidebarVisible.toggle()
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(.borderless)
            .help("Show or hide topics")
            Label("Tasks", systemImage: "checklist")
                .font(.headline)
            (Text("\(open) open")
                + (late > 0 ? Text(" · \(late) late").foregroundColor(.red) : Text(""))
                + Text(" in \(epics) note\(epics == 1 ? "" : "s")"))
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
                TextField("Filter tasks", text: $filterText)
                    .textFieldStyle(.plain)
                    .frame(width: 140)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
            Picker("Notes", selection: $scope) {
                ForEach(TaskScope.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Show the tasks of your VIP and starred notes, or of every note")
            Toggle("Done", isOn: $showDone)
                .toggleStyle(.checkbox)
                .help("Show ticked tasks too")
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .windowDragArea()
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "checklist.checked")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.tertiary)
            Text(filterText.isEmpty
                 ? (scope == .important ? "No open tasks in your VIP and starred notes" : "No open tasks")
                 : "No tasks match “\(filterText)”")
                .foregroundStyle(.secondary)
            Text("Write a task in any note as a checklist line: “- [ ] Call the bank”. Add “due:20/12” at the end to give it a date. Star a note, or make it VIP, to see its tasks here.")
                .font(.callout)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            if scope == .important {
                Button("Show All Notes") { scope = .all }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// One note and its tasks on the task board.
private struct EpicCard: View {
    let epic: TaskBoardView.Epic
    let today: Date
    @EnvironmentObject var store: NotesStore
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if epic.note.vip { Image(systemName: "crown.fill").foregroundStyle(.orange).font(.caption) }
                if epic.note.starred { Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption) }
                if let color = epic.note.color { Circle().fill(color.color).frame(width: 8, height: 8) }
                Button {
                    open(line: nil)
                } label: {
                    Text(epic.note.title).font(.headline).lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("Open this note")
                Spacer()
                if let filed = filedUnder {
                    Label(filed, systemImage: "tag").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text("\(epic.progress.done) of \(epic.progress.total)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                ProgressView(value: Double(epic.progress.done), total: Double(max(epic.progress.total, 1)))
                    .frame(width: 70)
                    .tint(epic.progress.open == 0 ? .green : .accentColor)
            }
            VStack(alignment: .leading, spacing: 5) {
                ForEach(epic.tasks, id: \.line) { task in
                    row(task)
                }
            }
            .padding(.leading, 2)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor)))
    }

    private var filedUnder: String? {
        let names = epic.note.topicIDs.compactMap { store.topic($0)?.name }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    private func row(_ task: NoteTask) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button {
                store.toggleTask(epic.note.id, line: task.line)
            } label: {
                Image(systemName: task.done ? "checkmark.square.fill" : "square")
                    .foregroundStyle(task.done ? Color.green : Color.secondary)
                    .font(.body)
            }
            .buttonStyle(.plain)
            .help(task.done ? "Mark as not done" : "Mark as done")
            Text(task.text.isEmpty ? "(empty task)" : task.text)
                .strikethrough(task.done)
                .foregroundStyle(task.done ? Color.secondary : Color.primary)
                .lineLimit(2)
                .contentShape(Rectangle())
                .onTapGesture { open(line: task.line) }
                .help("Open the note at this task")
            Spacer(minLength: 8)
            if let due = task.due {
                Label(dueText(due), systemImage: "calendar")
                    .font(.caption)
                    .foregroundStyle(!task.done && due < today ? Color.red : store.calendar.isDate(due, inSameDayAs: today) ? Color.orange : Color.secondary)
                    .labelStyle(.titleAndIcon)
            }
        }
    }

    private func dueText(_ date: Date) -> String {
        let calendar = store.calendar
        let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        case 2..<7: return date.formatted(.dateTime.weekday(.wide))
        default:
            return calendar.isDate(date, equalTo: today, toGranularity: .year)
                ? date.formatted(.dateTime.day().month(.abbreviated))
                : date.formatted(.dateTime.day().month(.abbreviated).year())
        }
    }

    /// Leaves the board for the note, scrolled to the task when one was clicked.
    private func open(line: Int?) {
        state.filter = .all
        state.search = ""
        state.selection = [epic.note.id]
        if let line { state.revealLine = (epic.note.id, line) }
    }
}
