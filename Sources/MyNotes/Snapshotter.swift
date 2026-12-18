import AppKit
import MyNotesCore
import WebKit

/// Development aid: when MYNOTES_SNAPSHOT_DIR is set, the app opens its windows, saves pictures of them
/// into that folder and quits. Used to check the interface without clicking through it by hand.
/// Optional MYNOTES_SNAPSHOT_FILES is a colon-separated list of files to open in the reader.
enum Snapshotter {
    static func runIfRequested(panelController: PanelController, documents: OpenFiles, state: AppState, store: NotesStore, actions: AppActions) {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["MYNOTES_SNAPSHOT_DIR"], !dir.isEmpty else { return }
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let files = (env["MYNOTES_SNAPSHOT_FILES"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) }

        if env["MYNOTES_CHECK_FEATURES"] != nil {
            // Each line is written at once, so the results survive if the check has to be stopped.
            setlinebuf(stdout)
            if env["MYNOTES_CHECK_TASKS"] != nil {
                FeatureCheck.runTaskCheck(out: out, panelController: panelController, state: state, store: store, actions: actions)
                return
            }
            if env["MYNOTES_CHECK_SEARCH"] != nil {
                FeatureCheck.runSearchCheck(out: out, panelController: panelController, state: state, store: store, actions: actions)
                return
            }
            if env["MYNOTES_CHECK_PASSWORD"] != nil {
                FeatureCheck.runPasswordCheck(out: out, panelController: panelController, state: state, store: store, actions: actions)
                return
            }
            FeatureCheck.run(out: out, panelController: panelController, documents: documents, state: state, store: store, actions: actions)
            return
        }

        var steps: [(delay: TimeInterval, run: () -> Void)] = []
        func step(_ delay: TimeInterval, _ run: @escaping () -> Void) { steps.append((delay, run)) }

        // Optional MYNOTES_SNAPSHOT_IMPORT: a Mini Note database to import first, to check a large library.
        if let database = env["MYNOTES_SNAPSHOT_IMPORT"], !database.isEmpty {
            do {
                let start = Date()
                let notes = try MiniNoteImporter.readNotes(from: URL(fileURLWithPath: database))
                let result = store.importNotes(notes, source: MiniNoteImporter.source)
                print("CHECK import: read \(notes.count), added \(result.added), skipped \(result.skipped) in \(String(format: "%.2f", Date().timeIntervalSince(start)))s; library now \(store.library.notes.count) notes")
            } catch {
                print("CHECK import failed: \(error.localizedDescription)")
            }
        }

        step(1.0) {
            let frame = panelController.statusItemFrame
            print("CHECK menu bar icon: frame=\(frame.map { "x=\(Int($0.minX)) w=\(Int($0.width))" } ?? "none") hidden=\(panelController.iconIsHidden) savedPosition=\(UserDefaults.standard.object(forKey: "NSStatusItem Preferred Position MyNotes") ?? "none")")
        }
        step(0.3) {
            state.pinned = true
            panelController.show()
            let notes = store.notes(filter: .all, sort: state.sort)
            let pick = notes.first { !$0.references.isEmpty } ?? notes.first
            if let pick { state.selection = [pick.id] }
        }
        step(1.2) {
            print("CHECK first open: panelVisible=\(panelController.isVisible) panelIsKey=\(panelController.panel.isKeyWindow) appIsActive=\(NSApp.isActive)")
            capture(panelController.panel.contentView, to: out.appendingPathComponent("1-panel-note.png"))
        }
        step(0.1) {
            state.grouping = .topic
            state.selection = Set(store.notes(filter: .all, sort: state.sort).prefix(4).map(\.id))
        }
        step(1.0) { capture(panelController.panel.contentView, to: out.appendingPathComponent("2-panel-several.png")) }
        step(0.1) {
            state.grouping = .created
            state.filter = .expiring
            state.selection = []
        }
        step(1.0) { capture(panelController.panel.contentView, to: out.appendingPathComponent("3-panel-disappearing.png")) }
        // Quick capture: make a note the way the ⌃⌥N shortcut does, then type into whatever has the keyboard.
        var typedNote: UUID?
        step(0.1) {
            state.grouping = .none
            state.filter = .all
            typedNote = actions.newNote()
        }
        step(0.8) {
            let panel = panelController.panel
            let responder = panel.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
            print("CHECK focus: firstResponder=\(responder) panelIsKey=\(panel.isKeyWindow) appIsActive=\(NSApp.isActive)")
            let typingStart = Date()
            defer { print("CHECK typing took \(String(format: "%.0f", Date().timeIntervalSince(typingStart) * 1000)) ms for 18 keys with \(store.library.notes.count) notes") }
            for ch in "Typed by the check" {
                if let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, characters: String(ch),
                    charactersIgnoringModifiers: String(ch), isARepeat: false, keyCode: 0) {
                    panel.sendEvent(event)
                }
            }
        }
        step(0.6) {
            print("CHECK typed: \"\(typedNote.flatMap { store.note($0)?.text } ?? "<no note>")\"")
            capture(panelController.panel.contentView, to: out.appendingPathComponent("3b-panel-new-note.png"))
            if let typedNote { store.deletePermanently([typedNote]) }
            state.selection = []
            state.pinned = false
            // The everyday loop: close with Escape's path, then open again from the menu bar icon's path.
            panelController.hide()
        }
        step(0.6) {
            print("CHECK after hide: panelVisible=\(panelController.isVisible) appHidden=\(NSApp.isHidden)")
            panelController.toggle()
        }
        step(0.8) {
            let panel = panelController.panel
            print("CHECK reopened: panelVisible=\(panel.isVisible) panelIsKey=\(panel.isKeyWindow) appIsActive=\(NSApp.isActive) frame=\(Int(panel.frame.width))x\(Int(panel.frame.height))")
            panelController.close()
        }
        for (index, file) in files.enumerated() {
            step(0.2) { documents.open(file) }
            step(2.0) {
                let base = "\(4 + index)-reader-\(file.lastPathComponent)"
                capture(panelController.panel.contentView, to: out.appendingPathComponent(base + ".png"))
                if let web = findWebView(in: panelController.panel.contentView) {
                    web.takeSnapshot(with: nil) { image, _ in
                        guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
                        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(base + "-preview.png"))
                    }
                }
            }
            if Languages.isMarkdown(fileNamed: file.lastPathComponent) {
                step(0.8) { documents.document(at: OpenFiles.key(file))?.mode = .source }
                step(1.0) {
                    capture(panelController.panel.contentView, to: out.appendingPathComponent("\(4 + index)-reader-\(file.lastPathComponent)-source.png"))
                }
            }
        }
        step(1.0) { NSApp.terminate(nil) }

        var when = DispatchTime.now()
        for (index, s) in steps.enumerated() {
            when = when + s.delay
            DispatchQueue.main.asyncAfter(deadline: when) {
                NSLog("snapshot step %d", index)
                s.run()
            }
        }
    }

    static func capture(_ view: NSView?, to url: URL) {
        guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    static func findWebView(in view: NSView?) -> WKWebView? {
        guard let view else { return nil }
        if let web = view as? WKWebView { return web }
        for sub in view.subviews {
            if let found = findWebView(in: sub) { return found }
        }
        return nil
    }
}
