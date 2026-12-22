import AppKit
import MyNotesCore

/// What the notes panel is showing right now. Kept apart from the stored library.
final class AppState: ObservableObject {
    @Published var filter: NoteFilter = .all
    @Published var selection: Set<UUID> = []
    @Published var search = ""
    @Published var sort: NoteSort {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: "sort") }
    }
    @Published var grouping: NoteGrouping {
        didSet { UserDefaults.standard.set(grouping.rawValue, forKey: "grouping") }
    }
    @Published var sidebarVisible: Bool {
        didSet { UserDefaults.standard.set(sidebarVisible, forKey: "sidebarVisible") }
    }
    /// When pinned, the panel stays open while you work in other apps.
    @Published var pinned = false
    /// True once the panel was dragged somewhere of your own: it then opens there.
    @Published var panelHasOwnPlace = UserDefaults.standard.string(forKey: "panelPlace") != nil
    /// Bumped to move the keyboard into the note editor or the search field.
    @Published var focusEditorToken = 0
    @Published var focusSearchToken = 0
    /// A message shown across the top of the panel until dismissed.
    @Published var notice: String?
    /// Show notes formatted for reading instead of as editable text.
    @Published var showFormatted = false {
        didSet {
            if oldValue, !showFormatted {
                for case let panel as NotesPanel in NSApp.windows { panel.leftFormatted() }
            }
        }
    }
    /// The file the panel shows in place of the notes, if any.
    @Published var activeFile: String?
    /// Files open right now, oldest first.
    @Published private(set) var openFiles: [String] = []
    /// Open files with changes that are not saved yet.
    @Published private(set) var unsavedFiles: Set<String> = []
    /// Files opened lately, newest first. Remembered between launches.
    @Published private(set) var recentFiles: [String] {
        didSet { UserDefaults.standard.set(recentFiles, forKey: "recentFiles") }
    }
    /// The reference whose comment box should take the keyboard, just after it was pasted or dropped.
    @Published var focusReferenceID: UUID?
    /// A line of a note to bring into view and put the cursor on, as when a task is clicked on the task board.
    @Published var revealLine: (note: UUID, line: Int)?

    /// Leaves the task board (or any list) for a note, scrolled to a line of it when one is given.
    func open(_ note: UUID, atLine line: Int?) {
        filter = .all
        search = ""
        selection = [note]
        if let line { revealLine = (note, line) }
    }
    /// Pane sizes, set by dragging the dividers.
    @Published var sidebarWidth: CGFloat {
        didSet { UserDefaults.standard.set(Double(sidebarWidth), forKey: "sidebarWidth") }
    }
    @Published var listWidth: CGFloat {
        didSet { UserDefaults.standard.set(Double(listWidth), forKey: "listWidth") }
    }
    @Published var referencesHeight: CGFloat {
        didSet { UserDefaults.standard.set(Double(referencesHeight), forKey: "referencesHeight") }
    }
    /// The note whose editor should take the keyboard as soon as it appears.
    var pendingFocusNote: UUID?

    init() {
        let defaults = UserDefaults.standard
        sort = NoteSort(rawValue: defaults.string(forKey: "sort") ?? "") ?? .updated
        grouping = NoteGrouping(rawValue: defaults.string(forKey: "grouping") ?? "") ?? .none
        sidebarVisible = defaults.object(forKey: "sidebarVisible") as? Bool ?? true
        recentFiles = defaults.stringArray(forKey: "recentFiles") ?? []
        func size(_ key: String, _ fallback: CGFloat, _ range: ClosedRange<CGFloat>) -> CGFloat {
            guard let saved = defaults.object(forKey: key) as? Double else { return fallback }
            return min(max(CGFloat(saved), range.lowerBound), range.upperBound)
        }
        sidebarWidth = size("sidebarWidth", 200, AppState.sidebarRange)
        listWidth = size("listWidth", 310, AppState.listRange)
        referencesHeight = size("referencesHeight", 236, AppState.referencesRange)
    }

    // MARK: External files

    func fileOpened(_ path: String) {
        if !openFiles.contains(path) { openFiles.append(path) }
        recentFiles = Array(([path] + recentFiles.filter { $0 != path }).prefix(20))
    }

    func fileClosed(_ path: String) {
        openFiles.removeAll { $0 == path }
        unsavedFiles.remove(path)
        if activeFile == path { activeFile = nil }
    }

    func setUnsaved(_ path: String, _ unsaved: Bool) {
        guard unsaved != unsavedFiles.contains(path) else { return }
        if unsaved { unsavedFiles.insert(path) } else { unsavedFiles.remove(path) }
    }

    func forgetFile(_ path: String) {
        recentFiles.removeAll { $0 == path }
    }

    /// What the sidebar lists: the files that are open, then the ones opened lately.
    var externalFiles: [String] {
        Array((openFiles + recentFiles.filter { !openFiles.contains($0) }).prefix(12))
    }

    static let sidebarRange: ClosedRange<CGFloat> = 140...380
    static let listRange: ClosedRange<CGFloat> = 200...560
    static let referencesRange: ClosedRange<CGFloat> = 90...520
}
