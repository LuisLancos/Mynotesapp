import AppKit
import MyNotesCore
import SwiftUI

/// Opens files in reader windows, one window per file.
/// While any reader window is open MyNotes shows in the Dock and has a menu bar; otherwise it is menu-bar only.
final class DocumentWindows: NSObject, NSWindowDelegate {
    private struct Entry {
        let window: NSWindow
        let document: FileDocument
    }

    private var entries: [String: Entry] = [:]
    private let actions: AppActions
    weak var panelController: PanelController?

    init(actions: AppActions) {
        self.actions = actions
    }

    var hasOpenWindows: Bool { !entries.isEmpty }

    private func key(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    func document(for window: NSWindow?) -> FileDocument? {
        guard let window else { return nil }
        return entries.values.first { $0.window === window }?.document
    }

    func open(_ url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            NSWorkspace.shared.open(url)
            return
        }
        if panelController?.isVisible == true, actions.state.pinned == false {
            panelController?.close()
        }
        NSApp.setActivationPolicy(.regular)

        if let existing = entries[key(url)] {
            actions.state.fileOpened(key(url))
            NSApp.activate(ignoringOtherApps: true)
            existing.window.makeKeyAndOrderFront(nil)
            return
        }

        let document = FileDocument(url: url)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = url.lastPathComponent
        window.representedURL = url
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.tabbingMode = .preferred
        let view = FileViewerView(
            document: document,
            actions: actions,
            openLink: { [weak self] link in self?.follow(link, from: url) },
            save: { [weak self, weak window] in self?.save(window) }
        )
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        if !window.setFrameUsingName("ReaderWindow") {
            window.center()
        }
        window.setFrameAutosaveName("ReaderWindow")
        if let front = entries.values.first?.window {
            // Later files join the first reader window as tabs.
            front.addTabbedWindow(window, ordered: .above)
        }
        entries[key(url)] = Entry(window: window, document: document)
        actions.state.fileOpened(key(url))

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// A link clicked in a Markdown preview: other text files open here, everything else in its usual app.
    private func follow(_ link: URL, from source: URL) {
        if link.isFileURL {
            var target = link
            target.removeAllCachedResourceValues()
            let plain = URL(fileURLWithPath: link.path)
            if FileManager.default.fileExists(atPath: plain.path), AppActions.opensInReader(plain) {
                open(plain)
            } else if FileManager.default.fileExists(atPath: plain.path) {
                NSWorkspace.shared.open(plain)
            } else {
                NSSound.beep()
            }
        } else {
            NSWorkspace.shared.open(link)
        }
    }

    // MARK: Saving and closing

    func saveFrontDocument() {
        save(NSApp.keyWindow)
    }

    private func save(_ window: NSWindow?) {
        guard let document = document(for: window) else { return }
        do {
            try document.save()
            window?.isDocumentEdited = false
        } catch {
            actions.inform("“\(document.url.lastPathComponent)” could not be saved", error.localizedDescription)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let document = document(for: sender), document.isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Save the changes to “\(document.url.lastPathComponent)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t Save")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            do {
                try document.save()
                return true
            } catch {
                actions.inform("The file could not be saved", error.localizedDescription)
                return false
            }
        case .alertThirdButtonReturn:
            return true
        default:
            return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        for (path, entry) in entries where entry.window === window { actions.state.fileClosed(path) }
        entries = entries.filter { $0.value.window !== window }
        if entries.isEmpty {
            // Back to living only in the menu bar.
            DispatchQueue.main.async {
                if self.entries.isEmpty { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // Working in a file: the notes panel steps aside unless it is pinned.
        if actions.state.pinned == false { panelController?.close() }
    }

    /// True if every edited file was saved or the user chose to discard changes.
    func confirmCloseAll() -> Bool {
        for entry in entries.values where entry.document.isDirty {
            entry.window.makeKeyAndOrderFront(nil)
            if !windowShouldClose(entry.window) { return false }
        }
        return true
    }
}
