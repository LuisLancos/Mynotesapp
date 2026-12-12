import MyNotesCore
import SwiftUI
import UniformTypeIdentifiers

/// One note: its text, its references with your comments on each, and its settings.
struct EditorView: View {
    let noteID: UUID
    @EnvironmentObject var store: NotesStore
    @EnvironmentObject var state: AppState
    @EnvironmentObject var actions: AppActions

    @State private var showLinkPopover = false
    @State private var linkInput = ""
    @State private var linkInvalid = false
    @State private var showDatePopover = false
    @State private var customDate = Date()
    @State private var showTopics = false
    @State private var format: FormatCommand?
    @State private var formatToken = 0

    var body: some View {
        if let note = store.note(noteID) {
            if note.isConcealed {
                LockedNoteView(note: note)
            } else {
                editor(note)
            }
        } else {
            EmptyDetailView()
        }
    }

    private func editor(_ note: Note) -> some View {
        VStack(spacing: 0) {
            if note.isTrashed {
                trashBanner
            } else {
                toolbar(note)
                Divider()
                formatBar
            }
            Divider()
            if state.showFormatted {
                MarkdownWebView(
                    title: note.title,
                    html: Self.formattedBody(note.text),
                    baseURL: FileManager.default.homeDirectoryForCurrentUser,
                    openLink: { NSWorkspace.shared.open($0) }
                )
                .frame(minHeight: 110, maxHeight: .infinity)
            } else {
                NoteTextView(
                    text: Binding(
                        get: { store.note(noteID)?.text ?? "" },
                        set: { store.setText(noteID, $0) }
                    ),
                    isEditable: !note.isTrashed,
                    focusToken: state.focusEditorToken,
                    focusOnAppear: state.pendingFocusNote == noteID,
                    format: format,
                    formatToken: formatToken,
                    onIncoming: { actions.add($0, to: noteID) }
                )
                .overlay(alignment: .topLeading) {
                    if note.text.isEmpty {
                        Text("Start typing — the first line becomes the title")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 19)
                            .padding(.top, 12)
                            .allowsHitTesting(false)
                    }
                }
                .frame(minHeight: 110, maxHeight: .infinity)
            }

            if note.references.count > 2 {
                PaneDivider(size: $state.referencesHeight, range: AppState.referencesRange, vertical: false, grows: false)
            } else {
                Divider()
            }
            references(note)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            footer(note)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear {
            if state.pendingFocusNote == noteID {
                DispatchQueue.main.async { state.pendingFocusNote = nil }
            }
        }
    }

    /// The note as a page to read: Markdown rendered, JSON laid out with indentation.
    static func formattedBody(_ text: String) -> String {
        if let json = TextFormats.prettyJSON(text) {
            return "<pre><code>" + MarkdownRenderer.escape(json) + "</code></pre>"
        }
        // The first line is the note's title, so it is shown as one.
        var lines = text.components(separatedBy: "\n")
        if let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           !lines[first].hasPrefix("#"), !lines[first].hasPrefix("```"), !lines[first].hasPrefix("---") {
            lines[first] = "# " + lines[first]
        }
        return MarkdownRenderer.html(from: lines.joined(separator: "\n"))
    }

    // MARK: Formatting

    private func formatButton(_ command: FormatCommand, _ symbol: String, _ help: String) -> some View {
        Button {
            format = command
            formatToken += 1
        } label: {
            Image(systemName: symbol).frame(width: 18)
        }
        .help(help)
        .disabled(state.showFormatted)
    }

    private var formatBar: some View {
        HStack(spacing: 6) {
            formatButton(.bold, "bold", "Bold")
            formatButton(.italic, "italic", "Italic")
            formatButton(.strike, "strikethrough", "Strike through")
            formatButton(.heading, "number", "Heading — press again for a smaller one")
            formatButton(.bullet, "list.bullet", "Bulleted list")
            formatButton(.checkbox, "checklist", "Checklist")
            formatButton(.code, "chevron.left.forwardslash.chevron.right", "Code")
            formatButton(.quote, "text.quote", "Quote")
            Spacer()
            Picker("View", selection: $state.showFormatted) {
                Text("Edit").tag(false)
                Text("Formatted").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Edit the text as written, or read it formatted")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: Toolbar

    private func toolbar(_ note: Note) -> some View {
        let ids: Set<UUID> = [noteID]
        let items = NoteMenuItems(ids: ids, store: store, actions: actions)
        let now = store.now()

        return HStack(spacing: 10) {
            Button {
                store.setStarred(ids, !note.starred)
            } label: {
                Image(systemName: note.starred ? "star.fill" : "star")
                    .foregroundStyle(note.starred ? Color.yellow : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(note.starred ? "Remove star" : "Star this note")

            Button {
                store.setVIP(ids, !note.vip)
            } label: {
                Image(systemName: note.vip ? "crown.fill" : "crown")
                    .foregroundStyle(note.vip ? Color.orange : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(note.vip ? "VIP: always at the top of the list. Click to remove." : "Make this a VIP note, kept at the top of the list")

            Button {
                showTopics = true
            } label: {
                Label(Self.filedUnder(note, in: store), systemImage: "tag")
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 220, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.borderless)
            .help("Choose topics and groups for this note — as many as you like")
            .popover(isPresented: $showTopics, arrowEdge: .bottom) {
                TopicPicker(ids: ids, store: store, actions: actions)
            }

            Menu {
                ForEach(ExpiryPreset.allCases) { preset in
                    Button("In \(preset.label)") { actions.setExpiry(ids, preset: preset) }
                }
                Button("On a Date…") {
                    customDate = note.expiresAt ?? ExpiryPreset.month.date(from: now, calendar: store.calendar)
                    showDatePopover = true
                }
                if note.expiresAt != nil {
                    Divider()
                    Button("Never — Keep This Note") { store.setExpiry(ids, nil) }
                }
            } label: {
                if let expires = note.expiresAt {
                    Label("Disappears in \(ExpiryText.remaining(until: expires, now: now))", systemImage: "hourglass")
                } else {
                    Label("Keep", systemImage: "hourglass")
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .foregroundStyle(note.expiresAt == nil ? Color.primary : Color.orange)
            .help(note.expiresAt.map { "This note disappears on \($0.formatted(date: .abbreviated, time: .shortened))" }
                ?? "Make this note disappear after a while")
            .popover(isPresented: $showDatePopover, arrowEdge: .bottom) {
                VStack(spacing: 10) {
                    Text("Disappear on").font(.headline)
                    DatePicker("", selection: $customDate, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.graphical)
                        .labelsHidden()
                    HStack {
                        Spacer()
                        Button("Cancel") { showDatePopover = false }
                        Button("Set") {
                            store.setExpiry(ids, customDate)
                            showDatePopover = false
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(14)
            }

            Spacer()

            Menu {
                items.colorItems
            } label: {
                if let color = note.color {
                    Image(nsImage: color.dot)
                } else {
                    Image(systemName: "circle.dashed")
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(note.color.map { "Colour: \($0.label)" } ?? "Give this note a colour")

            if note.isEncrypted {
                Menu {
                    Button("Lock All Encrypted Notes Now") { store.lock() }
                    Button("Remove Encryption…") { actions.removeEncryption(ids) }
                } label: {
                    Image(systemName: "lock.fill")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("This note is encrypted")
            } else {
                Button {
                    actions.encrypt(ids)
                } label: {
                    Image(systemName: "lock.open")
                }
                .buttonStyle(.borderless)
                .help("Encrypt this note with your notes password")
            }

            Menu {
                items.exportItems
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Save this note as a file, or export it")

            Button {
                actions.trash(ids)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete this note (it waits in the Trash)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    /// The names of the note's topics and groups, for the toolbar.
    static func filedUnder(_ note: Note, in store: NotesStore) -> String {
        let topics = note.topicIDs.compactMap { store.topic($0)?.name }
        let groups = note.groupIDs.compactMap { id in store.library.groups.first { $0.id == id }?.name }
        let names = (topics + groups).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return names.isEmpty ? "No Topic" : names.joined(separator: ", ")
    }

    private var trashBanner: some View {
        HStack(spacing: 10) {
            Label("This note is in the Trash", systemImage: "trash")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Restore") { actions.restore([noteID]) }
            Button("Delete Forever…", role: .destructive) { actions.deleteForever([noteID]) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: References

    private func references(_ note: Note) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Label("References", systemImage: "paperclip")
                    .font(.subheadline.weight(.semibold))
                if !note.references.isEmpty {
                    Text("\(note.references.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !note.isTrashed {
                    Button {
                        linkInput = ""
                        linkInvalid = false
                        showLinkPopover = true
                    } label: {
                        Label("Website", systemImage: "globe")
                    }
                    .help("Add a web page to comment on")
                    .popover(isPresented: $showLinkPopover, arrowEdge: .top) { linkPopover }

                    Button {
                        actions.addBrowserTab(to: noteID)
                    } label: {
                        Label("Browser Tab", systemImage: "macwindow.badge.plus")
                    }
                    .help("Add the page that is open in your browser")

                    Button {
                        actions.pickFilesToAdd(to: noteID)
                    } label: {
                        Label("File or Folder", systemImage: "doc.badge.plus")
                    }
                    .help("Add a document, picture, video or folder from this Mac")
                }
            }
            .buttonStyle(.borderless)
            .controlSize(.small)

            if note.references.isEmpty {
                Text("Paste a link, file or picture with ⌘V, or drop one anywhere on this note. Each gets its own box for your comments, and you can add as many as you like.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let cards = VStack(spacing: 6) {
                    ForEach(note.references) { reference in
                        ReferenceCard(noteID: noteID, reference: reference, readOnly: note.isTrashed)
                            .id(reference.id)
                    }
                }
                // Short lists sit at their natural height; long ones scroll, and the bar above them resizes the area.
                if note.references.count <= 2 {
                    cards
                } else {
                    ScrollViewReader { proxy in
                        ScrollView { cards }
                            .frame(height: state.referencesHeight)
                            .onChange(of: state.focusReferenceID) { _, id in
                                if let id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
                            }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var linkPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a Website").font(.headline)
            TextField("https://example.com/page", text: $linkInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
                .onSubmit(addLink)
            if linkInvalid {
                Text("That doesn’t look like a web address.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Button("Paste") {
                    linkInput = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                }
                Spacer()
                Button("Cancel") { showLinkPopover = false }
                Button("Add", action: addLink)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
    }

    private func addLink() {
        if actions.addWebReference(to: noteID, input: linkInput) {
            showLinkPopover = false
        } else {
            linkInvalid = true
        }
    }

    // MARK: Footer

    private func footer(_ note: Note) -> some View {
        HStack(spacing: 6) {
            Text("Created \(note.createdAt.formatted(date: .abbreviated, time: .shortened))")
            Text("·")
            Text("Edited \(note.updatedAt.formatted(date: .abbreviated, time: .shortened))")
            Spacer()
            let words = note.text.split(whereSeparator: { $0.isWhitespace }).count
            Text("\(words) word\(words == 1 ? "" : "s")")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// A website, document or folder attached to a note, with room for your comments about it.
struct ReferenceCard: View {
    let noteID: UUID
    let reference: Reference
    let readOnly: Bool
    @EnvironmentObject var store: NotesStore
    @EnvironmentObject var state: AppState
    @EnvironmentObject var actions: AppActions
    @FocusState private var commentFocused: Bool

    /// Takes the keyboard when this reference has just been pasted or dropped.
    private func takeFocusIfAsked() {
        guard state.focusReferenceID == reference.id, !readOnly else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            commentFocused = true
            if state.focusReferenceID == reference.id { state.focusReferenceID = nil }
        }
    }

    private func binding(_ keyPath: WritableKeyPath<Reference, String>) -> Binding<String> {
        Binding(
            get: { reference[keyPath: keyPath] },
            set: { value in store.updateReference(noteID: noteID, refID: reference.id) { $0[keyPath: keyPath] = value } }
        )
    }

    var body: some View {
        let resolved = ReferenceFactory.resolve(reference)
        let fileURL = reference.kind == .file ? resolved.url : nil
        // Any text file opens in MyNotes itself; only pictures, videos and the like go to another app.
        let readable = resolved.exists && (fileURL.map(AppActions.opensInReader) ?? false)

        HStack(alignment: .top, spacing: 9) {
            if resolved.exists, reference.kind == .file, let url = resolved.url, FileThumbnail.isVisual(url) {
                Button {
                    actions.open(reference)
                } label: {
                    FileThumbnail(url: url).frame(width: 96, height: 72)
                }
                .buttonStyle(.plain)
                .help("Open")
            } else {
                Image(systemName: symbol(missing: !resolved.exists))
                    .font(.title3)
                    .foregroundStyle(resolved.exists ? Color.accentColor : Color.red)
                    .frame(width: 24)
                    .padding(.top, 2)
            }

            VStack(alignment: .leading, spacing: 3) {
                TextField("Title", text: binding(\.title))
                    .textFieldStyle(.plain)
                    .font(.callout.weight(.semibold))
                    .disabled(readOnly)

                Button {
                    actions.open(reference, inReader: readable)
                } label: {
                    Text(resolved.exists ? (reference.kind == .web ? reference.location : (resolved.url?.path ?? reference.location)) : "Not found: \(reference.location)")
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.link)
                .help(readable ? "Open in MyNotes to read and edit" : "Open")

                TextField("Your comments about this…", text: binding(\.comment), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .lineLimit(1...8)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(
                        commentFocused ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: commentFocused ? 2 : 1))
                    .disabled(readOnly)
                    .focused($commentFocused)
                    // Return goes back to the note, ready for the next thing to paste.
                    .onSubmit { state.focusEditorToken += 1 }
            }

            VStack(spacing: 6) {
                if readable {
                    Button {
                        actions.open(reference, inReader: true)
                    } label: {
                        Image(systemName: "doc.text.magnifyingglass")
                    }
                    .help("Open in MyNotes to read and edit")
                }
                Button {
                    actions.open(reference)
                } label: {
                    Image(systemName: "arrow.up.forward.square")
                }
                .help(reference.kind == .web ? "Open in your browser" : "Open with its usual app")
                if reference.kind != .web {
                    Button {
                        actions.reveal(reference)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .help("Show in Finder")
                }
                if !readOnly {
                    Button {
                        store.removeReference(noteID: noteID, refID: reference.id)
                    } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .help("Remove this reference (the file or page itself is not touched)")
                }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .onAppear(perform: takeFocusIfAsked)
        .onChange(of: state.focusReferenceID) { _, _ in takeFocusIfAsked() }
    }

    private func symbol(missing: Bool) -> String {
        if missing { return "exclamationmark.triangle" }
        switch reference.kind {
        case .web: return "globe"
        case .file: return "doc.text"
        case .folder: return "folder.fill"
        }
    }
}

/// Shown in place of an encrypted note until the password has been entered.
struct LockedNoteView: View {
    let note: Note
    @EnvironmentObject var store: NotesStore
    @EnvironmentObject var actions: AppActions
    @State private var password = ""
    @State private var wrong = false

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.fill")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text("This note is encrypted")
                .font(.title3)
            Text("Enter your notes password to read it. All your encrypted notes unlock together.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            HStack(spacing: 8) {
                SecureField("Password", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .onSubmit(unlock)
                Button("Unlock", action: unlock)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
            }
            if wrong {
                Text("That password isn’t right.")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            Text("Created \(note.createdAt.formatted(date: .abbreviated, time: .shortened)) · edited \(note.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
            if note.isTrashed {
                HStack(spacing: 10) {
                    Button("Restore") { actions.restore([note.id]) }
                    Button("Delete Forever…", role: .destructive) { actions.deleteForever([note.id]) }
                }
            } else {
                Button("Move to Trash", role: .destructive) { actions.trash([note.id]) }
                    .buttonStyle(.link)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        wrong = !store.unlock(password: password)
        password = ""
    }
}
