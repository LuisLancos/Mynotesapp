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
    @State private var incoming: [IncomingItem] = []
    @State private var incomingToken = 0

    var body: some View {
        if let note = store.note(noteID) {
            if note.isConcealed {
                // A locked note can still be starred, filed under topics and groups, coloured and deleted.
                VStack(spacing: 0) {
                    if !note.isTrashed {
                        toolbar(note)
                        Divider()
                    }
                    LockedNoteView(note: note)
                }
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
                formatBar(note)
            }
            Divider()
            if state.showFormatted {
                MarkdownWebView(
                    title: note.title,
                    html: Self.formattedBody(note),
                    baseURL: FileManager.default.homeDirectoryForCurrentUser,
                    openLink: { NSWorkspace.shared.open($0) }
                )
                .frame(minHeight: 110, maxHeight: .infinity)
            } else {
                NoteTextView(
                    // The text with a mark for each reference; the editor shows a card at each mark.
                    text: Binding(
                        get: { store.note(noteID)?.placedText ?? "" },
                        set: { store.setBody(noteID, $0) }
                    ),
                    isEditable: !note.isTrashed,
                    focusToken: state.focusEditorToken,
                    focusOnAppear: state.pendingFocusNote == noteID,
                    format: format,
                    formatToken: formatToken,
                    references: Set(note.references.map(\.id)),
                    makeCard: { [store, state, actions] refID, hooks in
                        AnyView(
                            InlineReferenceCard(noteID: noteID, refID: refID, hooks: hooks)
                                .environmentObject(store)
                                .environmentObject(state)
                                .environmentObject(actions)
                        )
                    },
                    describeReference: { [store] refID in
                        store.note(noteID)?.references.first { $0.id == refID }.map { "\($0.title) — \($0.location)" }
                    },
                    onIncoming: { actions.addReferences($0, to: noteID) },
                    incoming: incoming,
                    incomingToken: incomingToken,
                    revealLine: state.revealLine?.note == noteID ? state.revealLine?.line : nil,
                    onRevealed: { state.revealLine = nil },
                    highlight: searchQuery.highlightWords,
                    highlightReference: Self.cardMatching(searchQuery.cardWords, in: note)
                )
                .overlay(alignment: .topLeading) {
                    if note.text.isEmpty, note.references.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Start typing — the first line becomes the title")
                                .font(.system(size: 18, weight: .semibold))
                            Text("Paste or drop a link, a file, a folder or a picture anywhere in the text. Each one sits where you put it, with room for your comments.")
                                .font(.callout)
                        }
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 19)
                        .padding(.trailing, 19)
                        .padding(.top, 12)
                        .allowsHitTesting(false)
                    }
                }
                .frame(minHeight: 110, maxHeight: .infinity)
            }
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
    static func formattedBody(_ note: Note) -> String {
        // References are written where they sit: a link, the picture itself for a picture, then your comments.
        var placed = note
        placed.text = note.placedText
        let text = Exporter.body(of: placed, pictures: true)
        if note.references.isEmpty, let json = TextFormats.prettyJSON(text) {
            return "<pre><code>" + MarkdownRenderer.escape(json) + "</code></pre>"
        }
        // The first line is the note's title, so it is shown as one.
        var lines = text.components(separatedBy: "\n")
        if let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           !lines[first].hasPrefix("#"), !lines[first].hasPrefix("```"), !lines[first].hasPrefix("---") {
            lines[first] = "# " + lines[first]
        }
        let html = MarkdownRenderer.html(from: lines.joined(separator: "\n"))
        return FileDocument.embedLocalImages(in: html, relativeTo: FileManager.default.homeDirectoryForCurrentUser)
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

    /// Sends things to the editor to be added at the cursor.
    private func addAtCursor(_ items: [IncomingItem]) {
        guard !items.isEmpty else { return }
        if state.showFormatted {
            actions.add(items, to: noteID)
        } else {
            incoming = items
            incomingToken += 1
        }
    }

    private func formatBar(_ note: Note) -> some View {
        HStack(spacing: 6) {
            formatButton(.bold, "bold", "Bold")
            formatButton(.italic, "italic", "Italic")
            formatButton(.strike, "strikethrough", "Strike through")
            formatButton(.heading, "number", "Heading — press again for a smaller one")
            formatButton(.bullet, "list.bullet", "Bulleted list")
            formatButton(.checkbox, "checklist", "Checklist")
            formatButton(.code, "chevron.left.forwardslash.chevron.right", "Code")
            formatButton(.quote, "text.quote", "Quote")
            formatButton(.table, "tablecells", "Table — Tab moves to the next cell, Return adds a row, right-click for rows and columns")
            Divider().frame(height: 14)
            Menu {
                Button("Website…") {
                    linkInput = ""
                    linkInvalid = false
                    showLinkPopover = true
                }
                Button("Page Open in Your Browser") { actions.addBrowserTab(to: noteID) }
                Button("Email Selected in Mail") { actions.readSelectedEmails { addAtCursor($0) } }
                Button("File, Folder or Picture…") { addAtCursor(actions.pickFiles()) }
            } label: {
                Label("Add", systemImage: "paperclip")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Add a website, an email, a file, folder or picture where the cursor is. You can also paste or drop one into the text.")
            .popover(isPresented: $showLinkPopover, arrowEdge: .bottom) { linkPopover }
            Spacer()
            // The switch takes effect just after the click, not while SwiftUI is still drawing it: swapping the
            // reading page and the editor in the middle of that left the editor unable to take clicks.
            Picker("View", selection: Binding(
                get: { state.showFormatted },
                set: { value in DispatchQueue.main.async { state.showFormatted = value } }
            )) {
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
        .windowDragArea()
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
                            actions.setExpiry(ids, customDate)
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
                    if note.isConcealed {
                        Button("Unlock…") { actions.unlockWithPrompt() }
                    } else {
                        Button("Lock All Encrypted Notes Now") { store.lock() }
                    }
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

            // A locked note has nothing readable to export.
            if !note.isConcealed {
                Menu {
                    items.exportItems
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Save this note as a file, or export it")
            }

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
        .windowDragArea()
    }

    private var searchQuery: SearchQuery {
        SearchQuery.parse(state.search, now: store.now(), calendar: store.calendar)
    }

    /// The first card that has one of the searched words in its title, comment or address.
    static func cardMatching(_ words: [String], in note: Note) -> UUID? {
        guard !words.isEmpty else { return nil }
        return note.references.first { card in
            words.contains { SearchText.contains("\(card.title)\n\(card.comment)\n\(card.location)", $0) }
        }?.id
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
        .windowDragArea()
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: References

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
        if ReferenceFactory.webURL(from: linkInput) != nil {
            showLinkPopover = false
            addAtCursor([.web(linkInput, title: nil)])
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
            let progress = store.taskProgress(of: note)
            if !progress.isEmpty {
                ProgressView(value: Double(progress.done), total: Double(progress.total))
                    .frame(width: 60)
                    .tint(progress.open == 0 ? .green : .accentColor)
                Text("\(progress.done) of \(progress.total) tasks done" + (progress.overdue > 0 ? ", \(progress.overdue) late" : ""))
                    .foregroundStyle(progress.overdue > 0 ? Color.red : Color.secondary)
                Text("·")
            }
            if !note.references.isEmpty {
                Text("\(note.references.count) reference\(note.references.count == 1 ? "" : "s")")
                Text("·")
            }
            let words = note.plainText.split(whereSeparator: { $0.isWhitespace }).count
            Text("\(words) word\(words == 1 ? "" : "s")")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .windowDragArea()
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// A reference as it shows inside a note's text. It follows the note, so the card stays current
/// while its title or comments are edited.
struct InlineReferenceCard: View {
    let noteID: UUID
    let refID: UUID
    let hooks: CardHooks
    @EnvironmentObject var store: NotesStore

    var body: some View {
        if let note = store.note(noteID), let reference = note.references.first(where: { $0.id == refID }) {
            // An encrypted note's links are not looked up, so nothing about them is left on disk unencrypted.
            ReferenceCard(noteID: noteID, reference: reference, readOnly: note.isTrashed, hooks: hooks, showsPreview: !note.isEncrypted)
                .coordinateSpace(name: CardHooks.space)
        } else {
            Color.clear.frame(height: 1)
        }
    }
}

/// A picture file shown at a good size inside a note.
struct NotePicture: View {
    let url: URL
    @State private var image: NSImage?

    private static var sizes: [String: CGSize] = [:]

    /// The size to show a picture at, worked out from the file's header so the card's height is known at once.
    static func size(of url: URL, maxWidth: CGFloat = 440, maxHeight: CGFloat = 300) -> CGSize? {
        guard FileThumbnail.isPicture(url) else { return nil }
        if let known = sizes[url.path] { return known }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = (properties[kCGImagePropertyPixelWidth] as? NSNumber).map({ CGFloat(truncating: $0) }),
              var height = (properties[kCGImagePropertyPixelHeight] as? NSNumber).map({ CGFloat(truncating: $0) }),
              width > 0, height > 0
        else { return nil }
        // Photos taken sideways say so; their width and height are the other way round.
        if let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue, orientation >= 5 {
            swap(&width, &height)
        }
        // Screenshots have two pixels to the point, so they are shown at half their pixel size at most.
        let scale = min(1, maxWidth / (width / 2), maxHeight / (height / 2))
        let size = CGSize(width: max(40, (width / 2 * scale).rounded()), height: max(30, (height / 2 * scale).rounded()))
        sizes[url.path] = size
        return size
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .quaternaryLabelColor))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .task(id: url) {
            let url = url
            image = await Task.detached(priority: .userInitiated) { () -> NSImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1_400,
                ]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
                return NSImage(cgImage: cg, size: .zero)
            }.value
        }
    }
}

/// The comments box on a card. Return starts a new line, and the box grows as you write.
struct CommentEditor: View {
    /// The comments as the note holds them.
    let text: String
    let save: (String) -> Void
    let readOnly: Bool
    var focused: FocusState<Bool>.Binding
    let done: () -> Void
    var replacedFromOutside: () -> Void = {}
    /// What is being typed. It is the box's own, so typing is never interrupted by the note catching up.
    @State private var draft = ""

    var body: some View {
        TextEditor(text: $draft)
            .onAppear { draft = text }
            .onChange(of: draft) { _, new in
                if new != text { save(new) }
            }
            .onChange(of: text) { _, new in
                // Changed from somewhere else; while you are typing here, what you type wins.
                if !focused.wrappedValue, new != draft {
                    draft = new
                    replacedFromOutside()
                }
            }
            .font(.callout)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .scrollIndicators(.never)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 34, alignment: .top)
            .disabled(readOnly)
            .focused(focused)
            // ⌘Return goes back to the note, ready for the next thing to write or paste.
            .onKeyPress(keys: [.return], phases: .down) { press in
                guard press.modifiers.contains(.command) else { return .ignored }
                done()
                return .handled
            }
            .overlay(alignment: .topLeading) {
                if draft.isEmpty {
                    Text("Your comments — as many lines as you like")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 3)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(
                focused.wrappedValue ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: focused.wrappedValue ? 2 : 1))
    }
}

/// A website, document or folder attached to a note, with room for your comments about it.
struct ReferenceCard: View {
    let noteID: UUID
    let reference: Reference
    let readOnly: Bool
    /// What the card can ask of the note's text: to be moved or taken out. Without them the reference is removed directly.
    var hooks: CardHooks?
    /// Whether a web link may fetch a small picture of its page.
    var showsPreview = true
    @AppStorage("websitePreviews") private var websitePreviews = true
    @EnvironmentObject var store: NotesStore
    @EnvironmentObject var state: AppState
    @EnvironmentObject var actions: AppActions
    @FocusState private var commentFocused: Bool
    @State private var cardWidth: CGFloat = 0
    @State private var widthWhenResizeBegan: CGFloat?
    @State private var preview: NSImage?

    static let pictureWidths: ClosedRange<CGFloat> = 60...1_400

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

    /// The size a picture is shown at: the width you gave it, or a comfortable one, never wider than the card.
    private func shownSize(natural: CGSize) -> CGSize {
        var width = reference.displayWidth.map { CGFloat($0) } ?? natural.width
        if cardWidth > 60 { width = min(width, cardWidth - 16) }
        width = min(max(width, Self.pictureWidths.lowerBound), Self.pictureWidths.upperBound)
        return CGSize(width: width, height: (width * natural.height / natural.width).rounded())
    }

    private func picture(_ url: URL, natural: CGSize) -> some View {
        let size = shownSize(natural: natural)
        return Button {
            actions.open(reference)
        } label: {
            NotePicture(url: url).frame(width: size.width, height: size.height)
        }
        .buttonStyle(.plain)
        .help("Open")
        .overlay(alignment: .bottomTrailing) {
            if !readOnly {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.black.opacity(0.55)))
                    .padding(5)
                    .contentShape(Rectangle())
                    .help("Drag to make the picture larger or smaller. Double-click for its usual size.")
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let start = widthWhenResizeBegan ?? size.width
                                widthWhenResizeBegan = start
                                let limit = cardWidth > 60 ? cardWidth - 16 : Self.pictureWidths.upperBound
                                let width = min(max(start + drag.translation.width, Self.pictureWidths.lowerBound), limit)
                                store.updateReference(noteID: noteID, refID: reference.id, touch: false) { $0.displayWidth = Double(width.rounded()) }
                            }
                            .onEnded { _ in widthWhenResizeBegan = nil }
                    )
                    .onTapGesture(count: 2) {
                        store.updateReference(noteID: noteID, refID: reference.id, touch: false) { $0.displayWidth = nil }
                    }
            }
        }
    }

    var body: some View {
        let resolved = ReferenceFactory.resolve(reference)
        let fileURL = reference.kind == .file ? resolved.url : nil
        // Any text file opens in MyNotes itself; only pictures, videos and the like go to another app.
        let readable = resolved.exists && (fileURL.map(AppActions.opensInReader) ?? false)
        let natural = resolved.exists && reference.kind == .file ? resolved.url.flatMap { NotePicture.size(of: $0) } : nil

        VStack(alignment: .leading, spacing: 8) {
            if let url = resolved.url, let natural {
                // A picture is shown as itself, not as a small thumbnail.
                picture(url, natural: natural)
            }
            HStack(alignment: .top, spacing: 9) {
                if natural != nil {
                    Image(systemName: "photo")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 24)
                        .padding(.top, 2)
                } else if reference.kind == .web, let preview {
                    Button {
                        actions.open(reference)
                    } label: {
                        Image(nsImage: preview)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 120, height: 78, alignment: .top)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Open in your browser")
                } else if resolved.exists, reference.kind == .file, let url = resolved.url, FileThumbnail.isVisual(url) {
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
                        Text(reference.kind == .email ? "Open in Mail" : resolved.exists ? (reference.kind == .web ? reference.location : (resolved.url?.path ?? reference.location)) : "Not found: \(reference.location)")
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .buttonStyle(.link)
                    .help(readable ? "Open in MyNotes to read and edit" : reference.kind == .email ? "Open this email in Mail" : "Open")

                    CommentEditor(
                        text: reference.comment,
                        save: { value in store.updateReference(noteID: noteID, refID: reference.id) { $0.comment = value } },
                        readOnly: readOnly,
                        focused: $commentFocused,
                        done: { state.focusEditorToken += 1 },
                        replacedFromOutside: { hooks?.forgetUndo() }
                    )
                }

                VStack(spacing: 6) {
                    if let hooks, !readOnly {
                        Image(systemName: "line.3.horizontal")
                            .frame(width: 20, height: 16)
                            .contentShape(Rectangle())
                            .help("Drag up or down to move this to another line of the note")
                            .onHover { inside in
                                if inside { NSCursor.openHand.push() } else { NSCursor.pop() }
                            }
                            .gesture(
                                DragGesture(minimumDistance: 2, coordinateSpace: .named(CardHooks.space))
                                    .onChanged { hooks.dragChanged($0.location) }
                                    .onEnded { hooks.dragEnded($0.location) }
                            )
                    }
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
                    .help(reference.kind == .web ? "Open in your browser" : reference.kind == .email ? "Open in Mail" : "Open with its usual app")
                    if reference.kind == .file || reference.kind == .folder {
                        Button {
                            actions.reveal(reference)
                        } label: {
                            Image(systemName: "folder")
                        }
                        .help("Show in Finder")
                    }
                    if !readOnly {
                        Button {
                            if let hooks {
                                hooks.remove()
                            } else {
                                store.removeReference(noteID: noteID, refID: reference.id)
                            }
                        } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .help("Remove this reference (the file or page itself is not touched)")
                    }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { cardWidth = proxy.size.width }
                .onChange(of: proxy.size.width) { _, width in cardWidth = width }
        })
        .onAppear(perform: takeFocusIfAsked)
        .onChange(of: state.focusReferenceID) { _, _ in takeFocusIfAsked() }
        .task(id: "\(reference.location) \(websitePreviews)") {
            guard reference.kind == .web, showsPreview, websitePreviews else {
                preview = nil
                return
            }
            preview = LinkPreviews.shared.cached(for: reference.location)
            if preview == nil { preview = await LinkPreviews.shared.image(for: reference.location) }
        }
    }

    private func symbol(missing: Bool) -> String {
        if missing { return "exclamationmark.triangle" }
        switch reference.kind {
        case .web: return "globe"
        case .email: return "envelope"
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
            if let title = note.lockedTitle, !title.isEmpty {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .frame(maxWidth: 420)
                Text("This note is encrypted")
                    .foregroundStyle(.secondary)
            } else {
                Text("This note is encrypted")
                    .font(.title3)
            }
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
