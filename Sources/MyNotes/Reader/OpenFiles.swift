import AppKit
import Combine
import MyNotesCore

/// The text files open in the notes panel. A file shows in place of the notes, and keeps its
/// unsaved changes while you look at notes or at another file.
final class OpenFiles {
    private var documents: [String: FileDocument] = [:]
    private var watchers: [String: AnyCancellable] = [:]
    private let actions: AppActions
    private var state: AppState { actions.state }
    weak var panelController: PanelController?

    init(actions: AppActions) {
        self.actions = actions
    }

    static func key(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    func document(at path: String) -> FileDocument? {
        documents[path]
    }

    /// The file the panel is showing, if it is showing one.
    var active: FileDocument? {
        state.activeFile.flatMap { documents[$0] }
    }

    /// Shows a file in the panel, opening it first if needed.
    func open(_ url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            NSWorkspace.shared.open(url)
            return
        }
        let path = Self.key(url)
        if documents[path] == nil {
            let document = FileDocument(url: url)
            documents[path] = document
            // The sidebar marks files with changes that are not saved yet.
            watchers[path] = document.$text
                .combineLatest(document.$savedText)
                .map { $0 != $1 }
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] unsaved in self?.state.setUnsaved(path, unsaved) }
        }
        state.fileOpened(path)
        state.activeFile = path
        panelController?.show()
    }

    /// A link clicked in a Markdown preview: other text files open here, everything else in its usual app.
    func follow(_ link: URL) {
        guard link.isFileURL else {
            NSWorkspace.shared.open(link)
            return
        }
        let plain = URL(fileURLWithPath: link.path)
        if !FileManager.default.fileExists(atPath: plain.path) {
            NSSound.beep()
        } else if AppActions.opensInReader(plain) {
            open(plain)
        } else {
            NSWorkspace.shared.open(plain)
        }
    }

    // MARK: Saving and closing

    func saveActive() {
        if let path = state.activeFile { save(path) }
    }

    func save(_ path: String) {
        guard let document = documents[path] else { return }
        do {
            try document.save()
            state.setUnsaved(path, false)
        } catch {
            actions.inform("“\(document.url.lastPathComponent)” could not be saved", error.localizedDescription)
        }
    }

    /// Closes a file, asking first if it has changes that are not saved. False if the user chose to keep it open.
    @discardableResult
    func close(_ path: String) -> Bool {
        if let document = documents[path], !settle(document) { return false }
        documents[path] = nil
        watchers[path] = nil
        state.fileClosed(path)
        return true
    }

    /// True if every edited file was saved or the user chose to discard its changes.
    func confirmCloseAll() -> Bool {
        for path in state.openFiles {
            guard let document = documents[path], document.isDirty else { continue }
            state.activeFile = path
            panelController?.show()
            if !settle(document) { return false }
        }
        return true
    }

    /// Asks what to do with unsaved changes. True when the file may be closed.
    private func settle(_ document: FileDocument) -> Bool {
        guard document.isDirty else { return true }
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
}
