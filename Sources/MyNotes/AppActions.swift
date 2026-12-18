import AppKit
import Combine
import MyNotesCore
import ServiceManagement
import UniformTypeIdentifiers

/// Everything the menus and buttons can do that reaches outside the notes themselves:
/// file pickers, exports, imports, confirmations and opening things.
final class AppActions: ObservableObject {
    let store: NotesStore
    let state: AppState
    weak var panelController: PanelController?
    weak var documents: OpenFiles?
    /// Sharing notes with AI agents on this Mac.
    lazy var agents = AgentHost(directory: AppDelegate.dataDirectory)

    private var leavingNote: AnyCancellable?

    init(store: NotesStore, state: AppState) {
        self.store = store
        self.state = state
        // Moving to another note, or to a file, locks the encrypted notes again.
        leavingNote = state.$selection.removeDuplicates().map { _ in () }
            .merge(with: state.$activeFile.removeDuplicates().map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.lockUnlessReading() }
    }

    // MARK: Alerts

    func inform(_ title: String, _ text: String = "") {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    func confirm(_ title: String, _ text: String, button: String, destructive: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.alertStyle = destructive ? .critical : .informational
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        if destructive { alert.buttons[0].hasDestructiveAction = true }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: Notes

    /// Creates a note and puts the cursor in it. Opens the panel if it is closed.
    @discardableResult
    func newNote(text: String = "", references: [Reference] = []) -> UUID {
        // A note made while looking at a topic or a group is filed there.
        var topicID: UUID?
        var groupID: UUID?
        switch state.filter {
        case .topic(let id): topicID = id
        case .group(let id): groupID = id
        case .all, .unfiled: break
        default: state.filter = .all
        }
        state.search = ""
        state.activeFile = nil
        let id = store.createNote(text: text, topicID: topicID, groupID: groupID)
        for reference in references { store.addReference(reference, to: id) }
        state.pendingFocusNote = id
        panelController?.show()
        // Select on the next pass, after the list has taken in the new note.
        DispatchQueue.main.async { [state] in
            state.selection = [id]
            state.focusEditorToken += 1
        }
        return id
    }

    func trash(_ ids: Set<UUID>) {
        guard unlocked(for: ids, to: "move an encrypted note to the Trash") else { return }
        store.trash(ids)
        state.selection.subtract(ids)
        lockUnlessReading()
    }

    func restore(_ ids: Set<UUID>) {
        store.restore(ids)
        state.selection.subtract(ids)
    }

    func deleteForever(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        guard unlocked(for: ids, to: "delete an encrypted note") else { return }
        defer { lockUnlessReading() }
        let what = ids.count == 1 ? "this note" : "these \(ids.count) notes"
        guard confirm("Delete \(what) forever?", "This cannot be undone.", button: "Delete", destructive: true) else { return }
        store.deletePermanently(ids)
        state.selection.subtract(ids)
    }

    func emptyTrash() {
        let count = store.counts().trash
        guard count > 0 else { return }
        guard unlocked(for: Set(store.notes(filter: .trash).map(\.id)), to: "delete the encrypted notes in the Trash") else { return }
        defer { lockUnlessReading() }
        guard confirm("Empty the Trash?", "\(count) note\(count == 1 ? "" : "s") will be deleted forever. This cannot be undone.", button: "Empty Trash", destructive: true) else { return }
        store.emptyTrash()
        state.selection = []
    }

    func setExpiry(_ ids: Set<UUID>, preset: ExpiryPreset) {
        setExpiry(ids, preset.date(from: store.now(), calendar: store.calendar))
    }

    func setExpiry(_ ids: Set<UUID>, _ date: Date) {
        guard unlocked(for: ids, to: "make an encrypted note disappear") else { return }
        store.setExpiry(ids, date)
        lockUnlessReading()
    }

    // MARK: Asking for text

    /// A small dialog with one or more text fields. Returns what was typed, or nil if cancelled.
    private func ask(_ title: String, _ text: String, fields: [String], secure: Bool, button: String) -> [String]? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 8
        var inputs: [NSTextField] = []
        for placeholder in fields {
            let field: NSTextField = secure ? NSSecureTextField() : NSTextField()
            field.placeholderString = placeholder
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 260).isActive = true
            stack.addArrangedSubview(field)
            inputs.append(field)
        }
        for (field, next) in zip(inputs, inputs.dropFirst()) { field.nextKeyView = next }
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: CGFloat(fields.count) * 30)
        alert.accessoryView = stack
        alert.window.initialFirstResponder = inputs.first
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return inputs.map(\.stringValue)
    }

    // MARK: Encrypted notes

    /// Makes encrypted notes readable, asking for the password (or for a new one the first time).
    @discardableResult
    func ensureUnlocked() -> Bool {
        if store.isUnlocked { return true }
        return store.hasVault ? unlockWithPrompt() : createPassword()
    }

    private func createPassword() -> Bool {
        var problem = ""
        while true {
            guard let typed = PasswordPrompt(
                title: "Set a Password for Encrypted Notes",
                text: "One password opens all your encrypted notes. It is not stored anywhere and cannot be recovered: if you forget it, those notes cannot be read again.",
                problem: problem, labels: ["Password", "Repeat password"], matching: [0, 1], button: "Set Password"
            ).run() else { return false }
            if typed[0].isEmpty {
                problem = "The password can’t be empty."
            } else if typed[0] != typed[1] {
                problem = "The two passwords didn’t match."
            } else {
                return store.createVault(password: typed[0])
            }
        }
    }

    @discardableResult
    func unlockWithPrompt(_ text: String = "Enter your notes password.") -> Bool {
        var problem = ""
        while true {
            guard let typed = PasswordPrompt(
                title: "Unlock Encrypted Notes", text: text,
                problem: problem, labels: ["Password"], button: "Unlock"
            ).run() else { return false }
            if store.unlock(password: typed[0]) { return true }
            problem = "That password isn’t right."
        }
    }

    func encrypt(_ ids: Set<UUID>) {
        guard ensureUnlocked() else { return }
        store.encrypt(ids)
        lockUnlessReading()
    }

    func removeEncryption(_ ids: Set<UUID>) {
        guard ensureUnlocked() else { return }
        let count = store.notes(withIDs: ids).filter(\.isEncrypted).count
        guard count > 0, confirm(
            count == 1 ? "Remove encryption from this note?" : "Remove encryption from \(count) notes?",
            "The text will be stored as ordinary readable text again.",
            button: "Remove Encryption"
        ) else { lockUnlessReading(); return }
        store.removeEncryption(ids)
        lockUnlessReading()
    }

    func changePassword() {
        var problem = ""
        while true {
            guard let typed = PasswordPrompt(
                title: "Change the Notes Password",
                text: "The new password replaces the old one for every encrypted note.",
                problem: problem, labels: ["Current password", "New password", "Repeat new password"], matching: [1, 2], button: "Change Password"
            ).run() else { return }
            if typed[1].isEmpty {
                problem = "The new password can’t be empty."
            } else if typed[1] != typed[2] {
                problem = "The two new passwords didn’t match."
            } else if store.changePassword(from: typed[0], to: typed[1]) {
                inform("The password was changed")
                return
            } else {
                problem = "The current password isn’t right."
            }
        }
    }

    /// Deleting a locked encrypted note needs the password first, so it cannot be thrown away by
    /// someone who cannot read it. False when the password was not given.
    private func unlocked(for ids: Set<UUID>, to purpose: String) -> Bool {
        guard store.hasLockedNotes(among: ids) else { return true }
        return unlockWithPrompt("Enter your notes password to \(purpose).")
    }

    /// Locks the encrypted notes unless one of them is the note on show.
    func lockUnlessReading() {
        guard store.isUnlocked else { return }
        let reading = state.activeFile == nil && store.notes(withIDs: state.selection).contains(where: \.isEncrypted)
        if !reading { store.lock() }
    }

    /// Encrypted notes lock as soon as the panel is closed: opening one again asks for the password.
    func panelDidClose() {
        if store.isUnlocked { store.lock() }
    }

    func panelDidOpen() {}

    // MARK: Topics

    /// The topic with this name, made now if there is none.
    func topicID(named name: String, groupID: UUID? = nil) -> UUID {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = store.library.topics.first(where: { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
            return existing.id
        }
        return store.addTopic(name: name, groupID: groupID)
    }

    /// Asks for a name and files the notes under that topic, creating it if needed.
    func promptNewTopic(assignTo ids: Set<UUID>) {
        guard let typed = ask("New Topic", ids.isEmpty ? "Name the topic." : "The topic is added to the selected note\(ids.count == 1 ? "" : "s").",
                              fields: ["Topic name"], secure: false, button: "Add"),
              !typed[0].trimmingCharacters(in: .whitespaces).isEmpty
        else { return }
        store.assignTopic(topicID(named: typed[0]), to: ids)
    }

    func deleteTopic(_ topic: Topic) {
        let count = store.counts().byTopic[topic.id] ?? 0
        if count > 0, !confirm("Delete the topic “\(topic.name)”?", "Its \(count) note\(count == 1 ? " is" : "s are") kept and will have no topic.", button: "Delete Topic") {
            return
        }
        if state.filter == .topic(topic.id) { state.filter = .all }
        store.deleteTopic(topic.id)
    }

    func deleteGroup(_ group: TopicGroup) {
        let topics = store.topics(inGroup: group.id).count
        if topics > 0, !confirm("Delete the group “\(group.name)”?", "Its \(topics) topic\(topics == 1 ? " is" : "s are") kept, along with all notes.", button: "Delete Group") {
            return
        }
        if state.filter == .group(group.id) { state.filter = .all }
        store.deleteGroup(group.id)
    }

    // MARK: Pasted and dropped things

    private func reference(for item: IncomingItem) -> (reference: Reference, needsTitle: Bool)? {
        switch item {
        case .web(let address, let title):
            let named = title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            return ReferenceFactory.web(from: address, title: title, now: store.now()).map { ($0, !named) }
        case .file(let url):
            return (ReferenceFactory.file(at: url, now: store.now()), false)
        case .email(let link, let title):
            return ReferenceFactory.email(from: link, title: title, now: store.now()).map { ($0, false) }
        }
    }

    /// Adds links and files to a note as references, then puts the cursor in the newest one's comment box.
    /// With no note, a new note is started about them.
    @discardableResult
    func add(_ items: [IncomingItem], to noteID: UUID?) -> Bool {
        guard let noteID else {
            let made = items.compactMap { reference(for: $0) }
            guard !made.isEmpty else { return false }
            state.activeFile = nil
            let id = newNote(references: made.map(\.reference))
            for item in made where item.needsTitle { fetchTitle(noteID: id, reference: item.reference) }
            return true
        }
        return addReferences(items, to: noteID) != nil
    }

    /// Adds links and files to a note as references. Returns the ones that are new, for the editor to show
    /// at the cursor (without that they sit at the end of the note), or nil if the note took nothing.
    func addReferences(_ items: [IncomingItem], to noteID: UUID) -> [UUID]? {
        let made = items.compactMap { reference(for: $0) }
        guard !made.isEmpty else { return nil }
        state.activeFile = nil
        guard let note = store.note(noteID), !note.isTrashed, !note.isConcealed else {
            NSSound.beep()
            return nil
        }
        var present = note.references
        var added: [UUID] = []
        var newest: UUID?
        for item in made {
            // The same page or file twice is one reference: go to the one already there.
            if let same = present.first(where: { $0.kind == item.reference.kind && $0.location == item.reference.location }) {
                newest = same.id
                continue
            }
            store.addReference(item.reference, to: noteID)
            present.append(item.reference)
            added.append(item.reference.id)
            newest = item.reference.id
            if item.needsTitle { fetchTitle(noteID: noteID, reference: item.reference) }
        }
        panelController?.noteDropLanded()
        panelController?.show()
        if let newest {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [state] in state.focusReferenceID = newest }
        }
        return added
    }

    /// Opens a file the way that suits it: text and code in the reader, anything else as a new note pointing at it.
    func openFile(_ url: URL) {
        if Self.opensInReader(url) {
            documents?.open(url)
        } else {
            add([.file(url)], to: nil)
        }
    }

    private static var readerVerdicts: [String: Bool] = [:]

    /// True for anything that is text: code, Markdown, JSON, .env and other settings files, logs.
    static func opensInReader(_ url: URL) -> Bool {
        if let known = readerVerdicts[url.path] { return known }
        let verdict = looksLikeText(url)
        if readerVerdicts.count > 500 { readerVerdicts.removeAll() }
        readerVerdicts[url.path] = verdict
        return verdict
    }

    private static func looksLikeText(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return true }
        if isDirectory.boolValue { return false }
        if isReadableHere(url) { return true }
        if FileThumbnail.isVisual(url) { return false }
        // An unfamiliar kind of file: text has no zero bytes, pictures and other binary files do.
        guard let handle = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 8_192)) ?? Data()
        return !head.contains(0)
    }

    // MARK: References

    /// Adds a web page. Returns false if the text is not a web address.
    @discardableResult
    func addWebReference(to noteID: UUID, input: String, title: String? = nil) -> Bool {
        guard let reference = ReferenceFactory.web(from: input, title: title, now: store.now()) else { return false }
        store.addReference(reference, to: noteID)
        if title == nil { fetchTitle(noteID: noteID, reference: reference) }
        return true
    }

    private func fetchTitle(noteID: UUID, reference: Reference) {
        guard let url = URL(string: reference.location) else { return }
        let placeholder = reference.title
        Task { @MainActor [weak self] in
            guard let title = await LinkMetadata.fetchTitle(for: url) else { return }
            // Only replace the name if the user has not typed their own in the meantime.
            self?.store.updateReference(noteID: noteID, refID: reference.id, touch: false) { ref in
                if ref.title == placeholder { ref.title = title }
            }
        }
    }

    func pickFilesToAdd(to noteID: UUID) {
        add(pickFiles(), to: noteID)
    }

    /// Asks for documents, pictures, videos or folders to point a note at.
    func pickFiles() -> [IncomingItem] {
        let panel = NSOpenPanel()
        panel.title = "Add Documents, Pictures, Videos or Folders"
        panel.prompt = "Add"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.map { .file($0) }
    }

    /// Takes what was dropped on the panel. With no note it starts a new one.
    func handleDrop(_ providers: [NSItemProvider], into noteID: UUID?) -> Bool {
        let usable = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !usable.isEmpty else { return false }
        let group = DispatchGroup()
        let lock = NSLock()
        var urls = [URL?](repeating: nil, count: usable.count)
        for (index, provider) in usable.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                lock.lock()
                urls[index] = url
                lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            let items = urls.compactMap { $0 }.map { $0.isFileURL ? IncomingItem.file($0) : .web($0.absoluteString, title: nil) }
            self?.add(items, to: noteID)
        }
        return true
    }

    /// Reads the tab in front in the browser and hands it to `completion` on the main thread.
    private func readBrowserTab(_ completion: @escaping (BrowserTab.Tab) -> Void) {
        let browsers = BrowserTab.runningBrowsers(preferred: panelController?.lastExternalAppBundleID)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = BrowserTab.frontTab(in: browsers)
            DispatchQueue.main.async {
                switch result {
                case .success(let tab): completion(tab)
                case .failure(let failure): self?.inform("Couldn’t read the browser tab", failure.message)
                }
            }
        }
    }

    /// Reads the emails selected in Mail and hands them over as things to add to a note.
    func readSelectedEmails(_ completion: @escaping ([IncomingItem]) -> Void) {
        guard MailSelection.isMailRunning else {
            inform("Mail is not open", "Open Mail, select the email you want, then choose this again. You can also drag an email from Mail into the note.")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = MailSelection.read()
            DispatchQueue.main.async {
                switch result {
                case .success(let emails):
                    completion(emails.compactMap { email in
                        ReferenceFactory.messageLink(id: email.id).map { .email($0, title: email.title) }
                    })
                case .failure(let failure):
                    self?.inform("Couldn’t read the email from Mail", failure.message)
                }
            }
        }
    }

    func addBrowserTab(to noteID: UUID) {
        readBrowserTab { [weak self] tab in
            guard let self else { return }
            if !self.addWebReference(to: noteID, input: tab.url, title: tab.title.isEmpty ? nil : tab.title) {
                self.inform("That tab can’t be added", "Only web pages (http and https) can be added as references.")
            }
        }
    }

    /// Starts a note about the page you are looking at in the browser.
    func newNoteFromBrowserTab() {
        readBrowserTab { [weak self] tab in
            guard let self else { return }
            guard let reference = ReferenceFactory.web(from: tab.url, title: tab.title, now: self.store.now()) else {
                self.inform("That tab can’t be added", "Only web pages (http and https) can be added as references.")
                return
            }
            self.newNote(text: reference.title + "\n\n", references: [reference])
        }
    }

    static func isReadableHere(_ url: URL) -> Bool {
        if Languages.language(forFileNamed: url.lastPathComponent) != nil { return true }
        let ext = url.pathExtension.lowercased()
        if ["txt", "text", "log", "csv", "tsv", "rtf"].contains(ext) { return ext != "rtf" }
        if let type = UTType(filenameExtension: ext) {
            return type.conforms(to: .text) && !type.conforms(to: .rtf)
        }
        return false
    }

    func open(_ reference: Reference, inReader: Bool = false) {
        let resolved = ReferenceFactory.resolve(reference)
        if reference.kind == .email {
            // Mail opens its own links. Nothing can tell beforehand whether the message is still there.
            if let url = resolved.url, NSWorkspace.shared.open(url) { return }
            inform("This email can’t be opened", "Links to emails open in Apple’s Mail app.")
            return
        }
        guard let url = resolved.url, resolved.exists else {
            inform("“\(reference.title)” can’t be found", "It may have been moved to another disk, renamed by another app, or deleted.\n\n\(reference.location)")
            return
        }
        if inReader, reference.kind == .file {
            documents?.open(url)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    func reveal(_ reference: Reference) {
        let resolved = ReferenceFactory.resolve(reference)
        guard let url = resolved.url, resolved.exists else {
            inform("“\(reference.title)” can’t be found", reference.location)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: File reader

    func openFileInReader() {
        let panel = NSOpenPanel()
        panel.title = "Open a File"
        panel.message = "Text, Markdown and code open here for editing. Pictures, videos and other files start a new note."
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        for url in urls where Self.opensInReader(url) { documents?.open(url) }
        let others = urls.filter { !Self.opensInReader($0) }
        if !others.isEmpty { add(others.map { .file($0) }, to: nil) }
    }

    /// Saves a note's text, exactly as written, as a file with any name: notes.md, .env, script.py.
    func saveAsFile(_ noteID: UUID) {
        guard let note = store.note(noteID), !note.isConcealed else { return }
        let panel = NSSavePanel()
        panel.title = "Save Note as a File"
        panel.message = "The note’s text is saved as it is. Use any name and ending, such as notes.md, .env or script.py."
        panel.nameFieldStringValue = Exporter.safeFileName(note.title) + ".md"
        panel.allowsOtherFileTypes = true
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        panel.showsHiddenFiles = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            // References are written out where they sit, as links with your comments.
            var placed = note
            placed.text = note.placedText
            var text = Exporter.body(of: placed)
            if !text.hasSuffix("\n") { text += "\n" }
            try text.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            inform("The file could not be saved", error.localizedDescription)
        }
    }

    // MARK: Export

    private var dayStamp: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    func exportAll(_ format: ExportFormat) {
        export(store.notes(filter: .all, sort: .created), format: format)
    }

    func export(ids: Set<UUID>, format: ExportFormat) {
        export(store.notes(withIDs: ids).sorted { $0.createdAt > $1.createdAt }, format: format)
    }

    func export(_ all: [Note], format: ExportFormat) {
        var notes = all
        if format != .json {
            // A backup keeps encrypted notes encrypted; a Markdown export would write them out readable.
            let locked = notes.filter(\.isConcealed).count
            let open = notes.filter { $0.isEncrypted && !$0.isConcealed }.count
            notes.removeAll(where: \.isConcealed)
            if open > 0, !confirm(
                "Export encrypted notes as readable text?",
                "\(open) of these notes \(open == 1 ? "is" : "are") encrypted. In a Markdown export \(open == 1 ? "it" : "they") will be ordinary readable text.",
                button: "Export Anyway"
            ) { return }
            if locked > 0, !notes.isEmpty {
                inform("\(locked) locked note\(locked == 1 ? " is" : "s are") left out", "Unlock your encrypted notes first to include them, or use the JSON backup, which keeps them encrypted.")
            } else if locked > 0 {
                inform("These notes are locked", "Unlock your encrypted notes first, or use the JSON backup, which keeps them encrypted.")
                return
            }
        }
        guard !notes.isEmpty else {
            inform("There is nothing to export yet")
            return
        }
        let exporter = Exporter(library: store.library)
        let baseName = notes.count == 1 ? Exporter.safeFileName(notes[0].title) : "MyNotes Export \(dayStamp)"
        do {
            switch format {
            case .markdownFolder:
                let panel = NSOpenPanel()
                panel.title = "Export Notes"
                panel.message = "Choose where to create the “MyNotes Export \(dayStamp)” folder."
                panel.prompt = "Export Here"
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                guard panel.runModal() == .OK, let parent = panel.url else { return }
                var folder = parent.appendingPathComponent("MyNotes Export \(dayStamp)", isDirectory: true)
                var n = 2
                while FileManager.default.fileExists(atPath: folder.path) {
                    folder = parent.appendingPathComponent("MyNotes Export \(dayStamp) \(n)", isDirectory: true)
                    n += 1
                }
                try exporter.writeMarkdownFolder(notes, to: folder)
                NSWorkspace.shared.activateFileViewerSelecting([folder])

            case .markdownFile:
                guard let url = askWhereToSave(name: baseName + ".md", type: UTType(filenameExtension: "md") ?? .plainText) else { return }
                let text = notes.count == 1 ? exporter.markdown(for: notes[0]) : exporter.combinedMarkdown(notes)
                try text.write(to: url, atomically: true, encoding: .utf8)
                NSWorkspace.shared.activateFileViewerSelecting([url])

            case .json:
                guard let url = askWhereToSave(name: baseName + ".json", type: .json) else { return }
                try exporter.json(notes).write(to: url, options: .atomic)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        } catch {
            inform("The export failed", error.localizedDescription)
        }
    }

    private func askWhereToSave(name: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    func copyAsMarkdown(_ ids: Set<UUID>) {
        let notes = store.notes(withIDs: ids).filter { !$0.isConcealed }
        guard !notes.isEmpty else { return }
        let exporter = Exporter(library: store.library)
        let text = notes.count == 1 ? exporter.markdown(for: notes[0]) : exporter.combinedMarkdown(notes)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Import

    func importFromMiniNote() {
        var imported: [ImportedNote]?
        var problem: String?
        if let found = MiniNoteImporter.defaultDatabaseURLs.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            do {
                imported = try MiniNoteImporter.readNotes(from: found)
            } catch {
                problem = error.localizedDescription
            }
        }
        if imported == nil {
            let detail = problem.map { "Mini Note’s notes could not be read automatically (\($0)).\n\n" }
                ?? "Mini Note’s notes were not found in the usual place.\n\n"
            guard confirm(
                "Choose Mini Note’s database",
                detail + "Pick the file named Notes.sqlite. It is normally in:\n~/Library/Containers/com.fiplab.notestabpro/Data/Library/Application Support/com.fiplab.notestab",
                button: "Choose File…"
            ) else { return }
            let panel = NSOpenPanel()
            panel.title = "Choose Notes.sqlite"
            panel.showsHiddenFiles = true
            panel.directoryURL = MiniNoteImporter.defaultDatabaseURLs[0].deletingLastPathComponent()
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                imported = try MiniNoteImporter.readNotes(from: url)
            } catch {
                inform("The import failed", error.localizedDescription)
                return
            }
        }
        guard let imported, !imported.isEmpty else {
            inform("No notes were found in Mini Note")
            return
        }
        let known = Set(store.library.notes.compactMap(\.sourceID))
        let fresh = imported.filter { !known.contains("\(MiniNoteImporter.source):\($0.key)") }.count
        guard fresh > 0 else {
            inform("Everything is already imported", "All \(imported.count) Mini Note notes are already in MyNotes.")
            return
        }
        guard confirm(
            "Import \(fresh) note\(fresh == 1 ? "" : "s") from Mini Note?",
            "Dates and stars are kept, and links stay clickable. Notes arrive with no topic, so you can sort them from “No Topic”. Mini Note itself is not changed.",
            button: "Import"
        ) else { return }
        let result = store.importNotes(imported, source: MiniNoteImporter.source)
        store.flush()
        state.filter = .all
        state.search = ""
        panelController?.show()
        inform("Imported \(result.added) note\(result.added == 1 ? "" : "s")", result.skipped > 0 ? "\(result.skipped) were skipped because they were already imported or empty." : "")
    }

    // MARK: App

    var launchesAtLogin: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            inform("Couldn’t change the login setting", "Move MyNotes to your Applications folder and try again.\n\n\(error.localizedDescription)")
        }
        objectWillChange.send()
    }

    /// Shows the welcome note, which explains the app. If it was deleted or changed, a fresh one is made.
    /// Opens the help note, at the heading `section` when one is given.
    func showHelp(at section: String? = nil) {
        let id = store.welcomeNoteID ?? store.createNote(text: WelcomeNote.text)
        state.filter = .all
        state.search = ""
        state.activeFile = nil
        panelController?.show()
        let line = section.flatMap { heading in
            store.note(id)?.text.components(separatedBy: "\n").firstIndex { $0.hasPrefix("## ") && $0.contains(heading) }
        }
        DispatchQueue.main.async { [state] in
            state.selection = [id]
            if let line { state.revealLine = (id, line) }
        }
    }

    func openDataFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([store.fileURL])
    }

    func quit() {
        NSApp.terminate(nil)
    }
}
