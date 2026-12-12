import MyNotesCore
import SwiftUI

/// Search, sorting and the list of notes for the chosen topic or filter.
struct NoteListView: View {
    @EnvironmentObject var store: NotesStore
    @EnvironmentObject var state: AppState
    @EnvironmentObject var actions: AppActions
    @FocusState private var searchFocused: Bool

    var body: some View {
        let notes = store.notes(filter: state.filter, search: state.search, sort: state.sort)
        let sections = store.sections(notes, grouping: state.grouping)
        let topicNames = store.topicNames
        let now = store.now()
        let showTopic: Bool = {
            if case .topic = state.filter { return false }
            return state.grouping != .topic
        }()

        VStack(spacing: 0) {
            header
            Divider()
            if notes.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                List(selection: $state.selection) {
                    ForEach(sections) { section in
                        if state.grouping == .none {
                            rows(section.notes, topicNames: topicNames, now: now, showTopic: showTopic)
                        } else {
                            Section("\(section.title) · \(section.notes.count)") {
                                rows(section.notes, topicNames: topicNames, now: now, showTopic: showTopic)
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
            footer(count: notes.count)
        }
        .onChange(of: state.focusSearchToken) {
            searchFocused = true
        }
    }

    private func reveal(_ proxy: ScrollViewProxy) {
        guard state.selection.count == 1, let id = state.selection.first else { return }
        DispatchQueue.main.async { proxy.scrollTo(id) }
    }

    private func rows(_ notes: [Note], topicNames: [UUID: String], now: Date, showTopic: Bool) -> some View {
        ForEach(notes) { note in
            NoteRow(
                note: note,
                topicName: showTopic ? filedUnder(note, topicNames: topicNames) : nil,
                now: now,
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
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search", text: $state.search)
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
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            if !state.search.isEmpty {
                Text("No notes match “\(state.search)”").foregroundStyle(.secondary)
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

    private func footer(count: Int) -> some View {
        HStack {
            if state.selection.count > 1 {
                Text("\(state.selection.count) of \(count) selected")
            } else {
                Text("\(count) note\(count == 1 ? "" : "s")")
            }
            Spacer()
            if count > 1, state.listWidth >= 290 {
                Text("⌘-click or ⇧-click to select several")
            }
        }
        .lineLimit(1)
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }
}

struct NoteRow: View {
    let note: Note
    let topicName: String?
    let now: Date
    let toggleStar: () -> Void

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
                    Text(note.title)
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
                if !preview.isEmpty {
                    Text(preview)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if note.expiresAt != nil || !note.references.isEmpty || topicName != nil {
                    HStack(spacing: 8) {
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
