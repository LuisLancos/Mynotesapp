import AppKit
import MyNotesCore
import WebKit

/// Development aid, run with MYNOTES_CHECK_FEATURES set alongside MYNOTES_SNAPSHOT_DIR and a scratch
/// MYNOTES_DATA_DIR: drives pasting, dropping, topics, encryption and the formatted view the way the
/// interface does, prints what happened and saves pictures. It never touches the real clipboard.
enum FeatureCheck {
    /// Stands in for a drag from another app, carrying its own private pasteboard.
    private final class FakeDrag: NSObject, NSDraggingInfo {
        let draggingPasteboard: NSPasteboard
        init(_ pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }
        var draggingDestinationWindow: NSWindow? { nil }
        var draggingSourceOperationMask: NSDragOperation { [.copy, .link, .generic] }
        var draggingLocation: NSPoint { .zero }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 1 }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func resetSpringLoading() {}
    }

    private static func pasteboard(text: String? = nil, files: [URL] = [], link: (String, String)? = nil) -> NSPasteboard {
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        if let text { pasteboard.setString(text, forType: .string) }
        if !files.isEmpty { pasteboard.writeObjects(files.map { $0 as NSURL }) }
        if let link {
            let item = NSPasteboardItem()
            item.setString(link.0, forType: .URL)
            item.setString(link.1, forType: NSPasteboard.PasteboardType("public.url-name"))
            item.setString(link.0, forType: .string)
            pasteboard.writeObjects([item])
        }
        return pasteboard
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let match = view as? T { return match }
        for sub in view.subviews {
            if let found = find(type, in: sub) { return found }
        }
        return nil
    }

    private static func type(_ text: String, into panel: NSPanel, keyCode: UInt16 = 0, modifiers: NSEvent.ModifierFlags = []) {
        for ch in text {
            if let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: String(ch),
                charactersIgnoringModifiers: String(ch), isARepeat: false, keyCode: keyCode) {
                panel.sendEvent(event)
            }
        }
    }

    /// A mouse press, drag and release, sent the way real ones arrive. Points are in the window.
    private static func drag(from: NSPoint, to: NSPoint, in panel: NSPanel) {
        func post(_ type: NSEvent.EventType, _ point: NSPoint) {
            if let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                NSApp.postEvent(event, atStart: false)
            }
        }
        post(.leftMouseDown, from)
        for step in 1...8 {
            let t = CGFloat(step) / 8
            post(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
        }
        post(.leftMouseUp, to)
    }

    private static func responder(_ panel: NSPanel) -> String {
        guard let responder = panel.firstResponder else { return "nil" }
        if let text = responder as? NSTextView, text.isFieldEditor { return "a text field" }
        if responder is NSTextView, !(responder is NoteNSTextView) { return "a comment box" }
        return String(describing: Swift.type(of: responder))
    }

    /// A mouse click sent the way a real one arrives. The point is in the window.
    private static func click(_ point: NSPoint, in window: NSWindow) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                NSApp.postEvent(event, atStart: false)
            }
        }
    }

    /// Sets the notes password the way you do: click the padlock above a note, type the password twice,
    /// click Set Password. Then Cancel and Unlock, also with clicks. Run with MYNOTES_CHECK_PASSWORD set.
    static func runPasswordCheck(out: URL, panelController: PanelController, state: AppState, store: NotesStore, actions: AppActions) {
        let panel = panelController.panel
        var steps: [(delay: TimeInterval, run: () -> Void)] = []
        func step(_ delay: TimeInterval, _ run: @escaping () -> Void) { steps.append((delay, run)) }
        func press(_ text: String, _ code: UInt16 = 0, in window: NSWindow) {
            if let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code) { NSApp.postEvent(event, atStart: false) }
        }
        func write(_ text: String, in window: NSWindow) { for ch in text { press(String(ch), in: window) } }
        /// The dialog, brought to the front in case another app took the keyboard meanwhile.
        func dialog() -> (PasswordPrompt, NSWindow)? {
            guard let prompt = PasswordPrompt.current, let window = prompt.window else { return nil }
            if !window.isKeyWindow { NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil) }
            return (prompt, window)
        }
        func clickPadlock() {
            if !panel.isKeyWindow { NSApp.activate(ignoringOtherApps: true); panel.makeKeyAndOrderFront(nil) }
            // The padlock is the third button from the right in the bar above the note. It is found by looking
            // along that bar, so the check keeps working when the bar moves (as it did for the grab strip).
            guard let content = panel.contentView else { return }
            func button(at point: NSPoint) -> Bool {
                guard let view = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else { return false }
                return !(view is WindowDragArea.DragView)
            }
            for fromTop in stride(from: 12.0, through: 60.0, by: 2.0) {
                let y = panel.frame.height - fromTop
                var centres: [CGFloat] = []
                var run: [CGFloat] = []
                for x in stride(from: panel.frame.width - 4, through: panel.frame.width - 240, by: -2) {
                    if button(at: NSPoint(x: x, y: y)) { run.append(x) } else if !run.isEmpty { centres.append(run.reduce(0, +) / CGFloat(run.count)); run = [] }
                }
                if centres.count >= 3 {
                    click(NSPoint(x: centres[2], y: y - 6), in: panel)   // a little below the bar's top edge
                    return
                }
            }
            print("CHECK padlock: not found")
        }
        func describe(_ prompt: PasswordPrompt) -> String {
            "lengths=\(prompt.values.map(\.count)) match=\(prompt.matches.map { String($0) } ?? "nothing to compare") buttonWorks=\(prompt.ready)"
        }
        var first: UUID?
        var second: UUID?
        step(1.0) {
            // Pinned, so the panel does not close itself when another app is being used during the check.
            state.pinned = true
            panelController.show()
            first = actions.newNote(text: "A note to encrypt\n\nSecret text.")
        }
        step(1.0) { clickPadlock() }
        step(2.0) {
            guard let (_, window) = dialog() else { print("CHECK padlock click: NO DIALOG"); return }
            print("CHECK padlock click: dialog shown, size \(Int(window.frame.width))x\(Int(window.frame.height))")
            Snapshotter.capture(window.contentView, to: out.appendingPathComponent("p0-empty.png"))
            write("check password", in: window)
            press("\t", 48, in: window)
        }
        step(0.6) {
            guard let (prompt, window) = dialog() else { return }
            print("CHECK Tab: cursorInSecondField=\(prompt.focusedField == 1) \(describe(prompt))")
            write("check passwrd", in: window)
        }
        step(0.6) {
            guard let (prompt, window) = dialog() else { return }
            print("CHECK repeat with a slip: \(describe(prompt))")
            if let spot = prompt.acceptButtonCentre { click(spot, in: window) }
        }
        step(0.8) {
            guard let (prompt, window) = dialog() else { print("CHECK click on the button with a slip: DIALOG CLOSED"); return }
            print("CHECK click on the button with a slip: stillOpen=true passwordSet=\(store.hasVault)")
            Snapshotter.capture(window.contentView, to: out.appendingPathComponent("p1-different.png"))
            // Tick "Show what I type" with a click, then put the slip right.
            if let spot = prompt.showBoxCentre { click(spot, in: window) }
        }
        step(0.6) {
            guard let (prompt, window) = dialog() else { return }
            print("CHECK click Show what I type: shown=\(prompt.showsText) cursorStillInSecondField=\(prompt.focusedField == 1) \(describe(prompt))")
            for _ in 0..<3 { press("\u{7F}", 51, in: window) }
            write("word", in: window)
        }
        step(0.6) {
            guard let (prompt, window) = dialog() else { return }
            print("CHECK slip put right: \(describe(prompt))")
            Snapshotter.capture(window.contentView, to: out.appendingPathComponent("p2-match-shown.png"))
            if let spot = prompt.acceptButtonCentre { click(spot, in: window) }
        }
        step(1.5) {
            print("CHECK click Set Password: dialogClosed=\(PasswordPrompt.current == nil) passwordSet=\(store.hasVault) noteEncrypted=\(first.flatMap { store.note($0)?.isEncrypted } ?? false)")
            PasswordPrompt.current?.finish(accept: false)
        }
        // Lock, then encrypt another note: that asks for the password. Cancel with a click.
        step(0.8) {
            store.lock()
            second = actions.newNote(text: "Another note\n\nMore secret text.")
        }
        step(1.0) { clickPadlock() }
        step(2.0) {
            guard let (prompt, window) = dialog() else { print("CHECK unlock dialog: NOT SHOWN"); return }
            write("something", in: window)
            if let spot = prompt.cancelButtonCentre { click(spot, in: window) }
        }
        step(1.2) {
            print("CHECK click Cancel: dialogClosed=\(PasswordPrompt.current == nil) stillLocked=\(!store.isUnlocked) noteEncrypted=\(second.flatMap { store.note($0)?.isEncrypted } ?? false)")
            PasswordPrompt.current?.finish(accept: false)
        }
        // Again: a wrong password with a click on Unlock, then the right one.
        step(0.6) { clickPadlock() }
        step(2.0) {
            guard let (prompt, window) = dialog() else { print("CHECK unlock dialog: NOT SHOWN"); return }
            write("not the password", in: window)
            if let spot = prompt.acceptButtonCentre { click(spot, in: window) }
        }
        step(1.5) {
            guard let (prompt, window) = dialog() else { print("CHECK wrong password: dialog gone, unlocked=\(store.isUnlocked)"); return }
            print("CHECK wrong password: says=\"\(prompt.problem)\" unlocked=\(store.isUnlocked) cursorInField=\(prompt.focusedField == 0)")
            Snapshotter.capture(window.contentView, to: out.appendingPathComponent("p3-wrong.png"))
            write("check password", in: window)
        }
        step(0.6) {
            guard let (prompt, window) = dialog() else { return }
            if let spot = prompt.acceptButtonCentre { click(spot, in: window) }
        }
        step(1.5) {
            print("CHECK click Unlock: dialogClosed=\(PasswordPrompt.current == nil) unlocked=\(store.isUnlocked) noteEncrypted=\(second.flatMap { store.note($0)?.isEncrypted } ?? false) panelStillOpen=\(panel.isVisible)")
            PasswordPrompt.current?.finish(accept: false)
        }
        // Closing the panel locks the notes at once.
        step(0.6) {
            let before = store.isUnlocked
            let readable = second.flatMap { store.note($0)?.text.contains("More secret text") } ?? false
            panelController.hide()
            print("CHECK close the panel: unlockedBefore=\(before) readableBefore=\(readable) lockedAfter=\(!store.isUnlocked) textGoneFromMemory=\(second.flatMap { store.note($0)?.text.isEmpty } ?? false)")
            panelController.show()
        }
        step(1.0) {
            print("CHECK reopen: stillLocked=\(!store.isUnlocked) panelVisible=\(panel.isVisible)")
            // A locked note keeps its title, and can still be filed under a topic.
            if let second {
                let topic = actions.topicID(named: "Private")
                store.assignTopic(topic, to: [second])
                state.selection = [second]
                print("CHECK locked note: title=\"\(store.note(second)?.title ?? "-")\" text=\"\(store.note(second)?.text ?? "-")\" filedWhileLocked=\(store.notes(filter: .topic(topic)).map(\.id) == [second]) foundByTitle=\(store.notes(filter: .all, search: "another").map(\.id).contains(second)) foundByBody=\(store.notes(filter: .all, search: "secret").contains { $0.id == second || $0.id == first })")
            }
        }
        step(1.0) {
            Snapshotter.capture(panel.contentView, to: out.appendingPathComponent("p4-locked-after-reopen.png"))
            let saved = (try? String(contentsOf: store.fileURL, encoding: .utf8)) ?? ""
            print("CHECK on disk: titleKept=\(saved.contains("Another note")) bodyLeaks=\(saved.contains("secret text"))")
            store.setShowsLockedTitles(false)
            let after = (try? String(contentsOf: store.fileURL, encoding: .utf8)) ?? ""
            print("CHECK titles hidden: title=\"\(second.flatMap { store.note($0)?.title } ?? "-")\" titleOnDisk=\(after.contains("Another note"))")
        }
        step(0.8) {
            Snapshotter.capture(panel.contentView, to: out.appendingPathComponent("p5-locked-title-hidden.png"))
            store.setShowsLockedTitles(true)
            // An unlocked encrypted note stays open while it is the note on show.
            if let second { state.selection = [second] }
            _ = store.unlock(password: "check password")
        }
        step(0.8) {
            let open = store.isUnlocked
            if let first { state.selection = [first] }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                print("CHECK reading an encrypted note: staysOpen=\(open) openOnAnotherEncryptedNote=\(store.isUnlocked)")
                state.selection = store.welcomeNoteID.map { [$0] } ?? []
            }
        }
        step(1.2) {
            print("CHECK leave the encrypted note: lockedAtOnce=\(!store.isUnlocked) textGoneFromMemory=\(second.flatMap { store.note($0)?.text.isEmpty } ?? false)")
            // A locked note cannot be deleted: the Trash button asks for the password. Cancel first.
            guard let second else { return }
            state.selection = [second]
            RunLoop.main.perform(inModes: [.common]) { actions.trash([second]) }
        }
        step(1.5) {
            guard let (prompt, window) = dialog() else { print("CHECK delete while locked: NO PASSWORD DIALOG, trashed=\(second.flatMap { store.note($0)?.isTrashed } ?? false)"); return }
            Snapshotter.capture(window.contentView, to: out.appendingPathComponent("p6-password-to-delete.png"))
            if let spot = prompt.cancelButtonCentre { click(spot, in: window) }
        }
        step(1.2) {
            guard let second else { return }
            store.deletePermanently([second])
            print("CHECK delete while locked, cancelled: dialogClosed=\(PasswordPrompt.current == nil) trashed=\(store.note(second)?.isTrashed ?? true) stillThere=\(store.note(second) != nil) stillLocked=\(!store.isUnlocked)")
            PasswordPrompt.current?.finish(accept: false)
            RunLoop.main.perform(inModes: [.common]) { actions.trash([second]) }
        }
        step(1.5) {
            guard let (prompt, window) = dialog() else { print("CHECK delete with the password: NO PASSWORD DIALOG"); return }
            write("check password", in: window)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if let spot = prompt.acceptButtonCentre { click(spot, in: window) }
            }
        }
        step(2.0) {
            print("CHECK delete with the password: dialogClosed=\(PasswordPrompt.current == nil) trashed=\(second.flatMap { store.note($0)?.isTrashed } ?? false) lockedAgain=\(!store.isUnlocked)")
            PasswordPrompt.current?.finish(accept: false)
        }
        step(0.5) { NSApp.terminate(nil) }
        runInTurn(steps)
    }

    /// Moving the panel, tasks in a note, the task board and focused search. Run with MYNOTES_CHECK_TASKS set.
    static func runTaskCheck(out: URL, panelController: PanelController, state: AppState, store: NotesStore, actions: AppActions) {
        let panel = panelController.panel
        var steps: [(delay: TimeInterval, run: () -> Void)] = []
        func step(_ delay: TimeInterval, _ run: @escaping () -> Void) { steps.append((delay, run)) }
        func editor() -> NoteNSTextView? { find(NoteNSTextView.self, in: panel.contentView) }
        func shot(_ name: String, window: NSWindow? = nil) {
            Snapshotter.capture((window ?? panel).contentView, to: out.appendingPathComponent(name + ".png"))
        }
        func key(_ chars: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: panel.windowNumber, context: nil, characters: chars,
                                                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }
        /// What is under a point of the panel, counted from its top left.
        func hit(_ x: CGFloat, fromTop y: CGFloat) -> String {
            guard let content = panel.contentView else { return "-" }
            let point = NSPoint(x: x, y: content.bounds.height - y)
            guard let view = content.hitTest(point) else { return "nothing" }
            return view is WindowDragArea.DragView ? "drag area" : String(describing: Swift.type(of: view)).prefix(30).description
        }
        var epic: UUID?
        var other: UUID?
        var before = NSPoint.zero
        let defaults = UserDefaults.standard
        let savedPlace = defaults.string(forKey: "panelPlace")
        let savedScope = defaults.string(forKey: "taskScope")
        step(1.0) {
            defaults.removeObject(forKey: "panelPlace")
            state.panelHasOwnPlace = false
            state.pinned = true
            state.sidebarVisible = true
            panelController.show()
            epic = actions.newNote(text: "Launch plan\n- [ ] Write the press release due:20/12\n- [x] Book the venue\n- [ ] Send invites due:1/12/2026")
            other = actions.newNote(text: "Kitchen\n- [ ] Fix the tap")
            if let epic { store.setStarred([epic], true) }
            _ = actions.newNote(text: "Invoice\nfor the March work")
            _ = actions.newNote(text: "Meeting notes\nWe talked about the invoice, the invoice and more invoices.")
            if let epic { state.selection = [epic] }
        }
        // 1. The panel moves by its top bars, and opens again where it was put.
        step(1.2) {
            let width = panel.frame.width
            print("CHECK drag areas: listBarGap=\(hit(state.sidebarWidth + 7 + state.listWidth - 120, fromTop: 20)) editorBarGap=\(hit(width - 260, fromTop: 20)) searchField=\(hit(state.sidebarWidth + 120, fromTop: 20)) noteText=\(hit(width - 300, fromTop: 200))")
            before = panel.frame.origin
            print("CHECK grab strip: \(hit(width / 2, fromTop: 6)) left=\(hit(40, fromTop: 6))")
            // Hold the strip and drag 140 left and 90 down, the way a real drag arrives.
            let grip = NSPoint(x: width / 2, y: panel.contentView!.bounds.height - 6)
            drag(from: grip, to: NSPoint(x: grip.x - 140, y: grip.y - 90), in: panel)
        }
        step(1.0) {
            let now = panel.frame.origin
            print("CHECK dragged by the strip: dx=\(Int(now.x - before.x)) dy=\(Int(now.y - before.y))")
            print("CHECK moved: remembered=\(defaults.string(forKey: "panelPlace") != nil) settingShown=\(state.panelHasOwnPlace)")
            panelController.hide()
            panelController.show()
            let place = NSRectFromString(defaults.string(forKey: "panelPlace") ?? "")
            print("CHECK reopened where it was put: \(abs(panel.frame.minX - place.minX) < 1 && abs(panel.frame.minY - place.minY) < 1) underIcon=\(abs(panel.frame.minX - before.x) < 1)")
            panelController.forgetPlace()
            print("CHECK back under the icon: \(abs(panel.frame.minX - before.x) < 1 && abs(panel.frame.minY - before.y) < 1) remembered=\(defaults.string(forKey: "panelPlace") != nil)")
            state.selection = []
            if let epic { state.selection = [epic] }
        }
        // 2. Tasks in the note: click a box, ⇧⌘U, Return carries the checklist on.
        step(1.5) {
            guard let view = editor(), let layout = view.layoutManager, let container = view.textContainer,
                  let box = view.taskBox(onLineAt: ((view.string as NSString).range(of: "Write the press")).location) else { print("CHECK task box: NOT FOUND"); return }
            panel.makeKeyAndOrderFront(nil)
            let glyphs = layout.glyphRange(forCharacterRange: box, actualCharacterRange: nil)
            let rect = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            let inWindow = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            click(inWindow, in: panel)
        }
        step(1.0) {
            let text = epic.flatMap { store.note($0)?.text } ?? ""
            print("CHECK click a task box: ticked=\(text.contains("- [x] Write the press release")) progress=\(epic.flatMap { store.note($0) }.map { "\(store.taskProgress(of: $0).done)/\(store.taskProgress(of: $0).total)" } ?? "-")")
            guard let view = editor() else { return }
            let ns = view.string as NSString
            let line = ns.range(of: "Send invites")
            view.setSelectedRange(NSRange(location: line.location + 3, length: 0))
            key("u", 32, [.command, .shift])
        }
        step(1.0) {
            let text = epic.flatMap { store.note($0)?.text } ?? ""
            print("CHECK ⇧⌘U: ticked=\(text.contains("- [x] Send invites"))")
            guard let view = editor() else { return }
            view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
            view.insertNewline(nil)
            view.insertText("Order food", replacementRange: view.selectedRange())
            view.insertNewline(nil)
            view.insertNewline(nil)
            view.insertText("After the list", replacementRange: view.selectedRange())
        }
        step(1.0) {
            let text = epic.flatMap { store.note($0)?.text } ?? ""
            print("CHECK Return in a checklist: newTask=\(text.contains("\n- [ ] Order food\n")) listEnded=\(text.hasSuffix("\nAfter the list")) undo=\(editor()?.undoManager?.canUndo ?? false)")
            shot("t1-tasks-in-note")
            // Untick the press release again for the board.
            if let epic { store.toggleTask(epic, line: 1) }
        }
        // 3. The task board: VIP and starred notes first, then all of them.
        step(0.8) {
            defaults.set(TaskScope.important.rawValue, forKey: "taskScope")
            state.filter = .tasks
        }
        step(1.5) {
            let counts = store.counts()
            print("CHECK task board: important open=\(counts.importantOpenTasks) late=\(counts.importantOverdueTasks) all open=\(counts.openTasks) noteEditorGone=\(editor() == nil)")
            shot("t2-task-board")
            defaults.set(TaskScope.all.rawValue, forKey: "taskScope")
        }
        step(1.2) {
            shot("t3-task-board-all")
            if let other { store.toggleTask(other, line: 1) }
            print("CHECK tick from the board: kitchenDone=\(other.flatMap { store.note($0)?.text.contains("- [x] Fix the tap") } ?? false) openNow=\(store.counts().openTasks)")
            // A task clicked on the board opens its note at that line.
            if let epic {
                state.filter = .all
                state.selection = [epic]
                state.revealLine = (epic, 3)
            }
        }
        step(1.5) {
            let view = editor()
            let ns = (view?.string ?? "") as NSString
            let caret = view?.selectedRange().location ?? -1
            let lineOfCaret = ns.substring(to: max(0, min(caret, ns.length))).components(separatedBy: "\n").count - 1
            print("CHECK open at a task: caretOnLine=\(lineOfCaret) cleared=\(state.revealLine == nil)")
        }
        // 3b. Dates: the board by date, a date set from the board, and from the note's right-click menu.
        let savedGrouping = defaults.string(forKey: "taskGrouping")
        step(0.8) {
            if let other { store.toggleTask(other, line: 1) }          // Kitchen's tap is to do again
            if let other { store.setTaskDue(other, line: 1, to: store.calendar.startOfDay(for: store.now())) }
            if let epic, let view = editor(),
               let item = view.dueDateItem(forLineAt: ((view.string as NSString).range(of: "Order food")).location),
               let tomorrow = item.submenu?.items.dropFirst().first {
                print("CHECK due menu in the note: \(item.submenu?.items.map(\.title).filter { !$0.isEmpty }.map { $0.components(separatedBy: " — ").first ?? $0 } ?? [])")
                view.setDueFromMenu(tomorrow)
                let text = store.note(epic)?.text ?? ""
                let token = Tasks.dueToken(for: store.calendar.date(byAdding: .day, value: 1, to: store.now())!, calendar: store.calendar)
                print("CHECK date from the menu: \(text.contains("- [ ] Order food \(token)")) undo=\(view.undoManager?.undoMenuItemTitle ?? "-")")
                print("CHECK not a task, no menu: \(view.dueDateItem(forLineAt: 1) == nil)")
                if let again = view.dueDateItem(forLineAt: ((view.string as NSString).range(of: "Order food")).location),
                   let pick = again.submenu?.items.first(where: { $0.title == "Pick a Date…" }) {
                    print("CHECK the note's menu now offers: \(again.submenu?.items.last?.title ?? "-")")
                    view.pickDueDate(pick)
                }
            }
        }
        step(1.0) {
            let popover = NSApp.windows.first { $0.isVisible && String(describing: Swift.type(of: $0)).contains("Popover") }
            print("CHECK calendar from the note: \(popover != nil)")
            shot("t8b-note-calendar", window: popover)
            popover?.orderOut(nil)
            shot("t8-dates-in-note")
            defaults.set(TaskScope.all.rawValue, forKey: "taskScope")
            defaults.set(TaskGrouping.byDate.rawValue, forKey: "taskGrouping")
            state.filter = .tasks
        }
        step(1.5) {
            let today = store.calendar.startOfDay(for: store.now())
            let epics = store.library.notes.filter { !$0.isTrashed }.compactMap { note -> TaskBoardView.Epic? in
                let tasks = store.tasks(of: note).filter { !$0.done }
                return tasks.isEmpty ? nil : TaskBoardView.Epic(note: note, tasks: tasks, progress: store.taskProgress(of: note))
            }
            let sections = TaskBoardView.sections(of: epics, today: today, calendar: store.calendar)
            print("CHECK board by date: " + sections.map { "\($0.title)=\($0.tasks.map(\.task.text))" }.joined(separator: " "))
            shot("t9-board-by-date")
            // Click the first task's date (top right of the first section).
            panel.makeKeyAndOrderFront(nil)
            click(NSPoint(x: panel.frame.width - 48, y: panel.contentView!.bounds.height - 109), in: panel)
        }
        step(1.2) {
            let popover = NSApp.windows.contains { $0.isVisible && String(describing: Swift.type(of: $0)).contains("Popover") }
            print("CHECK date popover on the board: \(popover)")
            shot("t10-board-date-popover", window: NSApp.windows.first { $0.isVisible && String(describing: Swift.type(of: $0)).contains("Popover") })
            NSApp.windows.filter { String(describing: Swift.type(of: $0)).contains("Popover") }.forEach { $0.orderOut(nil) }
            if let savedGrouping { defaults.set(savedGrouping, forKey: "taskGrouping") } else { defaults.removeObject(forKey: "taskGrouping") }
            state.filter = .all
        }
        // 3c. Tables: build one, paste them in from other apps, copy one out.
        var tableNote: UUID?
        step(0.8) {
            tableNote = actions.newNote(text: "Table test\nIntro line")
            if let tableNote { state.selection = [tableNote] }
        }
        step(1.0) {
            guard let view = editor() else { print("CHECK table: no editor"); return }
            panel.makeKeyAndOrderFront(nil)
            view.window?.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
            view.applyFormat(.table)
            let selected = (view.string as NSString).substring(with: view.selectedRange())
            view.insertText("Name", replacementRange: view.selectedRange())
            view.insertTab(nil)
            view.insertText("Role", replacementRange: view.selectedRange())
            view.insertTab(nil)
            view.insertText("Since", replacementRange: view.selectedRange())
            view.insertTab(nil)                       // to the first row
            view.insertText("Ana", replacementRange: view.selectedRange())
            view.insertTab(nil)
            view.insertText("Designer", replacementRange: view.selectedRange())
            view.insertNewline(nil)                   // a new row under Ana's
            view.insertText("Bo", replacementRange: view.selectedRange())
            view.insertBacktab(nil)                   // back to the empty last cell of Ana's row
            view.insertBacktab(nil)                   // and to Designer
            let back = (view.string as NSString).substring(with: view.selectedRange())
            print("CHECK new table: firstSelected=\(selected) backTo=\(back)")
            let text = tableNote.flatMap { store.note($0)?.text } ?? ""
            print("CHECK table built: " + text.components(separatedBy: "\n").filter { $0.hasPrefix("|") }.joined(separator: " / "))
            // The Table menu: a column on the right.
            let at = (view.string as NSString).range(of: "Designer").location
            print("CHECK table menu: \(view.tableItem(at: at)?.submenu?.items.map(\.title).filter { !$0.isEmpty } ?? [])")
            view.editTable(.columnRight, at: at)
            view.insertText("Team", replacementRange: view.selectedRange())
            let rows = (tableNote.flatMap { store.note($0)?.text } ?? "").components(separatedBy: "\n")
            let header = rows.first { $0.hasPrefix("| Name") } ?? "", ana = rows.first { $0.hasPrefix("| Ana") } ?? ""
            print("CHECK column added: \(MarkdownTable.cells(of: header)) \(MarkdownTable.cells(of: ana))")
        }
        step(1.0) {
            // Typing in a cell, then leaving the table, lines it up again.
            guard let view = editor() else { return }
            view.setSelectedRange(NSMaxRange((view.string as NSString).range(of: "Bo")).asCaret)
            view.insertText(" Smith", replacementRange: view.selectedRange())
            view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: "Intro").location, length: 0))
            let rows = (tableNote.flatMap { store.note($0)?.text } ?? "").components(separatedBy: "\n").filter { $0.hasPrefix("|") }
            print("CHECK lined up after leaving: \(Set(rows.map { ($0 as NSString).length }).count == 1) \(rows.first { $0.contains("Bo Smith") } ?? "-")")
        }
        step(1.0) {
            shot("t11-table-built")
            guard let view = editor() else { return }
            // Paste HTML (as Claude, a browser or Excel copy it), then rich text (Word), then tabbed text.
            let board = NSPasteboard(name: NSPasteboard.Name("mynotes.check.\(UUID().uuidString)"))
            view.pasteSource = board
            view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
            view.insertText("\n\nFrom HTML:", replacementRange: view.selectedRange())
            board.clearContents()
            board.setString("<h2>Budget</h2><p>Total is <b>£4,800</b>, see <a href=\"https://example.com/b\">sheet</a>.</p><table><tr><th>Item</th><th>Cost</th></tr><tr><td>Venue</td><td>£3,000</td></tr><tr><td>Food</td><td>£1,800</td></tr></table><ul><li>Agreed</li><li>Paid</li></ul>", forType: .html)
            board.setString("Budget Total is £4,800", forType: .string)
            view.paste(nil)
            view.insertText("\n\nFrom Word:", replacementRange: view.selectedRange())
            board.clearContents()
            let word = PastedText.richCopy(ofMarkdown: "| Step | Owner |\n| --- | --- |\n| Draft | Luis |\n| Review | Fabrizio |")?.rtf ?? Data()
            board.setData(word, forType: .rtf)
            board.setString("Step Owner Draft Luis", forType: .string)
            view.paste(nil)
            view.insertText("\n\nFrom a spreadsheet:", replacementRange: view.selectedRange())
            board.clearContents()
            board.setString("Month\tSales\nJan\t10\nFeb\t12", forType: .string)
            view.paste(nil)
            view.insertText("\n\nPlain:", replacementRange: view.selectedRange())
            board.clearContents()
            board.setString("just words", forType: .string)
            view.paste(nil)
            view.pasteSource = .general
            let text = tableNote.flatMap { store.note($0)?.text } ?? ""
            print("CHECK pasted HTML: heading=\(text.contains("## Budget")) bold=\(text.contains("**£4,800**")) link=\(text.contains("[sheet](https://example.com/b)")) table=\(text.contains("| Venue | £3,000 |")) list=\(text.contains("- Agreed\n- Paid"))")
            print("CHECK pasted rich text: \(text.contains("| Review | Fabrizio |"))")
            print("CHECK pasted tabbed text: \(text.contains("| Jan   | 10    |"))  plain stays plain: \(text.contains("Plain:just words"))")
            // Copy the first table out.
            let ns = view.string as NSString
            let start = ns.range(of: "| Name").location
            let end = NSMaxRange(ns.range(of: "| Bo"))
            let lineEnd = NSMaxRange(ns.lineRange(for: NSRange(location: end, length: 0)))
            view.setSelectedRange(NSRange(location: start, length: lineEnd - start - 1))
            let out = NSPasteboard(name: NSPasteboard.Name("mynotes.check.out.\(UUID().uuidString)"))
            _ = view.writeSelection(to: out, types: [.string])
            let html = out.string(forType: .html) ?? ""
            print("CHECK copied out: types=\(out.types?.map(\.rawValue).filter { !$0.hasPrefix("app.") } ?? []) htmlTable=\(html.contains("<td>Ana</td>")) rtf=\(out.data(forType: .rtf) != nil) markdown=\(out.string(forType: .string)?.hasPrefix("| Name") ?? false)")
            view.setSelectedRange(NSRange(location: 0, length: 0))
            view.scrollRangeToVisible(NSRange(location: 0, length: 0))
        }
        step(1.0) {
            shot("t12-tables-pasted")
            state.showFormatted = true
        }
        step(1.5) {
            shot("t13-tables-formatted")
            state.showFormatted = false
        }
        // 3d. After Formatted, the note can still be edited: the table by clicking and typing, a card's comment too.
        step(1.0) {
            if let tableNote { _ = actions.add([.web("https://example.com/after", title: "After Formatted")], to: tableNote) }
        }
        // As you do it: click Formatted, click in the page, click Edit.
        func point(_ x: CGFloat, fromTop y: CGFloat) -> NSPoint { NSPoint(x: x, y: panel.contentView!.bounds.height - y) }
        func findSegment(_ title: String) -> NSPoint? {
            func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
            guard let content = panel.contentView else { return nil }
            for view in all(content) {
                if let seg = view as? NSSegmentedControl {
                    for i in 0..<seg.segmentCount where seg.label(forSegment: i) == title {
                        var x: CGFloat = 0
                        for j in 0..<i { x += seg.width(forSegment: j) > 0 ? seg.width(forSegment: j) : seg.bounds.width / CGFloat(seg.segmentCount) }
                        let w = seg.width(forSegment: i) > 0 ? seg.width(forSegment: i) : seg.bounds.width / CGFloat(seg.segmentCount)
                        return seg.convert(NSPoint(x: x + w / 2, y: seg.bounds.midY), to: nil)
                    }
                }
            }
            return nil
        }
        step(1.0) {
            if let at = findSegment("Formatted") { click(at, in: panel) } else { print("CHECK Formatted button: not found") }
        }
        step(1.5) {
            print("CHECK clicked Formatted: \(state.showFormatted)")
            click(point(panel.frame.width - 300, fromTop: 300), in: panel)       // in the page
        }
        step(0.8) {
            if let at = findSegment("Edit") { click(at, in: panel) } else { print("CHECK Edit button: not found") }
        }
        step(1.2) {
            print("CHECK clicked Edit: editing=\(!state.showFormatted) cursor in the note=\(panel.firstResponder is NoteNSTextView)")
            guard let view = editor(), let layout = view.layoutManager, let container = view.textContainer else { print("CHECK edit after Formatted: no editor"); return }
            let at = (view.string as NSString).range(of: "Designer")
            view.scrollRangeToVisible(at)
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: at.location + 3, length: 1), actualCharacterRange: nil)
            let rect = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            click(view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil), in: panel)
        }
        step(0.8) {
            key("Q", 12)
        }
        step(0.8) {
            // The Q lands in Designer, next to where the click was.
            let row = (tableNote.flatMap { store.note($0)?.text } ?? "").components(separatedBy: "\n").first { $0.contains("| Ana") } ?? ""
            print("CHECK typed in the table after Formatted: \(row.contains("Q") && row.replacingOccurrences(of: "Q", with: "").contains("Designer"))")
            // The card's comment box.
            guard let view = editor() else { return }
            func boxes(_ v: NSView) -> [NSTextView] {
                ((v as? NSTextView).map { [$0] } ?? []) + v.subviews.flatMap(boxes)
            }
            if let comment = boxes(view).first(where: { !($0 is NoteNSTextView) && $0.isEditable }) {
                comment.scrollToVisible(comment.bounds)
                click(comment.convert(NSPoint(x: 20, y: comment.bounds.midY), to: nil), in: panel)
            } else {
                print("CHECK comment box after Formatted: not found")
            }
        }
        step(0.8) {
            key("K", 40)
        }
        step(0.8) {
            let comment = tableNote.flatMap { store.note($0)?.references.first { $0.title == "After Formatted" } }
            print("CHECK typed in a comment after Formatted: \(comment?.comment == "K")")
            shot("t14-edit-after-formatted")
        }
        // 4. Focused search.
        step(0.5) {
            func titles(_ search: String) -> [String] { store.notes(filter: .all, search: search).map(\.title) }
            print("CHECK search anywhere: \(titles("invoice"))")
            print("CHECK search title: \(titles("title:invoice"))  body: \(titles("body:invoice"))  date:today=\(titles("date:today").count) date:last-year=\(titles("date:last-year").count)")
            print("CHECK search tasks: open=\(titles("task:open")) overdue=\(titles("task:overdue")) due:week=\(titles("due:20/12"))")
            state.search = "body:invoice"
        }
        step(1.2) {
            shot("t4-search-body")
            state.search = "task:open"
        }
        step(1.2) {
            shot("t5-search-tasks")
            state.search = "date:soon"
        }
        step(1.0) {
            shot("t6-search-problem")
            state.search = ""
            actions.showHelp(at: "AI agents on this Mac")
        }
        step(1.5) {
            let view = editor()
            let ns = (view?.string ?? "") as NSString
            let caret = min(view?.selectedRange().location ?? 0, ns.length)
            let line = ns.substring(with: ns.lineRange(for: NSRange(location: max(0, caret - 1), length: 0)))
            print("CHECK help at the agents section: \(line.trimmingCharacters(in: .whitespacesAndNewlines))")
            shot("t7-help-agents")
            if let savedScope { defaults.set(savedScope, forKey: "taskScope") } else { defaults.removeObject(forKey: "taskScope") }
            if let savedPlace { defaults.set(savedPlace, forKey: "panelPlace") } else { defaults.removeObject(forKey: "panelPlace") }
        }
        step(0.5) { NSApp.terminate(nil) }
        runInTurn(steps)
    }

    /// Search, as it shows in the panel: what is found, the line shown for it, the marks in the note.
    /// Run with MYNOTES_CHECK_SEARCH set.
    static func runSearchCheck(out: URL, panelController: PanelController, state: AppState, store: NotesStore, actions: AppActions) {
        let panel = panelController.panel
        var steps: [(delay: TimeInterval, run: () -> Void)] = []
        func step(_ delay: TimeInterval, _ run: @escaping () -> Void) { steps.append((delay, run)) }
        func titles(_ search: String, _ filter: NoteFilter = .all) -> [String] {
            store.notes(filter: filter, search: search).map(\.title)
        }
        func editor() -> NoteNSTextView? {
            func find(_ view: NSView) -> NoteNSTextView? {
                (view as? NoteNSTextView) ?? view.subviews.lazy.compactMap(find).first
            }
            return panel.contentView.flatMap(find)
        }
        /// How many stretches of the note are marked, and whether the first is on show.
        func marks() -> String {
            guard let view = editor(), let layout = view.layoutManager else { return "no editor" }
            let length = (view.string as NSString).length
            var count = 0
            var first: NSRange?
            var at = 0
            while at < length {
                var range = NSRange()
                let colour = layout.temporaryAttribute(.backgroundColor, atCharacterIndex: at, effectiveRange: &range)
                if colour != nil { count += 1; if first == nil { first = range } }
                at = max(NSMaxRange(range), at + 1)
            }
            var visible = false
            if let first, let container = view.textContainer {
                let glyphs = layout.glyphRange(forCharacterRange: first, actualCharacterRange: nil)
                let box = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
                visible = view.visibleRect.intersects(box)
            }
            return "marked=\(count) firstOnShow=\(visible)"
        }
        var long: UUID?
        var work: UUID?
        step(1.0) {
            state.pinned = true
            state.sidebarVisible = true
            panelController.show()
            work = actions.topicID(named: "Work")
            let filler = (1...60).map { "Line \($0) of ordinary writing about nothing in particular." }.joined(separator: "\n")
            long = actions.newNote(text: "Quarterly planning\n\(filler)\nThe budget for the Zürich offsite is approved.\nMore lines after it.")
            _ = actions.newNote(text: "Zurich travel\nFlights and hotel for the trip.")
            _ = actions.newNote(
                text: "Reading list\nThings to look at later.",
                references: [Reference(kind: .web, title: "Swift concurrency guide", location: "https://example.com/concurrency", comment: "Read the part about actors\nbefore the offsite")]
            )
            let shopping = actions.newNote(text: "Shopping\nMilk, bread, coffee.")
            if let work { store.assignTopic(work, to: [shopping]) }
        }
        step(0.8) {
            print("CHECK search title: \(titles("zurich"))  (title match first, accents ignored)")
            print("CHECK search body: \(titles("budget approved"))")
            print("CHECK search card title: \(titles("concurrency guide"))  card comment: \(titles("actors"))  card address: \(titles("example.com"))")
            print("CHECK search topic name: \(titles("work"))  nothing: \(titles("xyzzy"))")
            state.filter = .all
            state.search = "offsite"
        }
        step(1.2) {
            Snapshotter.capture(panel.contentView, to: out.appendingPathComponent("s1-search-offsite.png"))
            let found = store.notes(filter: .all, search: state.search)
            let lines = found.map { "\($0.title): [\($0.searchMatch(words: SearchText.words(state.search)).map { "\($0.place) \"\($0.line)\"" } ?? "-")]" }
            print("CHECK rows for \"offsite\": \(lines)")
            if let long { state.selection = [long] }
        }
        step(1.5) {
            print("CHECK open a found note: \(marks())")
            Snapshotter.capture(panel.contentView, to: out.appendingPathComponent("s2-found-note.png"))
            state.search = "ordinary"
        }
        step(1.0) {
            print("CHECK change the search: \(marks())")
            state.search = ""
        }
        step(0.8) {
            print("CHECK clear the search: \(marks())")
            state.search = "actors"
            state.selection = Set(store.notes(filter: .all, search: "actors").prefix(1).map(\.id))
        }
        step(1.5) {
            Snapshotter.capture(panel.contentView, to: out.appendingPathComponent("s3-found-in-card.png"))
            // Searching inside one topic says how many more there are elsewhere.
            if let work { state.filter = .topic(work) }
            state.search = "zurich"
        }
        step(1.2) {
            print("CHECK search inside a topic: here=\(titles("zurich", state.filter).count) inAllNotes=\(titles("zurich").count)")
            Snapshotter.capture(panel.contentView, to: out.appendingPathComponent("s4-none-here.png"))
            state.search = ""
            state.filter = .all
            // An email dragged out of Mail arrives as Mail's link to it, with the subject as its name.
            state.selection = Set(store.notes(filter: .all, search: "shopping").prefix(1).map(\.id))
        }
        step(1.2) {
            let board = pasteboard(link: ("message:%3CCAF123.456@mail.example.com%3E", "Invoice for March"))
            let kinds = Incoming.items(from: board, plainText: false).map { item -> String in
                if case .email(let link, let title) = item { return "email \(title ?? "-") \(link)" }
                return "not an email"
            }
            let took = editor()?.takeIncoming(from: board) ?? false
            let typed = pasteboard(text: "message:%3CSECOND@mail.example.com%3E")
            let tookTyped = editor()?.takeIncoming(from: typed) ?? false
            print("CHECK email from Mail: read=\(kinds) taken=\(took) pastedLinkTaken=\(tookTyped)")
        }
        step(1.5) {
            let note = state.selection.first.flatMap { store.note($0) }
            let cards = note?.references.map { "\($0.kind.rawValue) \"\($0.title)\" \($0.location)" } ?? []
            let opens = note?.references.first.map { ReferenceFactory.resolve($0).url?.scheme ?? "-" } ?? "-"
            print("CHECK email cards: \(cards) opensWith=\(opens) foundBySubject=\(titles("invoice march")) cardsInText=\(editor()?.textStorage.map { storage in var n = 0; storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { v, _, _ in if v is ReferenceAttachment { n += 1 } }; return n } ?? -1)")
            Snapshotter.capture(panel.contentView, to: out.appendingPathComponent("s5-email-card.png"))
            let read = MailSelection.parse("ABC.1@mail.example.com\tInvoice for March\tAda Lovelace <ada@example.com>\nXYZ@x\t\tbilling@example.com\n")
            print("CHECK emails read from Mail: \(read.map { "\($0.title) → \(ReferenceFactory.messageLink(id: $0.id) ?? "-")" })")
        }
        step(0.5) { NSApp.terminate(nil) }
        runInTurn(steps)
    }

    static func run(out: URL, panelController: PanelController, documents: OpenFiles, state: AppState, store: NotesStore, actions: AppActions) {
        let panel = panelController.panel
        // Pane sizes are remembered between runs; put back whatever was there when the check ends.
        let sizes = (state.sidebarWidth, state.listWidth, state.referencesHeight)
        var steps: [(delay: TimeInterval, run: () -> Void)] = []
        func step(_ delay: TimeInterval, _ run: @escaping () -> Void) { steps.append((delay, run)) }
        func shot(_ name: String) { Snapshotter.capture(panel.contentView, to: out.appendingPathComponent(name + ".png")) }
        var editor: NoteNSTextView? { find(NoteNSTextView.self, in: panel.contentView) }

        // A picture and a text file to point at.
        let files = out.appendingPathComponent("files", isDirectory: true)
        try? FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let picture = files.appendingPathComponent("diagram.png")
        let image = NSImage(size: NSSize(width: 320, height: 200), flipped: false) { rect in
            NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: rect, angle: 30)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: 110, y: 50, width: 100, height: 100)).fill()
            return true
        }
        if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
            try? rep.representation(using: .png, properties: [:])?.write(to: picture)
        }
        let script = files.appendingPathComponent("tool.py")
        try? "print('hello')\n".write(to: script, atomically: true, encoding: .utf8)

        let work = store.addGroup(name: "Work")
        let personal = store.addGroup(name: "Personal")
        let cortex = store.addTopic(name: "Cortex", groupID: work)
        let ideas = store.addTopic(name: "Ideas")
        store.setTopicColor(cortex, .blue)
        let main = store.createNote(text: """
            Menu bar note apps

            ## What matters
            - quick capture from **any** app
            - references with *comments*
            - [x] disappearing notes

            Run `swift test` before shipping. ~~Old idea~~

            > Keep it small.
            """)
        store.assignTopic(cortex, to: [main])
        store.assignTopic(ideas, to: [main])
        store.assignGroup(personal, to: [main])
        store.setColor([main], .orange)
        let json = store.createNote(text: #"{"name":"MyNotes","tags":["a","b"],"nested":{"ok":true}}"#)
        store.setColor([json], .green)

        step(0.5) {
            state.pinned = true
            panelController.show()
            state.selection = [main]
        }
        step(1.0) {
            print("CHECK editor class: \(editor.map { String(describing: Swift.type(of: $0)) } ?? "not found") dropsOnIcon=\(panelController.acceptsDropsOnIcon)")
            print("CHECK several topics: topicFilters=\([cortex, ideas].map { store.notes(filter: .topic($0)).contains { $0.id == main } }) groups(work via topic, personal direct)=\([work, personal].map { store.notes(filter: .group($0)).contains { $0.id == main } }) label=\"\(EditorView.filedUnder(store.note(main)!, in: store))\"")
            // 1. Paste a web address copied from the address bar.
            let took = editor?.takeIncoming(from: pasteboard(text: "https://example.com/first-page")) ?? false
            print("CHECK paste link: taken=\(took) references=\(store.note(main)?.references.map(\.location) ?? []) noteTextChanged=\(store.note(main)?.text.contains("example.com") ?? false)")
        }
        step(0.9) {
            print("CHECK after paste: keyboard is in \(responder(panel)) panelIsKey=\(panel.isKeyWindow)")
            type("typed straight after pasting", into: panel)
        }
        step(0.5) {
            // Return starts a new line in the comments; ⌘Return goes back to the note.
            type("\r", into: panel, keyCode: 36)
            type("second line", into: panel)
        }
        step(0.5) {
            print("CHECK comment: \(String(reflecting: store.note(main)?.references.first?.comment ?? "<none>"))")
            type("\r", into: panel, keyCode: 36, modifiers: .command)
        }
        step(0.6) {
            print("CHECK after ⌘Return: keyboard is in \(responder(panel))")
            // 2. More than one website: two addresses at once, then a link copied with its title, then a repeat.
            _ = editor?.takeIncoming(from: pasteboard(text: "https://example.org/second\nwww.example.net/third"))
            _ = editor?.takeIncoming(from: pasteboard(link: ("https://example.com/titled", "A Page With a Title")))
            _ = editor?.takeIncoming(from: pasteboard(text: "https://example.com/first-page"))
            let refs = store.note(main)?.references ?? []
            print("CHECK several websites: \(refs.count) references, titled=\(refs.contains { $0.title == "A Page With a Title" }), repeat ignored=\(refs.filter { $0.location == "https://example.com/first-page" }.count == 1)")
            // Ordinary text must still paste as text.
            let plain = editor?.takeIncoming(from: pasteboard(text: "see https://example.com for details")) ?? true
            print("CHECK ordinary text is left alone: taken=\(plain)")
        }
        step(0.6) {
            // 3. Drop a picture and a folder on the note text.
            let drag = FakeDrag(pasteboard(files: [picture, files]))
            let entered = editor?.draggingEntered(drag) ?? []
            let dropped = editor?.performDragOperation(drag) ?? false
            let refs = store.note(main)?.references ?? []
            print("CHECK drop on note: accepts=\(entered == .copy) dropped=\(dropped) kinds=\(refs.suffix(2).map { "\($0.kind.rawValue):\($0.title)" })")
        }
        step(1.5) {
            print("CHECK after drop: keyboard is in \(responder(panel))")
            shot("f1-note-with-references")
            // 4. Formatting buttons.
            if let editor {
                let ns = editor.string as NSString
                editor.setSelectedRange(ns.range(of: "quick capture"))
                editor.applyFormat(.bold)
                editor.setSelectedRange(ns.range(of: "Keep it small."))
            }
        }
        step(0.4) {
            editor?.applyFormat(.heading)
            let text = store.note(main)?.text ?? ""
            print("CHECK formatting: bold=\(text.contains("**quick capture**")) heading=\(text.contains("# > Keep it small.") || text.contains("# Keep it small."))")
            editor?.undoManager?.undo()
            state.showFormatted = true
        }
        step(2.0) {
            shot("f2-formatted")
            if let web = Snapshotter.findWebView(in: panel.contentView) {
                web.takeSnapshot(with: nil) { image, _ in
                    guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
                    try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("f2-formatted-page.png"))
                }
            }
            state.selection = [json]
        }
        step(1.5) {
            if let web = Snapshotter.findWebView(in: panel.contentView) {
                web.takeSnapshot(with: nil) { image, _ in
                    guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
                    try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("f3-json-page.png"))
                }
            }
        }
        // 4b. References sit in the text, where they were pasted.
        step(0.6) {
            state.showFormatted = false
            state.selection = [main]
        }
        step(1.2) {
            guard let editor else { print("CHECK cards: no editor"); return }
            let refs = store.note(main)?.references ?? []
            print("CHECK cards: references=\(refs.count) cardsInText=\(editor.cardIDs.count) cardViews=\(editor.cardFrames.count) allInsideTheText=\(editor.cardFrames.values.allSatisfy { $0.height > 30 && $0.maxY <= editor.bounds.maxY + 1 })")

            // A folder's path copied as text, pasted under a heading in the middle of the note.
            let ns = editor.string as NSString
            let heading = ns.range(of: "## What matters")
            editor.setSelectedRange(NSRange(location: NSMaxRange(heading), length: 0))
            let took = editor.takeIncoming(from: pasteboard(text: files.path))
            let note = store.note(main)
            let folder = note?.references.last
            let text = note?.text ?? ""
            let placedUnderHeading = folder.map { text.contains("## What matters\n" + ReferenceMarks.mark($0.id) + "\n") } ?? false
            print("CHECK paste a folder's path: taken=\(took) kind=\(folder?.kind.rawValue ?? "-") title=\(folder?.title ?? "-") placedUnderHeading=\(placedUnderHeading) marks=\(ReferenceMarks.ids(in: text).count)/\(note?.references.count ?? 0)")
            print("CHECK title and search ignore marks: title=\"\(note?.title ?? "")\" foundByMarkText=\(store.notes(filter: .all, search: "ref:").contains { $0.id == main })")
        }
        step(0.8) {
            guard let editor else { return }
            // A screenshot on the clipboard: a picture and nothing else.
            let shotBoard = NSPasteboard.withUniqueName()
            shotBoard.clearContents()
            shotBoard.setData(try? Data(contentsOf: picture), forType: .png)
            editor.pasteSource = shotBoard
            let item = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
            let enabled = editor.validateUserInterfaceItem(item)
            let before = store.note(main)?.references.count ?? 0
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            editor.paste(nil)
            let added = store.note(main)?.references.last
            let saved = added.map { FileManager.default.fileExists(atPath: $0.location) && $0.location.contains("/Attachments/") } ?? false
            print("CHECK paste a picture: pasteEnabled=\(enabled) added=\((store.note(main)?.references.count ?? 0) - before) savedInAttachments=\(saved) name=\(added?.title ?? "-")")

            // A picture copied from a web page comes with its address: still the picture.
            let webBoard = NSPasteboard.withUniqueName()
            webBoard.clearContents()
            webBoard.setData(try? Data(contentsOf: picture), forType: .png)
            webBoard.setString("https://example.com/images/diagram.png", forType: .string)
            let kinds = Incoming.items(from: webBoard, plainText: true, images: true).map { item -> String in
                if case .file(let url) = item { return "picture file \(url.pathExtension)" }
                return "link"
            }
            // Copied text that carries a picture of itself stays text.
            let textBoard = NSPasteboard.withUniqueName()
            textBoard.clearContents()
            textBoard.setData(try? Data(contentsOf: picture), forType: .png)
            textBoard.setString("Quarterly totals\t42", forType: .string)
            print("CHECK picture with its address: \(kinds) textWithPicture=\(Incoming.items(from: textBoard, plainText: true, images: true).count) items")
            editor.pasteSource = .general
        }
        step(1.2) {
            shot("f1b-cards-in-text")
            guard let editor, let last = store.note(main)?.references.last else { return }
            let before = store.note(main)?.references.count ?? 0
            editor.removeCard(last.id)
            let after = store.note(main)?.references.count ?? 0
            editor.undoManager?.undo()
            let undone = store.note(main)?.references.count ?? 0
            print("CHECK remove a card: \(before) → \(after), after Undo \(undone), cardBack=\(editor.cardIDs.contains(last.id))")

            // Cut a card and paste it at the top: it moves.
            if let first = editor.cardIDs.first, let at = (editor.string as NSString).range(of: "\u{FFFC}").location as Int?, at != NSNotFound {
                let board = NSPasteboard.withUniqueName()
                editor.setSelectedRange(NSRange(location: at, length: 1))
                _ = editor.writeSelection(to: board, types: [.string])
                let readable = board.string(forType: .string) ?? ""
                editor.pasteSource = board
                editor.delete(nil)
                let gone = !(store.note(main)?.references.contains { $0.id == first } ?? true)
                editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                editor.paste(nil)
                let back = store.note(main)?.references.contains { $0.id == first } ?? false
                print("CHECK cut and paste a card: otherAppsGet=\"\(readable.prefix(60))\" goneAfterCut=\(gone) backAfterPaste=\(back) nowLast=\(editor.cardIDs.last == first)")
                editor.pasteSource = .general
            }
        }
        var heights: [UUID: CGFloat] = [:]
        var textBeforeMove = ""
        var textBeforeTyping = ""
        var referencesBeforeTyping = 0
        step(0.8) {
            shot("f1c-after-moving-a-card")
            guard let editor, let note = store.note(main), let last = editor.cardIDs.last else { return }
            // Drag a card to another line: here, the last card to just under the title.
            let ns = editor.string as NSString
            let underTitle = NSMaxRange(ns.lineRange(for: NSRange(location: 0, length: 0)))
            let before = note.text
            editor.moveCard(last, toLineStartAt: underTitle)
            let moved = store.note(main)
            let secondLine = moved?.text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().first.map(String.init) ?? ""
            print("CHECK move a card up: nowUnderTitle=\(secondLine == ReferenceMarks.mark(last)) references=\(note.references.count)→\(moved?.references.count ?? -1) title=\"\(moved?.title ?? "")\" firstCard=\(editor.cardIDs.first == last)")
            // Where a drop lands: the top half of a line goes in front of it, below everything goes to the end.
            let top = editor.lineStart(forDropAt: NSPoint(x: 40, y: 2))
            let bottom = editor.lineStart(forDropAt: NSPoint(x: 40, y: editor.bounds.maxY + 50))
            print("CHECK drop positions: top→\(top) belowEverything→\(bottom == (editor.string as NSString).length)")
            textBeforeMove = before
        }
        step(0.5) {
            guard let editor, let last = editor.cardIDs.first else { return }
            // Undo puts it back where it was; then it is moved down by hand again.
            editor.undoManager?.undo()
            print("CHECK undo the move: lastAgain=\(editor.cardIDs.last == last) references=\(store.note(main)?.references.count ?? -1) sameTextAsBefore=\(store.note(main)?.text == textBeforeMove)")
            editor.undoManager?.redo()
            editor.moveCard(last, toLineStartAt: (editor.string as NSString).length)
            print("CHECK redo, then move it down: lastAgain=\(editor.cardIDs.last == last) references=\(store.note(main)?.references.count ?? -1)")
        }
        step(0.5) {
            heights = editor?.cardFrames.mapValues(\.height) ?? [:]
        }
        var pictureRef: UUID?
        var webRef: UUID?
        step(0.8) {
            guard let note = store.note(main) else { return }
            // Make a picture smaller, and give a link four lines of comments.
            pictureRef = note.references.first { $0.title == "diagram.png" }?.id
            webRef = note.references.first { $0.location == "https://example.org/second" }?.id
            if let pictureRef { store.updateReference(noteID: main, refID: pictureRef, touch: false) { $0.displayWidth = 90 } }
            if let webRef { store.updateReference(noteID: main, refID: webRef) { $0.comment = "one\ntwo\nthree\nfour" } }
        }
        step(1.0) {
            guard let editor, let pictureRef, let webRef else { print("CHECK resize: references not found"); return }
            let now = editor.cardFrames.mapValues(\.height)
            print("CHECK resize a picture: cardHeight \(Int(heights[pictureRef] ?? 0)) → \(Int(now[pictureRef] ?? 0)) keptOnDisk=\(store.note(main)?.references.first { $0.id == pictureRef }?.displayWidth ?? 0)")
            print("CHECK more comment lines: cardHeight \(Int(heights[webRef] ?? 0)) → \(Int(now[webRef] ?? 0))")
            if let range = Optional((editor.string as NSString).range(of: "\u{FFFC}")), range.location != NSNotFound { editor.scrollRangeToVisible(range) }
        }
        // Typing with cards in the note, then Undo: the typing goes, and nothing else does.
        step(0.5) {
            guard let editor else { return }
            panel.makeFirstResponder(editor)
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            textBeforeTyping = editor.string
            referencesBeforeTyping = store.note(main)?.references.count ?? -1
            type("xyz", into: panel)
        }
        step(0.5) {
            guard let editor else { return }
            let typed = editor.string.hasSuffix("xyz")
            var undos = 0
            while editor.string != textBeforeTyping, undos < 5, editor.undoManager?.canUndo == true {
                editor.undoManager?.undo()
                undos += 1
            }
            print("CHECK type then undo: typed=\(typed) backAfterUndos=\(undos) sameText=\(editor.string == textBeforeTyping) references=\(referencesBeforeTyping)→\(store.note(main)?.references.count ?? -1) cards=\(editor.cardIDs.count)")
        }
        // The same move with the mouse: press the second card's handle, drag above the first card, let go.
        var orderBeforeDrag: [UUID] = []
        var panelWasKeyForDrag = false
        step(0.5) {
            guard let editor, editor.cardIDs.count > 1 else { return }
            if let range = Optional((editor.string as NSString).range(of: "\u{FFFC}")), range.location != NSNotFound { editor.scrollRangeToVisible(range) }
        }
        step(0.5) {
            guard let editor, editor.cardIDs.count > 1 else { return }
            orderBeforeDrag = editor.cardIDs
            let frames = editor.cardFrames
            guard let first = frames[orderBeforeDrag[0]], let second = frames[orderBeforeDrag[1]] else { return }
            let from = editor.convert(NSPoint(x: second.maxX - 18, y: second.minY + 16), to: nil)
            let to = editor.convert(NSPoint(x: second.maxX - 18, y: first.minY + 6), to: nil)
            // A click on a panel that is not in front only brings it forward, so make sure it is.
            if !panel.isKeyWindow { panel.makeKeyAndOrderFront(nil) }
            panelWasKeyForDrag = panel.isKeyWindow
            drag(from: from, to: to, in: panel)
        }
        step(1.0) {
            guard let editor, orderBeforeDrag.count > 1 else { return }
            let now = editor.cardIDs
            print("CHECK drag a card by its handle: secondIsNowFirst=\(now.first == orderBeforeDrag[1]) firstIsNowSecond=\(now.count > 1 && now[1] == orderBeforeDrag[0]) references=\(store.note(main)?.references.count ?? -1) cards=\(now.count) panelInFront=\(panelWasKeyForDrag)")
            guard now != orderBeforeDrag else { return }
            editor.undoManager?.undo()
            print("CHECK undo the drag: orderBack=\(editor.cardIDs == orderBeforeDrag)")
            if let pictureRef, let found = editor.cardFrames[pictureRef] { editor.scrollToVisible(found.insetBy(dx: 0, dy: -20)) }
        }
        step(0.6) { shot("f1e-picture-card") }
        // Resizing with the mouse: press the corner handle of the picture (now 90 wide) and drag 60 to the right.
        var heightBeforeResize: CGFloat = 0
        step(0.3) {
            guard let editor, let pictureRef, let card = editor.cardFrames[pictureRef] else { return }
            heightBeforeResize = card.height
            let from = editor.convert(NSPoint(x: card.minX + 82, y: card.minY + 47), to: nil)
            drag(from: from, to: NSPoint(x: from.x + 60, y: from.y - 20), in: panel)
        }
        step(1.0) {
            guard let editor, let pictureRef else { return }
            let width = store.note(main)?.references.first { $0.id == pictureRef }?.displayWidth
            print("CHECK resize a picture with the mouse: width 90 → \(width.map { String(Int($0)) } ?? "nil") cardHeight \(Int(heightBeforeResize)) → \(Int(editor.cardFrames[pictureRef]?.height ?? 0))")
            shot("f1f-picture-resized")
        }
        step(6.0) { MainActor.assumeIsolated {
            let previews = (store.note(main)?.references ?? []).filter { $0.kind == .web }.map { ref -> String in
                let image = LinkPreviews.shared.cached(for: ref.location)
                return "\(ref.location.replacingOccurrences(of: "https://", with: "")): \(image.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "none")"
            }
            print("CHECK link previews: \(previews)")
            print("CHECK page's own preview picture: \(LinkPreviews.pictureAddress(in: "<head><meta content='https://cdn.example/p.png' property=\"og:image\"><meta name=\"twitter:image\" content=\"x\"></head>") ?? "none")")
            shot("f1d-moved-resized-previews")
        } }
        var inWork: UUID?
        step(0.8) {
            state.showFormatted = false
            // 5. A note made while looking at a group belongs to that group only.
            state.filter = .group(work)
            inWork = actions.newNote(text: "Made inside Work")
        }
        step(0.8) {
            let id = inWork ?? UUID()
            print("CHECK new note in a group: inWork=\(store.notes(filter: .group(work)).contains { $0.id == id }) inPersonal=\(store.notes(filter: .group(personal)).contains { $0.id == id }) noTopic=\(store.notes(filter: .unfiled).contains { $0.id == id })")
            state.filter = .all
            // 6. Opening a picture starts a note about it; a Python file goes to the reader.
            print("CHECK routing: picture opensInReader=\(AppActions.opensInReader(picture)) python opensInReader=\(AppActions.opensInReader(script))")
            actions.openFile(picture)
        }
        step(1.2) {
            let newest = store.notes(filter: .all, sort: .created).first
            print("CHECK open picture: note \"\(newest?.title ?? "<none>")\" references=\(newest?.references.map(\.title) ?? []) keyboard is in \(responder(panel))")
            shot("f4-picture-note")
        }
        // 7. Encryption. The password is first set the way you would: through the dialog.
        var dialogResult: Bool?
        step(0.3) {
            print("CHECK password dialog: starting, hasVault=\(store.hasVault) appActive=\(NSApp.isActive)")
            // Started from the run loop, so that the later steps still run while the dialog is up.
            RunLoop.main.perform(inModes: [.common]) { dialogResult = actions.ensureUnlocked() }
        }
        func press(_ text: String, _ code: UInt16 = 0, in window: NSWindow) {
            if let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code) { NSApp.sendEvent(event) }
        }
        func write(_ text: String, in window: NSWindow) { for ch in text { press(String(ch), in: window) } }
        func describe(_ prompt: PasswordPrompt) -> String {
            "lengths=\(prompt.values.map(\.count)) match=\(prompt.matches.map { String($0) } ?? "nothing to compare") buttonWorks=\(prompt.ready)"
        }
        step(2.0) {
            guard let prompt = PasswordPrompt.current, let dialog = prompt.window else { print("CHECK password dialog: NOT SHOWN"); return }
            print("CHECK password dialog: visible=\(dialog.isVisible) key=\(dialog.isKeyWindow) abovePanel=\(dialog.level.rawValue > panel.level.rawValue) fields=\(prompt.labels)")
            // The password, Tab, then a repeat with a slip in it. Return must not accept that.
            write("check password", in: dialog)
            print("CHECK password dialog, first field typed: \(describe(prompt))")
            press("\t", 48, in: dialog)
            write("check passwrd", in: dialog)
            print("CHECK password dialog, repeat with a slip: \(describe(prompt))")
            press("\r", 36, in: dialog)
        }
        step(0.6) {
            guard let prompt = PasswordPrompt.current, let dialog = prompt.window else { print("CHECK password dialog: closed on a mismatch"); return }
            print("CHECK password dialog after Return on the slip: stillOpen=true \(describe(prompt))")
            Snapshotter.capture(dialog.contentView, to: out.appendingPathComponent("f15-password-different.png"))
            // Return left the repeat selected, so typing it again replaces it.
            write("check password", in: dialog)
            print("CHECK password dialog, repeat put right: \(describe(prompt))")
            // Show what was typed: the text stays, and typing carries on in the same field.
            prompt.setShowsText(true)
        }
        step(0.6) {
            guard let prompt = PasswordPrompt.current, let dialog = prompt.window else { return }
            Snapshotter.capture(dialog.contentView, to: out.appendingPathComponent("f16-password-match.png"))
            let editing = (dialog.firstResponder as? NSTextView)?.string
            print("CHECK password dialog, shown as text: \(describe(prompt)) cursorStillInRepeat=\(editing == prompt.values[1])")
            press("\r", 36, in: dialog)
        }
        step(1.2) {
            print("CHECK password set: result=\(dialogResult.map { String($0) } ?? "still open") hasVault=\(store.hasVault) unlocked=\(store.isUnlocked) dialogGone=\(PasswordPrompt.current == nil)")
            // Lock, then unlock through the dialog: first a wrong password, then the right one.
            store.lock()
            dialogResult = nil
            RunLoop.main.perform(inModes: [.common]) { dialogResult = actions.unlockWithPrompt() }
        }
        step(2.0) {
            guard let prompt = PasswordPrompt.current, let dialog = prompt.window else { print("CHECK unlock dialog: NOT SHOWN"); return }
            write("not the password", in: dialog)
            press("\r", 36, in: dialog)
        }
        step(1.5) {
            guard let prompt = PasswordPrompt.current, let dialog = prompt.window else { print("CHECK unlock dialog: gone after a wrong password, unlocked=\(store.isUnlocked)"); return }
            print("CHECK unlock dialog after a wrong password: unlocked=\(store.isUnlocked) says=\"\(prompt.problem)\" fieldsEmpty=\(prompt.values.allSatisfy(\.isEmpty))")
            Snapshotter.capture(dialog.contentView, to: out.appendingPathComponent("f17-unlock-wrong.png"))
            write("check password", in: dialog)
            press("\r", 36, in: dialog)
        }
        step(1.5) {
            print("CHECK unlock dialog with the right password: result=\(dialogResult.map { String($0) } ?? "still open") unlocked=\(store.isUnlocked) dialogGone=\(PasswordPrompt.current == nil)")
            PasswordPrompt.current?.finish(accept: false)
        }
        step(0.5) {
            let start = Date()
            let made = store.hasVault ? store.isUnlocked : store.createVault(password: "check password")
            let seconds = Date().timeIntervalSince(start)
            let count = store.encrypt([main])
            store.flush()
            let saved = (try? String(contentsOf: store.fileURL, encoding: .utf8)) ?? ""
            print("CHECK encrypt: vault=\(made) in \(String(format: "%.2f", seconds))s encrypted=\(count) fileLeaksText=\(saved.contains("quick capture") || saved.contains("example.com/first-page")) stillReadableHere=\(store.note(main)?.title ?? "")")
            state.selection = [main]
        }
        step(0.8) {
            shot("f5-encrypted-open")
            store.lock()
        }
        step(0.8) {
            print("CHECK locked: title=\"\(store.note(main)?.title ?? "")\" text=\"\(store.note(main)?.text ?? "")\" wrongPassword=\(store.unlock(password: "nope"))")
            shot("f6-locked")
            let start = Date()
            let ok = store.unlock(password: "check password")
            print("CHECK unlock: ok=\(ok) in \(String(format: "%.2f", Date().timeIntervalSince(start)))s references=\(store.note(main)?.references.count ?? 0) comment=\"\(store.note(main)?.references.first?.comment ?? "")\"")
            // 8. Wider columns.
            state.sidebarWidth = 260
            state.listWidth = 240
            state.referencesHeight = 150
        }
        step(0.8) {
            shot("f7-resized")
            // 9. A drag arriving at the menu bar icon opens the panel; dropping there starts a note.
            state.pinned = false
            panelController.close()
            state.pinned = true
            let drag = FakeDrag(pasteboard(link: ("https://example.com/dropped-on-icon", "Dropped on the Icon")))
            let entered = panelController.statusDropTarget.draggingEntered(drag)
            let visible = panelController.isVisible
            let dropped = panelController.statusDropTarget.performDragOperation(drag)
            print("CHECK icon drop: accepts=\(entered == .copy) panelOpened=\(visible) dropped=\(dropped)")
        }
        step(1.0) {
            let newest = store.notes(filter: .all, sort: .created).first
            print("CHECK icon drop note: \"\(newest?.title ?? "<none>")\" panelIsKey=\(panel.isKeyWindow)")
            // 10. A VIP note goes to the top, whatever the order.
            store.setVIP([json], true)
            let firsts = NoteSort.allCases.map { store.notes(filter: .all, sort: $0).first?.id == json }
            print("CHECK VIP: first under every sort=\(firsts)")
            state.selection = [json]
        }
        // 11. Text files of any kind open in MyNotes, can be edited and saved, and are listed in the sidebar.
        let envFile = files.appendingPathComponent(".env.local")
        let jsonFile = files.appendingPathComponent("settings.json")
        try? "API_URL=http://localhost:3000\n".write(to: envFile, atomically: true, encoding: .utf8)
        try? #"{"debug":true}"#.write(to: jsonFile, atomically: true, encoding: .utf8)
        let remembered = state.recentFiles
        func names(_ paths: some Sequence<String>) -> [String] { paths.map { ($0 as NSString).lastPathComponent }.sorted() }
        func otherWindows() -> Int {
            NSApp.windows.filter { $0.isVisible && $0 !== panel && $0.canBecomeMain }.count
        }
        step(0.8) {
            shot("f9-vip")
            print("CHECK opens here: .env.local=\(AppActions.opensInReader(envFile)) settings.json=\(AppActions.opensInReader(jsonFile)) picture=\(AppActions.opensInReader(picture))")
            state.pinned = true
            state.sidebarVisible = true
            actions.openFile(jsonFile)
            actions.openFile(envFile)
        }
        step(1.5) {
            let document = documents.active
            let typing = (panel.firstResponder as? NSTextView).map { !($0 is NoteNSTextView) && $0.isEditable } ?? false
            print("CHECK file in panel: showing=\(names([state.activeFile ?? "-"])) editable=\(document?.isEditable ?? false) language=\(document?.languageName ?? "-") open=\(names(state.openFiles)) panelVisible=\(panel.isVisible) separateWindows=\(otherWindows()) keyboardInFile=\(typing) dockIcon=\(NSApp.activationPolicy() == .regular)")
            document?.text += "NEW_KEY=added in MyNotes\n"
        }
        step(0.8) {
            shot("f10-file-in-panel")
            print("CHECK unsaved mark: \(names(state.unsavedFiles)) changedInFile=\(documents.active?.isDirty ?? false)")
            // ⌘S, as the keyboard sends it.
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1)
            let handled = key.map { NSApp.mainMenu?.performKeyEquivalent(with: $0) ?? false } ?? false
            let saved = (try? String(contentsOf: envFile, encoding: .utf8)) ?? ""
            print("CHECK ⌘S: handled=\(handled) fileNowHasNewLine=\(saved.contains("NEW_KEY=added in MyNotes")) unsavedAfter=\(names(state.unsavedFiles))")
            actions.openFile(jsonFile)
        }
        step(0.8) {
            print("CHECK switch file: showing=\(names([state.activeFile ?? "-"]))")
            shot("f11-json-in-panel")
            state.activeFile = nil   // what the Notes button does
        }
        step(0.8) {
            print("CHECK back to notes: showing=\(state.activeFile ?? "notes") stillOpen=\(names(state.openFiles))")
            shot("f12-notes-with-open-files")
            actions.openFile(envFile)
        }
        step(0.6) {
            // ⌘W closes the file being shown, not the panel.
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13)
            let handled = key.map { NSApp.mainMenu?.performKeyEquivalent(with: $0) ?? false } ?? false
            print("CHECK ⌘W: handled=\(handled) showing=\(state.activeFile ?? "notes") open=\(names(state.openFiles)) panelVisible=\(panel.isVisible) recentFirst=\(state.recentFiles.prefix(2).map { ($0 as NSString).lastPathComponent })")
            documents.close(OpenFiles.key(jsonFile))
            // Leave the real list of recent files as it was.
            for path in state.recentFiles where !remembered.contains(path) { state.forgetFile(path) }
            state.selection = Set(store.notes(filter: .all).prefix(3).map(\.id))
        }
        step(0.8) {
            shot("f8-several-selected")
            // Help shows the welcome note the library began with; once that is deleted, it makes a new one.
            let before = store.notes(filter: .all).count
            let began = store.welcomeNoteID
            state.showFormatted = false
            actions.showHelp()
            print("CHECK help: startedWithWelcome=\(began != nil) madeAnother=\(store.notes(filter: .all).count != before)")
        }
        step(0.8) {
            print("CHECK help shown: selectedIsWelcome=\(state.selection == Set([store.welcomeNoteID].compactMap { $0 }))")
            shot("f13-help")
            state.showFormatted = true
        }
        step(0.8) {
            shot("f14-help-formatted")
            state.showFormatted = false
            if let id = store.welcomeNoteID { actions.trash([id]) }
        }
        step(0.5) { actions.showHelp() }
        step(0.6) {
            print("CHECK help after deleting it: backAgain=\(store.welcomeNoteID != nil) selected=\(state.selection.count)")
            (state.sidebarWidth, state.listWidth, state.referencesHeight) = sizes
            NSApp.terminate(nil)
        }

        runInTurn(steps)
    }

    /// Runs each step its delay after the one before has finished, so a step that took long
    /// cannot make the next ones run on its heels, ahead of what the app had queued meanwhile.
    private static func runInTurn(_ steps: [(delay: TimeInterval, run: () -> Void)], from index: Int = 0) {
        guard index < steps.count else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + steps[index].delay) {
            steps[index].run()
            runInTurn(steps, from: index + 1)
        }
    }
}


private extension Int {
    var asCaret: NSRange { NSRange(location: self, length: 0) }
}
