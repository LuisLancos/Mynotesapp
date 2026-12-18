import MyNotesCore
import SwiftUI
import UniformTypeIdentifiers

/// The whole panel: topics on the left, the note list, then the note itself.
struct RootView: View {
    @EnvironmentObject var store: NotesStore
    @EnvironmentObject var state: AppState
    @EnvironmentObject var actions: AppActions
    @State private var dropTargeted = false

    /// The open note, when something dropped on the panel can be added to it.
    private var dropTarget: Note? {
        guard state.activeFile == nil, state.selection.count == 1, let id = state.selection.first,
              let note = store.note(id), !note.isTrashed, !note.isConcealed
        else { return nil }
        return note
    }

    var body: some View {
        VStack(spacing: 0) {
            GrabStrip()
            if let problem = store.lastError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text(problem).font(.callout).lineLimit(2)
                    Spacer()
                    Button("Dismiss") { store.lastError = nil }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.yellow.opacity(0.15))
                Divider()
            }
            if let notice = state.notice {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill").foregroundStyle(Color.accentColor)
                    Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("OK") { state.notice = nil }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.12))
                Divider()
            }
            HStack(spacing: 0) {
                if state.sidebarVisible {
                    SidebarView()
                        .frame(width: state.sidebarWidth)
                    PaneDivider(size: $state.sidebarWidth, range: AppState.sidebarRange)
                }
                if let path = state.activeFile, let files = actions.documents, let document = files.document(at: path) {
                    // A file takes the place of the notes until it is closed or you go back to them.
                    FileViewerView(
                        document: document,
                        actions: actions,
                        openLink: { files.follow($0) },
                        save: { files.save(path) },
                        close: { files.close(path) }
                    )
                    .id(path)
                    .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                } else if state.filter == .tasks {
                    // Every task still to do, note by note, in place of the list and the note.
                    TaskBoardView()
                        .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    NoteListView()
                        .frame(width: state.listWidth)
                    PaneDivider(size: $state.listWidth, range: AppState.listRange)
                    DetailView()
                        .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        // Links and files can be dropped anywhere on the panel: they go to the open note, or start a new one.
        .onDrop(of: [UTType.fileURL, UTType.url], isTargeted: $dropTargeted) { providers in
            actions.handleDrop(providers, into: dropTarget?.id)
        }
        .overlay(alignment: .bottom) {
            if dropTargeted {
                Label(dropTarget.map { "Drop to add to “\($0.title)”" } ?? "Drop to start a new note", systemImage: "plus.circle.fill")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.accentColor))
                    .foregroundStyle(.white)
                    .padding(.bottom, 16)
                    .frame(maxWidth: 520)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(dropTargeted ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: dropTargeted ? 3 : 1)
        )
        .onChange(of: state.selection) { old, new in
            // Leaving a note that was never typed in throws it away.
            let left = old.subtracting(new)
            guard !left.isEmpty else { return }
            DispatchQueue.main.async {
                for id in left { store.discardIfEmpty(id) }
            }
        }
    }
}

struct DetailView: View {
    @EnvironmentObject var store: NotesStore
    @EnvironmentObject var state: AppState

    var body: some View {
        let selected = state.selection.filter { store.note($0) != nil }
        if selected.count == 1, let id = selected.first {
            EditorView(noteID: id)
                .id(id)
        } else if selected.count > 1 {
            BulkView(ids: selected)
        } else {
            EmptyDetailView()
        }
    }
}

struct EmptyDetailView: View {
    @EnvironmentObject var actions: AppActions

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "note.text")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
            Text("No note selected")
                .font(.title3)
                .foregroundStyle(.secondary)
            Button {
                actions.newNote()
            } label: {
                Label("New Note", systemImage: "square.and.pencil")
            }
            .controlSize(.large)
            VStack(alignment: .leading, spacing: 5) {
                shortcut("⌃⌥N", "New note from anywhere")
                shortcut("⌃⌥B", "New note about the page open in your browser")
                shortcut("⌃⌥M", "Show or hide this panel")
                shortcut("⌘V", "Paste a link, file or picture as a new note")
            }
            .padding(.top, 8)
            Text("You can also drop files, folders, pictures, videos and links here.")
                .font(.callout)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func shortcut(_ keys: String, _ what: String) -> some View {
        HStack(spacing: 10) {
            Text(keys)
                .font(.system(.callout, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .quaternaryLabelColor)))
                .frame(width: 64, alignment: .trailing)
            Text(what)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

/// Shown when several notes are selected: act on all of them at once.
struct BulkView: View {
    let ids: Set<UUID>
    @EnvironmentObject var store: NotesStore
    @EnvironmentObject var state: AppState
    @EnvironmentObject var actions: AppActions
    @State private var showTopics = false

    var body: some View {
        let notes = store.notes(withIDs: ids)
        let inTrash = !notes.isEmpty && notes.allSatisfy(\.isTrashed)
        let items = NoteMenuItems(ids: ids, store: store, actions: actions)

        VStack(spacing: 16) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
            Text("\(notes.count) notes selected")
                .font(.title2)

            if inTrash {
                HStack(spacing: 10) {
                    Button("Restore") { actions.restore(ids) }
                    Button("Delete Forever…", role: .destructive) { actions.deleteForever(ids) }
                }
                .controlSize(.large)
            } else {
                HStack(spacing: 10) {
                    Button {
                        showTopics = true
                    } label: {
                        Label("Topics and Groups", systemImage: "tag")
                    }
                    .popover(isPresented: $showTopics, arrowEdge: .bottom) {
                        TopicPicker(ids: ids, store: store, actions: actions)
                    }
                    Menu {
                        items.colorItems
                    } label: {
                        Label("Colour", systemImage: "paintpalette")
                    }
                    Menu {
                        items.expiryItems
                    } label: {
                        Label("Disappear After", systemImage: "hourglass")
                    }
                    Menu {
                        items.exportItems
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                }
                .fixedSize()
                .controlSize(.large)

                HStack(spacing: 10) {
                    Button {
                        store.setVIP(ids, !notes.allSatisfy(\.vip))
                    } label: {
                        Label(notes.allSatisfy(\.vip) ? "Remove VIP" : "Make VIP", systemImage: "crown")
                    }
                    Button {
                        store.setStarred(ids, !notes.allSatisfy(\.starred))
                    } label: {
                        Label(notes.allSatisfy(\.starred) ? "Remove Stars" : "Star All", systemImage: "star")
                    }
                    Button(role: .destructive) {
                        actions.trash(ids)
                    } label: {
                        Label("Delete \(notes.count) Notes", systemImage: "trash")
                    }
                }
                .controlSize(.large)

                Text("Deleted notes wait in the Trash for \(store.library.settings.trashRetentionDays) days.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Clear Selection") { state.selection = [] }
                .buttonStyle(.link)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The actions that apply to one or many notes. Used by the right-click menu, the editor and the bulk view.
/// Dependencies are passed in directly because menu content does not always see the environment.
struct NoteMenuItems {
    let ids: Set<UUID>
    let store: NotesStore
    let actions: AppActions

    private func topicToggle(_ topic: Topic, _ notes: [Note]) -> some View {
        Toggle(topic.name, isOn: Binding(
            get: { !notes.isEmpty && notes.allSatisfy { $0.topicIDs.contains(topic.id) } },
            set: { on in
                if on { store.assignTopic(topic.id, to: ids) } else { store.unassignTopic(topic.id, from: ids) }
            }
        ))
    }

    /// Topics and groups with ticks: a note can be in as many as you like.
    @ViewBuilder var topicItems: some View {
        let notes = store.notes(withIDs: ids)
        let groups = store.sortedGroups
        ForEach(groups) { group in
            Section(group.name) {
                ForEach(store.topics(inGroup: group.id)) { topicToggle($0, notes) }
            }
        }
        let loose = store.topics(inGroup: nil)
        if !loose.isEmpty {
            Section(groups.isEmpty ? "Topics" : "Other Topics") {
                ForEach(loose) { topicToggle($0, notes) }
            }
        }
        if !groups.isEmpty {
            Section("Whole Groups") {
                ForEach(groups) { group in
                    Toggle(group.name, isOn: Binding(
                        get: { !notes.isEmpty && notes.allSatisfy { $0.groupIDs.contains(group.id) } },
                        set: { on in
                            if on { store.assignGroup(group.id, to: ids) } else { store.unassignGroup(group.id, from: ids) }
                        }
                    ))
                }
            }
        }
        Divider()
        Button("New Topic…") { actions.promptNewTopic(assignTo: ids) }
        if notes.contains(where: { !$0.topicIDs.isEmpty || !$0.groupIDs.isEmpty }) {
            Button("Remove from All Topics and Groups") { store.clearTopicsAndGroups(ids) }
        }
    }

    @ViewBuilder var colorItems: some View {
        ForEach(NoteColor.allCases) { color in
            Button {
                store.setColor(ids, color)
            } label: {
                Label { Text(color.label) } icon: { Image(nsImage: color.dot) }
            }
        }
        Divider()
        Button("No Colour") { store.setColor(ids, nil) }
    }

    @ViewBuilder var expiryItems: some View {
        ForEach(ExpiryPreset.allCases) { preset in
            Button(preset.label) { actions.setExpiry(ids, preset: preset) }
        }
        Divider()
        Button("Never — Keep") { store.setExpiry(ids, nil) }
    }

    @ViewBuilder var exportItems: some View {
        if ids.count == 1, let id = ids.first {
            Button("Save as a File (.md, .env, any)…") { actions.saveAsFile(id) }
            Divider()
        }
        ForEach(ExportFormat.allCases) { format in
            Button(format.label) { actions.export(ids: ids, format: format) }
        }
        Divider()
        Button("Copy as Markdown") { actions.copyAsMarkdown(ids) }
    }

    @ViewBuilder var all: some View {
        let notes = store.notes(withIDs: ids)
        if notes.isEmpty {
            Button("New Note") { actions.newNote() }
        } else if notes.allSatisfy(\.isTrashed) {
            Button("Restore") { actions.restore(ids) }
            Button("Delete Forever…", role: .destructive) { actions.deleteForever(ids) }
        } else {
            let allStarred = notes.allSatisfy(\.starred)
            let allVIP = notes.allSatisfy(\.vip)
            Button(allVIP ? "Remove VIP" : "Make VIP — Keep at the Top") { store.setVIP(ids, !allVIP) }
            Button(allStarred ? "Remove Star" : "Star") { store.setStarred(ids, !allStarred) }
            Menu("Topics and Groups") { topicItems }
            Menu("Colour") { colorItems }
            Menu("Disappear After") { expiryItems }
            Menu("Export") { exportItems }
            if notes.contains(where: { !$0.isEncrypted }) {
                Button(notes.count > 1 ? "Encrypt \(notes.count) Notes…" : "Encrypt…") { actions.encrypt(ids) }
            }
            if notes.contains(where: \.isEncrypted) {
                Button("Remove Encryption…") { actions.removeEncryption(ids) }
            }
            Divider()
            Button(notes.count > 1 ? "Delete \(notes.count) Notes" : "Delete Note", role: .destructive) {
                actions.trash(ids)
            }
        }
    }
}
