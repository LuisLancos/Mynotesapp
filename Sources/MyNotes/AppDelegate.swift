import AppKit
import Carbon.HIToolbox
import MyNotesCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var store: NotesStore!
    private var state: AppState!
    private var actions: AppActions!
    private var panelController: PanelController!
    private var documents: OpenFiles!
    private var sweepTimer: Timer?
    /// Files handed over by Finder before the app finished starting.
    private var pendingFiles: [URL] = []

    static var dataDirectory: URL {
        // MYNOTES_DATA_DIR lets tests and demos run against a separate library.
        if let override = ProcessInfo.processInfo.environment["MYNOTES_DATA_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("MyNotes", isDirectory: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        store = NotesStore(fileURL: Self.dataDirectory.appendingPathComponent("notes.json"))
        state = AppState()
        actions = AppActions(store: store, state: state)
        panelController = PanelController(store: store, state: state, actions: actions)
        documents = OpenFiles(actions: actions)
        documents.panelController = panelController
        actions.panelController = panelController
        actions.documents = documents

        if store.isNewLibrary { addWelcomeNote() }
        store.sweep()
        // Notes that are due to disappear are checked every minute while the app runs.
        sweepTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.store.sweep()
        }

        NSApp.applicationIconImage = Self.makeIcon()
        buildMainMenu()
        registerHotKeys()

        for url in pendingFiles { actions.openFile(url) }
        pendingFiles = []

        // Encrypted notes lock again when the Mac sleeps, the screen locks or you switch user.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(lockEncryptedNotes(_:)), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(lockEncryptedNotes(_:)), name: Notification.Name("com.apple.screenIsLocked"), object: nil)

        // If the menu bar is too full to show the icon, say so instead of leaving the app invisible.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.panelController.iconIsHidden else { return }
            self.state.notice = "The MyNotes icon doesn’t fit in your menu bar, so it is hidden. Hold ⌘ and drag an icon you don’t need out of the menu bar to make room. Until then, ⌃⌥M opens this panel and ⌃⌥N starts a new note from any app."
            self.panelController.show()
        }

        Snapshotter.runIfRequested(panelController: panelController, documents: documents, state: state, store: store, actions: actions)
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.flush()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        documents.confirmCloseAll() ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Files opened from Finder ("Open With → MyNotes") or dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard documents != nil else {
            pendingFiles.append(contentsOf: urls)
            return
        }
        for url in urls { actions.openFile(url) }
    }

    @objc private func lockEncryptedNotes(_ notification: Notification) {
        store.lock()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { panelController.show() }
        return true
    }

    private func addWelcomeNote() {
        let text = """
            Welcome to MyNotes

            Click the note icon in the menu bar, or press ⌃⌥N in any app, and start typing. The first line is the title.

            **Organise** — the tag button above a note files it under as many topics and groups as you like, and makes new topics. The dashed circle gives it a colour. Sort or group the list with the ⇅ button.

            **References** — paste a link, file or picture with ⌘V, or drop one on a note. Each gets its own box for your comments. ⌃⌥B starts a note about the page open in your browser.

            **Encrypt** — the padlock above a note encrypts it with your notes password.

            **Disappearing notes** — the hourglass makes a note vanish after an hour, a day, a month, or on a date you pick.

            **Several at once** — ⌘-click or ⇧-click notes to delete, move or export them together.

            **Export and import** — the gear at the bottom left exports everything as Markdown or JSON, and imports your notes from Mini Note.

            **Read files** — Markdown and code files open in a reader with preview, line numbers and syntax colours.
            """
        store.createNote(text: text)
        store.flush()
    }

    // MARK: Shortcuts

    private func registerHotKeys() {
        let modifiers = controlKey | optionKey
        HotKeyCenter.shared.register(keyCode: kVK_ANSI_N, modifiers: modifiers) { [weak self] in
            self?.actions.newNote()
        }
        HotKeyCenter.shared.register(keyCode: kVK_ANSI_M, modifiers: modifiers) { [weak self] in
            self?.panelController.toggle()
        }
        HotKeyCenter.shared.register(keyCode: kVK_ANSI_B, modifiers: modifiers) { [weak self] in
            self?.actions.newNoteFromBrowserTab()
        }
    }

    // MARK: Menu bar (not shown, since MyNotes lives in the menu bar's icon; its shortcuts still work)

    private func buildMainMenu() {
        let main = NSMenu()

        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            item.submenu = menu
            main.addItem(item)
            return menu
        }
        @discardableResult
        func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil, tag: Int = 0) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            item.tag = tag
            menu.addItem(item)
            return item
        }

        let appMenu = submenu("MyNotes")
        add(appMenu, "About MyNotes", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        appMenu.addItem(.separator())
        add(appMenu, "Hide MyNotes", #selector(NSApplication.hide(_:)), "h")
        add(appMenu, "Quit MyNotes", #selector(NSApplication.terminate(_:)), "q")

        let file = submenu("File")
        add(file, "New Note", #selector(newNote(_:)), "n", target: self)
        add(file, "New Note from Browser Tab", #selector(newNoteFromBrowser(_:)), "n", [.command, .shift], target: self)
        add(file, "Open File…", #selector(openFile(_:)), "o", target: self)
        file.addItem(.separator())
        add(file, "Save", #selector(saveDocument(_:)), "s", target: self)
        add(file, "Save Note as a File…", #selector(saveNoteAsFile(_:)), "s", [.command, .shift], target: self)
        add(file, "Close", #selector(closeFront(_:)), "w", target: self)
        file.addItem(.separator())
        add(file, "Import from Mini Note…", #selector(importMiniNote(_:)), target: self)

        let edit = submenu("Edit")
        add(edit, "Undo", Selector(("undo:")), "z")
        add(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        add(edit, "Cut", #selector(NSText.cut(_:)), "x")
        add(edit, "Copy", #selector(NSText.copy(_:)), "c")
        add(edit, "Paste", #selector(NSText.paste(_:)), "v")
        add(edit, "Paste as Plain Text", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift])
        add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        add(edit, "Find…", #selector(find(_:)), "f", target: self)
        add(edit, "Find Next", #selector(NSTextView.performTextFinderAction(_:)), "g", tag: NSTextFinder.Action.nextMatch.rawValue)
        add(edit, "Find Previous", #selector(NSTextView.performTextFinderAction(_:)), "g", [.command, .shift], tag: NSTextFinder.Action.previousMatch.rawValue)

        let window = submenu("Window")
        add(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(window, "Show Notes", #selector(showNotes(_:)), "0", target: self)
        NSApp.windowsMenu = window

        NSApp.mainMenu = main
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(saveDocument(_:)) {
            return documents.active?.isDirty ?? false
        }
        if menuItem.action == #selector(saveNoteAsFile(_:)) {
            return state.activeFile == nil && state.selection.count == 1 && NSApp.keyWindow === panelController.panel
        }
        return true
    }

    @objc private func newNote(_ sender: Any?) {
        actions.newNote()
    }

    @objc private func newNoteFromBrowser(_ sender: Any?) {
        actions.newNoteFromBrowserTab()
    }

    @objc private func openFile(_ sender: Any?) {
        actions.openFileInReader()
    }

    @objc private func saveNoteAsFile(_ sender: Any?) {
        if state.selection.count == 1, let id = state.selection.first { actions.saveAsFile(id) }
    }

    @objc private func saveDocument(_ sender: Any?) {
        documents.saveActive()
    }

    @objc private func importMiniNote(_ sender: Any?) {
        actions.importFromMiniNote()
    }

    @objc private func showNotes(_ sender: Any?) {
        panelController.show()
    }

    @objc private func closeFront(_ sender: Any?) {
        if NSApp.keyWindow === panelController.panel {
            // ⌘W closes the file being shown; with notes showing, it puts the panel away.
            if let path = state.activeFile {
                documents.close(path)
            } else {
                panelController.hide()
            }
        } else {
            NSApp.keyWindow?.performClose(sender)
        }
    }

    /// ⌘F searches notes, or searches the text of the file being shown.
    @objc private func find(_ sender: Any?) {
        if NSApp.keyWindow === panelController.panel, state.activeFile == nil {
            state.focusSearchToken += 1
        } else {
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.showFindInterface.rawValue
            NSApp.sendAction(#selector(NSTextView.performTextFinderAction(_:)), to: nil, from: item)
        }
    }

    // MARK: Icon

    /// Drawn in code so the app needs no image files. Used wherever macOS shows the app's icon.
    private static func makeIcon() -> NSImage {
        let size = NSSize(width: 256, height: 256)
        return NSImage(size: size, flipped: false) { rect in
            let body = rect.insetBy(dx: 22, dy: 22)
            let path = NSBezierPath(roundedRect: body, xRadius: 48, yRadius: 48)
            NSGradient(colors: [
                NSColor(calibratedRed: 1.0, green: 0.82, blue: 0.30, alpha: 1),
                NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.12, alpha: 1),
            ])?.draw(in: path, angle: -90)
            let configuration = NSImage.SymbolConfiguration(pointSize: 120, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            if let symbol = NSImage(systemSymbolName: "note.text", accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration) {
                let s = symbol.size
                symbol.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height))
            }
            return true
        }
    }
}
