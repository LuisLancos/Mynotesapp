import AppKit
import MyNotesCore
import SwiftUI

/// A borderless window that can still take the keyboard.
final class NotesPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Paste when no text field has the keyboard, for example with the note list selected.
    var onPaste: (() -> Bool)?

    @objc func paste(_ sender: Any?) {
        if onPaste?() != true { NSSound.beep() }
    }

    /// Called once the panel has been dragged to a new place.
    var onMoved: (() -> Void)?

    /// Back from Formatted to Edit: the cursor goes into the note, so you can type at once.
    func leftFormatted() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let content = self.contentView else { return }
            func editor(in view: NSView) -> NoteNSTextView? {
                if let found = view as? NoteNSTextView { return found }
                for sub in view.subviews { if let found = editor(in: sub) { return found } }
                return nil
            }
            guard let editor = editor(in: content), !(self.firstResponder is NSTextView) else { return }
            self.makeFirstResponder(editor)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        // A press on the grab strip, or on the empty part of a bar, moves the panel for as long as
        // the button is held. Done here rather than with performDrag, which does not move this kind of panel.
        // hitTest takes a point in the coordinates of the view's superview, as the window itself does.
        if event.type == .leftMouseDown, event.clickCount == 1, let content = contentView,
           content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow) is WindowDragArea.DragView {
            if !isKeyWindow { makeKey() }
            followPointer(from: event)
            return
        }
        super.sendEvent(event)
    }

    /// Where the pointer was when this event happened, on the screen (origin bottom left).
    private func screenPoint(of event: NSEvent) -> NSPoint {
        if let location = event.cgEvent?.location, let top = NSScreen.screens.first?.frame.maxY {
            return NSPoint(x: location.x, y: top - location.y)
        }
        return convertPoint(toScreen: event.locationInWindow)
    }

    private func followPointer(from down: NSEvent) {
        let start = screenPoint(of: down)
        let origin = frame.origin
        var moved = false
        while let event = nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture,
                                    inMode: .eventTracking, dequeue: true) {
            let point = screenPoint(of: event)
            var place = NSPoint(x: origin.x + point.x - start.x, y: origin.y + point.y - start.y)
            // Keep the top of the panel on a screen, below the menu bar, so it can always be grabbed again.
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? screen {
                place.y = min(place.y, screen.visibleFrame.maxY - frame.height)
            }
            if abs(place.x - frame.minX) >= 1 || abs(place.y - frame.minY) >= 1 {
                setFrameOrigin(place)
                moved = true
            }
            if event.type == .leftMouseUp { break }
        }
        if moved { onMoved?() }
    }
}

/// Lets links and files be dropped on the menu bar icon: the panel opens under the pointer so the
/// drop can go on a note, and a drop on the icon itself starts a new note.
final class StatusDropTarget: NSObject, NSWindowDelegate, NSDraggingDestination {
    weak var controller: PanelController?

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !Incoming.items(from: sender.draggingPasteboard, plainText: false).isEmpty else { return [] }
        controller?.showForDrag()
        return .copy
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Incoming.items(from: sender.draggingPasteboard, plainText: false).isEmpty ? [] : .copy
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        controller?.takeDrop(Incoming.items(from: sender.draggingPasteboard, plainText: false)) ?? false
    }
}

/// Owns the menu bar icon and the panel that drops down from it.
final class PanelController: NSObject, NSWindowDelegate {
    private let statusItem: NSStatusItem
    let panel: NotesPanel
    private let store: NotesStore
    private let state: AppState
    private let actions: AppActions
    private var monitors: [Any] = []
    let statusDropTarget = StatusDropTarget()
    /// Runs while the mouse button is held down in another app, which may be a drag on its way here.
    private var dragWatch: Timer?
    private var lastDrop = Date.distantPast
    /// True when dropping on the menu bar icon could be set up.
    private(set) var acceptsDropsOnIcon = false
    /// The app that was in front before MyNotes, used to pick which browser to read a tab from.
    private(set) var lastExternalAppBundleID: String?

    private static let sizeKey = "panelSize"
    /// Where the panel was dragged to. While set, the panel opens there instead of under the menu bar icon.
    private static let placeKey = "panelPlace"
    private static let statusItemName = "MyNotes"

    /// Where the menu bar icon sits on screen, if it has been placed.
    var statusItemFrame: NSRect? { statusItem.button?.window?.frame }

    /// True when the icon exists but cannot be seen: the menu bar is full and it fell behind the notch,
    /// or macOS did not draw it at all.
    var iconIsHidden: Bool {
        guard let window = statusItem.button?.window else { return true }
        if let screen = window.screen ?? NSScreen.main,
           let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            // The notch is the gap between the two usable strips of the menu bar.
            if window.frame.minX < right.minX && window.frame.maxX > left.maxX { return true }
        }
        return !window.occlusionState.contains(.visible)
    }

    init(store: NotesStore, state: AppState, actions: AppActions) {
        self.store = store
        self.state = state
        self.actions = actions
        // A new menu bar icon is normally added at the far left, where a full menu bar hides it behind the
        // notch. Unless the user has already placed it, ask for a spot over on the right, near the system icons.
        let positionKey = "NSStatusItem Preferred Position \(Self.statusItemName)"
        if UserDefaults.standard.object(forKey: positionKey) == nil {
            UserDefaults.standard.set(480, forKey: positionKey)
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = Self.statusItemName
        statusItem = item

        var size = NSSize(width: 1000, height: 640)
        if let saved = UserDefaults.standard.string(forKey: Self.sizeKey) {
            let s = NSSizeFromString(saved)
            if s.width >= 720, s.height >= 420 { size = s }
        }
        panel = NotesPanel(
            contentRect: NSRect(origin: .zero, size: size),
            // Non-activating: the panel takes the keyboard at once, even if macOS is slow or unwilling to
            // bring MyNotes in front of the app you were working in.
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 720, height: 420)
        panel.delegate = self
        panel.onMoved = { [weak self] in self?.rememberPlace() }

        let host = NSHostingView(
            rootView: RootView()
                .environmentObject(store)
                .environmentObject(state)
                .environmentObject(actions)
                .environmentObject(actions.agents)
        )
        // The window decides its size; the SwiftUI content just fills it.
        host.sizingOptions = []
        panel.contentView = host

        panel.onPaste = { [weak self] in
            guard let self else { return false }
            let items = Incoming.items(from: .general, plainText: true, images: true)
            let open = self.state.selection.count == 1 ? self.state.selection.first : nil
            return self.actions.add(items, to: open)
        }

        // Only when nothing else manages the icon's window, so ordinary clicks cannot be affected.
        if let iconWindow = statusItem.button?.window, iconWindow.delegate == nil {
            statusDropTarget.controller = self
            iconWindow.delegate = statusDropTarget
            iconWindow.registerForDraggedTypes(Incoming.dragTypes)
            acceptsDropsOnIcon = true
        }

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "MyNotes")
            button.toolTip = "MyNotes — click to open, right-click for more"
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        lastExternalAppBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(appResignedActive(_:)),
            name: NSApplication.didResignActiveNotification, object: nil)

        // Escape closes the panel. Sheets, popovers and menus keep their own Escape.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self, event.keyCode == 53, event.window === self.panel, self.panel.attachedSheet == nil else { return event }
            if (self.panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
            self.hide()
            return nil
        }) {
            monitors.append(monitor)
        }
    }

    var isVisible: Bool { panel.isVisible }

    // MARK: Showing and hiding

    func toggle() {
        if panel.isVisible { hide() } else { show() }
    }

    func show() {
        store.sweep()
        if !panel.isVisible { position() }
        NSApp.unhideWithoutActivation()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        actions.panelDidOpen()
    }

    /// Opens the panel while something is being dragged from another app, without taking that app's place.
    func showForDrag() {
        guard !panel.isVisible else { return }
        store.sweep()
        // Dropping needs the panel where the pointer is heading: under the icon.
        positionUnderStatusItem()
        panel.orderFrontRegardless()
        actions.panelDidOpen()
        closeWhenMouseIsFree()
    }

    /// Called when something pasted or dropped was added to a note, so the panel stays open for the comment.
    func noteDropLanded() {
        lastDrop = Date()
    }

    /// A drop on the menu bar icon: a new note about what was dropped.
    func takeDrop(_ items: [IncomingItem]) -> Bool {
        lastDrop = Date()
        return actions.add(items, to: nil)
    }

    /// Closes the panel, unless the mouse button is down: that may be a drag heading for the panel,
    /// so it waits for the button to come up and closes only if nothing was dropped here.
    private func closeWhenMouseIsFree() {
        guard panel.isVisible, !state.pinned else { return }
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            close()
            return
        }
        guard dragWatch == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            timer.invalidate()
            self.dragWatch = nil
            // A drop is delivered as the button comes up; give it a moment to bring the panel forward.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.panel.isVisible, !self.state.pinned else { return }
                if self.panel.isKeyWindow || self.ownsKeyboard || Date().timeIntervalSince(self.lastDrop) < 2 { return }
                self.close()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dragWatch = timer
    }

    /// True when one of the app's own popovers, dialogs or windows has the keyboard.
    private var ownsKeyboard: Bool {
        NSApp.keyWindow != nil || NSApp.modalWindow != nil || panel.attachedSheet != nil || !(panel.childWindows ?? []).isEmpty
    }

    /// Closes the panel and gives the keyboard back to the app that had it.
    func hide() {
        guard panel.isVisible else { return }
        close()
        if NSApp.isActive, !(NSApp.windows.contains { $0.isVisible && $0 !== panel && $0.canBecomeMain && !($0 is NSPanel) }) {
            NSApp.hide(nil)
        }
    }

    /// Closes the panel without changing which app is active.
    func close() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        // A note that was opened and never typed in is not worth keeping.
        for id in state.selection where store.discardIfEmpty(id) {
            state.selection.remove(id)
        }
        store.flush()
        actions.panelDidClose()
    }

    /// True while the panel opens where it was dragged to, rather than under the menu bar icon.
    var hasOwnPlace: Bool { UserDefaults.standard.string(forKey: Self.placeKey) != nil }

    /// True while the app itself places the panel, so that only your own moves are remembered.
    private var placing = false

    /// The panel was resized by its left or bottom edge, which moves it too.
    func windowDidMove(_ notification: Notification) {
        guard !placing, panel.isVisible, !panel.inLiveResize else { return }
        rememberPlace()
    }

    private func rememberPlace() {
        UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: Self.placeKey)
        state.panelHasOwnPlace = true
    }

    /// Opens under the menu bar icon again from now on.
    func forgetPlace() {
        UserDefaults.standard.removeObject(forKey: Self.placeKey)
        state.panelHasOwnPlace = false
        if panel.isVisible { positionUnderStatusItem() }
    }

    /// Where the panel was dragged to last, if that place is still on a screen; otherwise under the icon.
    private func position() {
        if let saved = UserDefaults.standard.string(forKey: Self.placeKey) {
            var frame = NSRectFromString(saved)
            frame.size = panel.frame.size
            // A screen that was unplugged takes its place with it.
            if let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersection(frame).width >= 200 && $0.visibleFrame.intersection(frame).height >= 120 }) {
                let visible = screen.visibleFrame
                frame.size.width = min(frame.width, visible.width)
                frame.size.height = min(frame.height, visible.height)
                frame.origin.x = max(visible.minX, min(frame.minX, visible.maxX - frame.width))
                frame.origin.y = max(visible.minY, min(frame.minY, visible.maxY - frame.height))
                placing = true
                panel.setFrame(frame, display: true)
                placing = false
                return
            }
        }
        positionUnderStatusItem()
    }

    private func positionUnderStatusItem() {
        guard let buttonWindow = statusItem.button?.window else {
            placing = true
            panel.center()
            placing = false
            return
        }
        let anchor = buttonWindow.frame
        let visible = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? anchor
        var size = panel.frame.size
        size.width = min(size.width, visible.width - 16)
        size.height = min(size.height, visible.height - 12)
        var x = anchor.midX - size.width / 2
        x = max(visible.minX + 8, min(x, visible.maxX - size.width - 8))
        let y = min(anchor.minY, visible.maxY) - size.height - 6
        placing = true
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        placing = false
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        UserDefaults.standard.set(NSStringFromSize(panel.frame.size), forKey: Self.sizeKey)
        // Resizing by the left or bottom edge moves the panel too.
        if hasOwnPlace { rememberPlace() }
    }

    @objc private func appResignedActive(_ notification: Notification) {
        closeWhenMouseIsFree()
    }

    /// Clicking in another app takes the keyboard away from the panel, which closes it unless pinned.
    /// One of our own popovers or dialogs taking the keyboard does not.
    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible, !self.state.pinned, !self.panel.isKeyWindow else { return }
            if self.ownsKeyboard { return }
            self.closeWhenMouseIsFree()
        }
    }

    @objc private func appActivated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return }
        lastExternalAppBundleID = app.bundleIdentifier
    }

    // MARK: Menu bar icon

    @objc private func statusItemClicked(_ sender: Any?) {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            statusItem.menu = buildMenu()
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            toggle()
        }
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = [], to target: NSMenu? = nil, _ action: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, keyEquivalent: key, handler: action)
            item.keyEquivalentModifierMask = modifiers
            (target ?? menu).addItem(item)
        }
        add("New Note", "n", [.control, .option]) { [actions] in actions.newNote() }
        add("New Note from Browser Tab", "b", [.control, .option]) { [actions] in actions.newNoteFromBrowserTab() }
        add(panel.isVisible ? "Hide Notes" : "Show Notes", "m", [.control, .option]) { [weak self] in self?.toggle() }
        menu.addItem(.separator())
        add("Open File…", "o", [.command]) { [actions] in actions.openFileInReader() }
        menu.addItem(.separator())

        let export = NSMenu()
        for format in ExportFormat.allCases {
            add(format.label, to: export) { [actions] in actions.exportAll(format) }
        }
        let exportItem = NSMenuItem(title: "Export All Notes", action: nil, keyEquivalent: "")
        exportItem.submenu = export
        menu.addItem(exportItem)
        add("Import from Mini Note…") { [actions] in actions.importFromMiniNote() }
        menu.addItem(.separator())

        let expired = NSMenu()
        for (action, title) in [(ExpiredAction.trash, "Move to Trash (kept 30 days)"), (.delete, "Delete Immediately")] {
            let item = ClosureMenuItem(title: title, keyEquivalent: "") { [store] in store.setExpiredAction(action) }
            item.state = store.library.settings.expiredAction == action ? .on : .off
            expired.addItem(item)
        }
        let expiredItem = NSMenuItem(title: "When a Note Disappears", action: nil, keyEquivalent: "")
        expiredItem.submenu = expired
        menu.addItem(expiredItem)

        let login = ClosureMenuItem(title: "Open at Login", keyEquivalent: "") { [actions] in
            actions.setLaunchAtLogin(!actions.launchesAtLogin)
        }
        login.state = actions.launchesAtLogin ? .on : .off
        menu.addItem(login)
        add("Show Notes File in Finder") { [actions] in actions.openDataFolder() }
        menu.addItem(.separator())
        add("Quit MyNotes", "q", [.command]) { [actions] in actions.quit() }
        return menu
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("not used")
    }

    @objc private func run() {
        handler()
    }
}
