import MyNotesCore
import SwiftUI

private enum NamePrompt: Identifiable {
    case newTopic(groupID: UUID?)
    case newGroup
    case renameTopic(Topic)
    case renameGroup(TopicGroup)

    var id: String {
        switch self {
        case .newTopic(let g): return "new-topic-\(g?.uuidString ?? "none")"
        case .newGroup: return "new-group"
        case .renameTopic(let t): return "rename-topic-\(t.id)"
        case .renameGroup(let g): return "rename-group-\(g.id)"
        }
    }

    var title: String {
        switch self {
        case .newTopic: return "New Topic"
        case .newGroup: return "New Group"
        case .renameTopic: return "Rename Topic"
        case .renameGroup: return "Rename Group"
        }
    }

    var initialText: String {
        switch self {
        case .renameTopic(let t): return t.name
        case .renameGroup(let g): return g.name
        default: return ""
        }
    }
}

/// Topics, groups and the built-in lists.
struct SidebarView: View {
    /// Off: no page is loaded to make a preview picture for a link.
    @AppStorage("websitePreviews") private var websitePreviews = true
    @EnvironmentObject var store: NotesStore
    @EnvironmentObject var state: AppState
    @EnvironmentObject var actions: AppActions
    @State private var collapsed: Set<UUID> = []
    @State private var prompt: NamePrompt?

    private var filterBinding: Binding<NoteFilter?> {
        Binding(
            // While a file is showing, no list of notes is selected; picking one goes back to the notes.
            get: { state.activeFile == nil ? state.filter : nil },
            set: { new in
                guard let new else { return }
                state.activeFile = nil
                guard new != state.filter else { return }
                state.filter = new
                state.selection = []
            }
        )
    }

    var body: some View {
        let counts = store.counts()
        let groups = store.sortedGroups
        let loose = store.topics(inGroup: nil)

        VStack(spacing: 0) {
            List(selection: filterBinding) {
                Section("Notes") {
                    row("All Notes", "tray.full", counts.all).tag(NoteFilter.all)
                    if counts.vip > 0 {
                        row("VIP", "crown", counts.vip).tag(NoteFilter.vip)
                    }
                    row("Starred", "star", counts.starred).tag(NoteFilter.starred)
                    taskRow(counts).tag(NoteFilter.tasks)
                    row("Disappearing", "hourglass", counts.expiring).tag(NoteFilter.expiring)
                    row("No Topic", "tray", counts.unfiled).tag(NoteFilter.unfiled)
                    if counts.encrypted > 0 {
                        row("Encrypted", store.isUnlocked ? "lock.open" : "lock", counts.encrypted).tag(NoteFilter.encrypted)
                    }
                }
                let usedColors = NoteColor.allCases.filter { (counts.byColor[$0] ?? 0) > 0 }
                if !usedColors.isEmpty {
                    Section("Colours") {
                        ForEach(usedColors) { color in
                            HStack {
                                Label { Text(color.label) } icon: {
                                    Image(systemName: "circle.fill").foregroundStyle(color.color)
                                }
                                Spacer()
                                Text("\(counts.byColor[color] ?? 0)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .tag(NoteFilter.color(color))
                        }
                    }
                }
                Section("Groups and Topics") {
                    ForEach(groups) { group in
                        groupRow(group, count: counts.byGroup[group.id] ?? 0)
                            .tag(NoteFilter.group(group.id))
                        if !collapsed.contains(group.id) {
                            ForEach(store.topics(inGroup: group.id)) { topic in
                                topicRow(topic, count: counts.byTopic[topic.id] ?? 0, indented: true)
                                    .tag(NoteFilter.topic(topic.id))
                            }
                        }
                    }
                    ForEach(loose) { topic in
                        topicRow(topic, count: counts.byTopic[topic.id] ?? 0, indented: false)
                            .tag(NoteFilter.topic(topic.id))
                    }
                    if groups.isEmpty && loose.isEmpty {
                        Button {
                            prompt = .newTopic(groupID: nil)
                        } label: {
                            Label("New Topic…", systemImage: "plus")
                        }
                        .buttonStyle(.link)
                    }
                }
                Section("External Files") {
                    ForEach(state.externalFiles, id: \.self) { path in
                        fileRow(path)
                    }
                    Button {
                        actions.openFileInReader()
                    } label: {
                        Label("Open File…", systemImage: "plus")
                    }
                    .buttonStyle(.link)
                    .help("Open a Markdown, code, JSON, .env or other text file to read and edit (⌘O)")
                }
                Section {
                    row("Trash", "trash", counts.trash)
                        .tag(NoteFilter.trash)
                        .contextMenu {
                            Button("Empty Trash…") { actions.emptyTrash() }
                        }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            Divider()
            footer
        }
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }

    @AppStorage("taskScope") private var taskScope = TaskScope.important

    /// Tasks still to do, in the notes the task board is set to show. Late ones in red.
    private func taskRow(_ counts: NoteCounts) -> some View {
        let open = taskScope == .important ? counts.importantOpenTasks : counts.openTasks
        let late = taskScope == .important ? counts.importantOverdueTasks : counts.overdueTasks
        return HStack {
            Label("Tasks", systemImage: "checklist")
            Spacer()
            if late > 0 {
                Text("\(late) late").font(.caption).foregroundStyle(.red).monospacedDigit()
            }
            if open > 0 {
                Text("\(open)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .help(taskScope == .important ? "Tasks still to do in your VIP and starred notes" : "Tasks still to do in all your notes")
    }

    private func row(_ title: String, _ symbol: String, _ count: Int) -> some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            if count > 0 {
                Text("\(count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private func groupRow(_ group: TopicGroup, count: Int) -> some View {
        HStack(spacing: 4) {
            Button {
                if collapsed.contains(group.id) { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
            } label: {
                Image(systemName: collapsed.contains(group.id) ? "chevron.right" : "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
            }
            .buttonStyle(.plain)
            Label(group.name, systemImage: "tray.2")
                .fontWeight(.medium)
            Spacer()
            if count > 0 {
                Text("\(count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .contextMenu {
            Button("New Topic in “\(group.name)”…") { prompt = .newTopic(groupID: group.id) }
            Button("Rename…") { prompt = .renameGroup(group) }
            Divider()
            Button("Delete Group…", role: .destructive) { actions.deleteGroup(group) }
        }
    }

    /// A file outside the notes: open now, or opened lately. Clicking shows it in the panel.
    private func fileRow(_ path: String) -> some View {
        let url = URL(fileURLWithPath: path)
        let isOpen = state.openFiles.contains(path)
        let isShowing = state.activeFile == path
        let unsaved = state.unsavedFiles.contains(path)
        let exists = FileManager.default.fileExists(atPath: path)
        return Button {
            if exists {
                actions.openFile(url)
            } else {
                state.forgetFile(path)
                actions.inform("“\(url.lastPathComponent)” can’t be found", "It may have been moved, renamed or deleted, so it was taken off the list.\n\n\(path)")
            }
        } label: {
            HStack(spacing: 6) {
                Label(url.lastPathComponent, systemImage: Languages.isMarkdown(fileNamed: url.lastPathComponent) ? "doc.richtext" : "doc.text")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(exists ? Color.primary : Color.secondary)
                Spacer(minLength: 4)
                if isOpen {
                    Circle().fill(unsaved ? Color.orange : Color.accentColor).frame(width: 7, height: 7)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isShowing ? Color.primary.opacity(0.12) : Color.clear)
                .padding(.horizontal, 10)
        )
        .help((unsaved ? "Changes not saved — " : isOpen ? "Open now — " : "") + (path as NSString).abbreviatingWithTildeInPath)
        .contextMenu {
            Button("Open") { actions.openFile(url) }
            if isOpen {
                if unsaved { Button("Save") { actions.documents?.save(path) } }
                Button("Close") { actions.documents?.close(path) }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Start a Note About It") { actions.add([.file(url)], to: nil) }
            Divider()
            Button("Remove from This List") { state.forgetFile(path) }
        }
    }

    private func topicRow(_ topic: Topic, count: Int, indented: Bool) -> some View {
        HStack {
            Label { Text(topic.name) } icon: {
                Image(systemName: topic.color == nil ? "tag" : "tag.fill")
                    .foregroundStyle(topic.color?.color ?? Color.accentColor)
            }
            Spacer()
            if count > 0 {
                Text("\(count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.leading, indented ? 16 : 0)
        .contextMenu {
            Button("Rename…") { prompt = .renameTopic(topic) }
            Button("Turn into a Group") {
                if state.filter == .topic(topic.id) { state.filter = .all }
                if let group = store.convertTopicToGroup(topic.id) { state.filter = .group(group) }
            }
            Menu("Colour") {
                ForEach(NoteColor.allCases) { color in
                    Button {
                        store.setTopicColor(topic.id, color)
                    } label: {
                        Label { Text(color.label) } icon: { Image(nsImage: color.dot) }
                    }
                }
                Divider()
                Button("No Colour") { store.setTopicColor(topic.id, nil) }
            }
            Menu("Move to Group") {
                Button("No Group") { store.moveTopic(topic.id, toGroup: nil) }
                Divider()
                ForEach(store.sortedGroups) { group in
                    Button(group.name) { store.moveTopic(topic.id, toGroup: group.id) }
                }
            }
            Divider()
            Button("Delete Topic…", role: .destructive) { actions.deleteTopic(topic) }
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Menu {
                // Groups and topics are made on their own; a topic goes inside a group only when asked.
                Button("New Group…") { prompt = .newGroup }
                Button("New Topic…") { prompt = .newTopic(groupID: nil) }
                if case .group(let id) = state.filter, let group = store.library.groups.first(where: { $0.id == id }) {
                    Button("New Topic inside “\(group.name)”…") { prompt = .newTopic(groupID: id) }
                }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add a group or a topic")
            .popover(item: $prompt, arrowEdge: .top) { prompt in
                NamePromptView(title: prompt.title, initial: prompt.initialText) { name in
                    apply(prompt, name)
                }
            }

            Button {
                actions.openFileInReader()
            } label: {
                Image(systemName: "doc.text.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("Open a file: Markdown, code and text open in the reader (⌘O)")

            Spacer()

            Menu {
                Button("Open File…") { actions.openFileInReader() }
                Divider()
                if state.panelHasOwnPlace {
                    // Dragging the panel by its top bar puts it somewhere of your own.
                    Button("Open Under the Menu Bar Icon Again") { actions.panelController?.forgetPlace() }
                    Divider()
                }
                AgentMenu()
                Menu("Encrypted Notes") {
                    if store.isUnlocked {
                        Button("Lock Now") { store.lock() }
                    } else if store.hasVault {
                        Button("Unlock…") { actions.unlockWithPrompt() }
                    } else {
                        Button("Set a Password…") { actions.ensureUnlocked() }
                    }
                    if store.hasVault {
                        Button("Change Password…") { actions.changePassword() }
                        Divider()
                        // On: a locked note shows its title, which is then stored without encryption.
                        Toggle("Show Titles of Locked Notes", isOn: Binding(
                            get: { store.library.settings.showsLockedTitles },
                            set: { store.setShowsLockedTitles($0) }
                        ))
                    }
                }
                Menu("Export All Notes") {
                    ForEach(ExportFormat.allCases) { format in
                        Button(format.label) { actions.exportAll(format) }
                    }
                }
                Button("Import from Mini Note…") { actions.importFromMiniNote() }
                Divider()
                Menu("When a Note Disappears") {
                    Picker("When a Note Disappears", selection: Binding(
                        get: { store.library.settings.expiredAction },
                        set: { store.setExpiredAction($0) }
                    )) {
                        Text("Move to Trash (kept 30 days)").tag(ExpiredAction.trash)
                        Text("Delete Immediately").tag(ExpiredAction.delete)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Toggle("Show Previews of Websites", isOn: $websitePreviews)
                Toggle("Open at Login", isOn: Binding(
                    get: { actions.launchesAtLogin },
                    set: { actions.setLaunchAtLogin($0) }
                ))
                Button("Show Notes File in Finder") { actions.openDataFolder() }
                Button("MyNotes Help") { actions.showHelp() }
                Divider()
                Button("Empty Trash…") { actions.emptyTrash() }
                Button("Quit MyNotes") { actions.quit() }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Export, import and settings")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .windowDragArea()
    }

    private func apply(_ prompt: NamePrompt, _ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        switch prompt {
        case .newTopic(let groupID):
            let id = store.addTopic(name: name, groupID: groupID)
            if let groupID { collapsed.remove(groupID) }
            state.filter = .topic(id)
            state.selection = []
        case .newGroup:
            state.filter = .group(store.addGroup(name: name))
            state.selection = []
        case .renameTopic(let topic):
            store.renameTopic(topic.id, to: name)
        case .renameGroup(let group):
            store.renameGroup(group.id, to: name)
        }
    }
}

/// A small popover that asks for a name.
struct NamePromptView: View {
    let title: String
    let initial: String
    let onCommit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            TextField("Name", text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 230)
                .focused($focused)
                .onSubmit(commit)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .onAppear {
            text = initial
            DispatchQueue.main.async { focused = true }
        }
    }

    private func commit() {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        onCommit(text)
        dismiss()
    }
}

/// Gear menu: letting AI agents on this Mac search and read the notes, and how to connect each one.
struct AgentMenu: View {
    @EnvironmentObject var agents: AgentHost
    @EnvironmentObject var state: AppState
    @EnvironmentObject var actions: AppActions

    var body: some View {
        Menu("AI Agents on This Mac") {
            Toggle("Let AI Agents Read My Notes", isOn: Binding(get: { agents.isOn }, set: { agents.setOn($0) }))
            if agents.isOn {
                Toggle("Let AI Agents Add Notes and Edit Tasks", isOn: Binding(get: { agents.canWrite }, set: { agents.setCanWrite($0) }))
                Divider()
                Button("Copy Setup for Claude Code") {
                    agents.copy(agents.claudeCodeSetup)
                    state.notice = "Copied a command for Claude Code. Paste it into Terminal and run it once; Claude Code can then search and read your notes."
                }
                Button("Copy Setup for Claude Desktop") {
                    agents.copy(agents.claudeDesktopSetup)
                    state.notice = "Copied an entry for Claude Desktop. In Claude Desktop open Settings → Developer → Edit Config, paste it inside \"mcpServers\", save, and restart Claude."
                }
                Button("Copy Setup for CortexOS") {
                    agents.copy(agents.cortexSetup)
                    state.notice = "Copied the MCP server entry for CortexOS (address \(agents.address)). Add it with /mcp add or under mcp_servers.servers in the company's config.json, and save the access key (Copy Access Key) as the secret MYNOTES_ACCESS_KEY. If CortexOS runs in Docker, use host.docker.internal instead of 127.0.0.1."
                }
                Button("Copy Access Key") {
                    if let key = agents.access?.token { agents.copy(key) }
                    state.notice = "Copied the access key that agents connecting to \(agents.address) must send. Keep it private."
                }
                Button("Make a New Access Key") {
                    agents.newKey()
                    state.notice = "Made a new access key. Agents that connect by address need the new key; the old one no longer works."
                }
            }
            if let problem = agents.problem {
                Divider()
                Text(problem)
            }
            Divider()
            Button("How to Connect Agents…") {
                actions.showHelp(at: "AI agents on this Mac")
            }
            Divider()
            Text(agents.canWrite
                 ? "Agents can read, add notes and text, and add and change tasks. Encrypted notes and the Trash are never shared."
                 : "Agents only read. Encrypted notes and the Trash are never shared.")
            Text("Only agents on this Mac, and only while MyNotes is open.")
        }
    }
}
