import XCTest
@testable import MyNotesCore

final class CoreTests: XCTestCase {
    private var dir: URL!
    private var clock = Date(timeIntervalSince1970: 1_800_000_000) // whole seconds, so dates survive a save

    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("MyNotesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeStore() -> NotesStore {
        NotesStore(fileURL: dir.appendingPathComponent("notes.json"), saveDelay: 60, now: { [unowned self] in self.clock }, calendar: utc)
    }

    private func advance(days: Double) {
        clock = clock.addingTimeInterval(days * 86_400)
    }

    // MARK: Notes and saving

    func testTitleAndPreviewComeFromTheFirstLines() {
        let note = Note(text: "\n  Shopping list  \n\nmilk\neggs")
        XCTAssertEqual(note.title, "Shopping list")
        XCTAssertEqual(note.preview, "milk")
        XCTAssertEqual(note.bodyWithoutTitle, "milk\neggs")
        XCTAssertEqual(Note(text: "  \n").title, "New Note")
        XCTAssertTrue(Note(text: " \n ").isEmpty)
    }

    func testLibrarySurvivesSaveAndReload() {
        let store = makeStore()
        XCTAssertTrue(store.isNewLibrary)
        let group = store.addGroup(name: "Work")
        let topic = store.addTopic(name: "CortexOS", groupID: group)
        let id = store.createNote(text: "Pitch notes\nsecond line", topicID: topic)
        store.addReference(ReferenceFactory.web(from: "example.com/doc", now: clock)!, to: id)
        store.updateReference(noteID: id, refID: store.note(id)!.references[0].id) { $0.comment = "Read section 3" }
        store.setStarred([id], true)
        store.setExpiry([id], clock.addingTimeInterval(3600))
        store.flush()

        let reloaded = makeStore()
        XCTAssertFalse(reloaded.isNewLibrary)
        XCTAssertNil(reloaded.lastError)
        XCTAssertEqual(reloaded.library, store.library)
        XCTAssertEqual(reloaded.note(id)?.references.first?.comment, "Read section 3")
        XCTAssertEqual(reloaded.note(id)?.references.first?.location, "https://example.com/doc")
    }

    func testUnreadableFileIsSetAsideNotOverwritten() throws {
        let file = dir.appendingPathComponent("notes.json")
        try "this is not json".write(to: file, atomically: true, encoding: .utf8)
        let store = makeStore()
        XCTAssertNotNil(store.lastError)
        XCTAssertTrue(store.library.notes.isEmpty)
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("notes.unreadable-") }
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(kept[0])), "this is not json")
    }

    func testEditingTouchesTheNoteButStarringDoesNot() {
        let store = makeStore()
        let id = store.createNote(text: "a")
        let created = clock
        advance(days: 1)
        store.setStarred([id], true)
        XCTAssertEqual(store.note(id)?.updatedAt, created)
        store.setText(id, "ab")
        XCTAssertEqual(store.note(id)?.updatedAt, clock)
        XCTAssertEqual(store.note(id)?.createdAt, created)
    }

    func testEmptyNoteIsDiscardedButANoteWithContentIsKept() {
        let store = makeStore()
        let empty = store.createNote()
        let full = store.createNote(text: "keep me")
        XCTAssertTrue(store.discardIfEmpty(empty))
        XCTAssertFalse(store.discardIfEmpty(full))
        XCTAssertEqual(store.library.notes.map(\.id), [full])
    }

    // MARK: Disappearing notes and Trash

    func testExpiredNoteMovesToTrashThenIsPurgedAfterRetention() {
        let store = makeStore()
        let vanishing = store.createNote(text: "temporary")
        let keeper = store.createNote(text: "keeper")
        store.setExpiry([vanishing], ExpiryPreset.month.date(from: clock, calendar: utc))

        advance(days: 20)
        XCTAssertEqual(store.sweep(), SweepResult())
        XCTAssertEqual(store.notes(filter: .expiring).map(\.id), [vanishing])

        advance(days: 12) // past one month
        XCTAssertEqual(store.sweep(), SweepResult(expired: 1, purged: 0))
        XCTAssertEqual(store.notes(filter: .all).map(\.id), [keeper])
        XCTAssertEqual(store.notes(filter: .trash).map(\.id), [vanishing])
        XCTAssertEqual(store.sweep(), SweepResult(), "a second sweep must not count it again")

        advance(days: 29)
        XCTAssertEqual(store.sweep(), SweepResult())
        advance(days: 2)
        XCTAssertEqual(store.sweep(), SweepResult(expired: 0, purged: 1))
        XCTAssertEqual(store.library.notes.map(\.id), [keeper])
    }

    func testExpiredNoteIsDeletedOutrightWhenSetToDelete() {
        let store = makeStore()
        store.setExpiredAction(.delete)
        let id = store.createNote(text: "secret")
        store.setExpiry([id], clock.addingTimeInterval(60))
        advance(days: 1)
        XCTAssertEqual(store.sweep(), SweepResult(expired: 1, purged: 0))
        XCTAssertTrue(store.library.notes.isEmpty)
    }

    func testRestoringAnExpiredNoteKeepsIt() {
        let store = makeStore()
        let id = store.createNote(text: "back again")
        store.setExpiry([id], clock.addingTimeInterval(60))
        advance(days: 1)
        store.sweep()
        store.restore([id])
        XCTAssertNil(store.note(id)?.expiresAt)
        XCTAssertEqual(store.sweep(), SweepResult())
        XCTAssertEqual(store.notes(filter: .all).map(\.id), [id])
    }

    func testBulkTrashRestoreAndDeleteForever() {
        let store = makeStore()
        let ids = (1...5).map { store.createNote(text: "note \($0)") }
        store.trash(Set(ids[0...2]))
        XCTAssertEqual(store.counts().all, 2)
        XCTAssertEqual(store.counts().trash, 3)
        store.restore([ids[0]])
        XCTAssertEqual(store.counts().all, 3)
        store.deletePermanently(Set(ids[1...2]))
        XCTAssertEqual(store.library.notes.count, 3)
        store.trash([ids[3]])
        store.emptyTrash()
        XCTAssertEqual(Set(store.library.notes.map(\.id)), [ids[0], ids[4]])
    }

    // MARK: Organising

    func testFiltersSearchAndCounts() {
        let store = makeStore()
        let work = store.addGroup(name: "Work")
        let cortex = store.addTopic(name: "CortexOS", groupID: work)
        let home = store.addTopic(name: "Home")
        let a = store.createNote(text: "Roadmap für Q1", topicID: cortex)
        let b = store.createNote(text: "Boiler service", topicID: home)
        let c = store.createNote(text: "Loose thought")
        store.setStarred([b], true)
        store.addReference(Reference(kind: .web, title: "Pricing page", location: "https://example.com/pricing", comment: "compare tiers"), to: c)

        XCTAssertEqual(store.notes(filter: .topic(cortex)).map(\.id), [a])
        XCTAssertEqual(store.notes(filter: .group(work)).map(\.id), [a])
        XCTAssertEqual(store.notes(filter: .unfiled).map(\.id), [c])
        XCTAssertEqual(store.notes(filter: .starred).map(\.id), [b])
        XCTAssertEqual(store.notes(filter: .all, search: "fur roadmap").map(\.id), [a], "search ignores case and accents")
        XCTAssertEqual(store.notes(filter: .all, search: "tiers").map(\.id), [c], "search covers reference comments")
        XCTAssertEqual(store.notes(filter: .all, search: "cortexos").map(\.id), [a], "search covers the topic name")

        let counts = store.counts()
        XCTAssertEqual(counts.all, 3)
        XCTAssertEqual(counts.byTopic[cortex], 1)
        XCTAssertEqual(counts.byGroup[work], 1)
        XCTAssertEqual(counts.unfiled, 1)

        store.deleteTopic(cortex)
        XCTAssertNil(store.note(a)?.topicID, "deleting a topic keeps its notes")
        store.deleteGroup(work)
        XCTAssertTrue(store.library.groups.isEmpty)
    }

    func testSectionsByDateCreated() {
        let store = makeStore()
        let old = store.createNote(text: "old")
        advance(days: 40)
        let lastWeek = store.createNote(text: "last week")
        advance(days: 4)
        let yesterday = store.createNote(text: "yesterday")
        advance(days: 1)
        let today = store.createNote(text: "today")

        let sections = store.sections(store.notes(filter: .all, sort: .created), grouping: .created)
        XCTAssertEqual(sections.map(\.title).prefix(3), ["Today", "Yesterday", "Previous 7 Days"])
        XCTAssertEqual(sections.count, 4)
        XCTAssertEqual(sections.map { $0.notes.map(\.id) }, [[today], [yesterday], [lastWeek], [old]])
    }

    func testSectionsByTopicPutUnfiledLast() {
        let store = makeStore()
        let zebra = store.addTopic(name: "Zebra")
        let apple = store.addTopic(name: "apple")
        store.createNote(text: "1", topicID: zebra)
        store.createNote(text: "2")
        store.createNote(text: "3", topicID: apple)
        let sections = store.sections(store.notes(filter: .all), grouping: .topic)
        XCTAssertEqual(sections.map(\.title), ["apple", "Zebra", "No Topic"])
    }

    // MARK: References

    func testWebAddressesAreNormalised() {
        XCTAssertEqual(ReferenceFactory.webURL(from: " example.com/a?b=1 ")?.absoluteString, "https://example.com/a?b=1")
        XCTAssertEqual(ReferenceFactory.webURL(from: "http://example.com")?.absoluteString, "http://example.com")
        XCTAssertNil(ReferenceFactory.webURL(from: "just some words"))
        XCTAssertNil(ReferenceFactory.webURL(from: "nodots"))
        XCTAssertNil(ReferenceFactory.webURL(from: "file:///etc/hosts"))
        XCTAssertEqual(ReferenceFactory.web(from: "example.com")?.title, "example.com")
    }

    func testFilePointerFollowsARename() throws {
        let file = dir.appendingPathComponent("report.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)
        let folder = dir.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let fileRef = ReferenceFactory.file(at: file)
        XCTAssertEqual(fileRef.kind, .file)
        XCTAssertEqual(fileRef.title, "report.txt")
        XCTAssertEqual(ReferenceFactory.file(at: folder).kind, .folder)

        let moved = dir.appendingPathComponent("report-final.txt")
        try FileManager.default.moveItem(at: file, to: moved)
        let resolved = ReferenceFactory.resolve(fileRef)
        XCTAssertTrue(resolved.exists)
        XCTAssertEqual(resolved.url?.resolvingSymlinksInPath().lastPathComponent, "report-final.txt")

        try FileManager.default.removeItem(at: moved)
        XCTAssertFalse(ReferenceFactory.resolve(fileRef).exists)
    }

    // MARK: Export

    func testMarkdownExportIncludesDetailsAndReferences() {
        let store = makeStore()
        let work = store.addGroup(name: "Work")
        let topic = store.addTopic(name: "Pitch", groupID: work)
        let id = store.createNote(text: "India \"pitch\"\n\nKey points", topicID: topic)
        store.addReference(Reference(kind: .web, title: "Deck", location: "https://example.com/deck", comment: "slide 4\nslide 9"), to: id)
        store.addReference(Reference(kind: .folder, title: "Assets", location: "/Users/me/Assets"), to: id)

        let md = Exporter(library: store.library).markdown(for: store.note(id)!)
        XCTAssertTrue(md.hasPrefix("---\ntitle: \"India \\\"pitch\\\"\"\n"))
        XCTAssertTrue(md.contains("topic: \"Pitch\"\ngroup: \"Work\"\n"))
        XCTAssertTrue(md.contains("\nIndia \"pitch\"\n\nKey points\n"))
        XCTAssertTrue(md.contains("- [Deck](https://example.com/deck)\n  > slide 4\n  > slide 9\n"))
        XCTAssertTrue(md.contains("- 📁 **Assets** — `/Users/me/Assets`"))
    }

    func testFolderExportUsesGroupAndTopicFoldersAndUniqueNames() throws {
        let store = makeStore()
        let work = store.addGroup(name: "Work")
        let topic = store.addTopic(name: "A/B tests", groupID: work)
        store.createNote(text: "Same title", topicID: topic)
        store.createNote(text: "same title", topicID: topic)
        store.createNote(text: "Loose: note?")

        let out = dir.appendingPathComponent("export")
        let files = try Exporter(library: store.library).writeMarkdownFolder(store.library.notes, to: out)
        let relative = files.map { $0.path.replacingOccurrences(of: out.path + "/", with: "") }
        XCTAssertEqual(relative, ["Work/A-B tests/Same title.md", "Work/A-B tests/same title 2.md", "Loose- note-.md"])
        for file in files { XCTAssertTrue(FileManager.default.fileExists(atPath: file.path)) }
    }

    func testJSONExportRoundTripsAndKeepsOnlyUsedTopics() throws {
        let store = makeStore()
        let used = store.addTopic(name: "Used")
        store.addTopic(name: "Unused")
        let id = store.createNote(text: "exported", topicID: used)
        store.createNote(text: "not exported")
        let data = try Exporter(library: store.library).json([store.note(id)!])
        let decoded = try LibraryCoding.decode(data)
        XCTAssertEqual(decoded.notes.map(\.id), [id])
        XCTAssertEqual(decoded.topics.map(\.name), ["Used"])
    }

    func testCombinedMarkdownListsEveryNote() {
        let store = makeStore()
        store.createNote(text: "First\nbody one")
        store.createNote(text: "Second")
        let md = Exporter(library: store.library).combinedMarkdown(store.library.notes, exportedAt: clock)
        XCTAssertTrue(md.contains("2 notes"))
        XCTAssertTrue(md.contains("## First\n"))
        XCTAssertTrue(md.contains("\nbody one\n"))
        XCTAssertTrue(md.contains("## Second\n"))
    }

    // MARK: Mini Note import

    func testMiniNoteHTMLBecomesPlainText() {
        XCTAssertEqual(MiniNoteHTML.plainText(from: "<p>Title</p><p></p><p>line two</p>"), "Title\n\nline two")
        XCTAssertEqual(MiniNoteHTML.plainText(from: "<p>a &amp; b &lt;c&gt; 100&#37;</p>"), "a & b <c> 100%")
        XCTAssertEqual(MiniNoteHTML.plainText(from: "<p>trailing</p><p></p><p></p>"), "trailing")
    }

    func testMiniNoteLinksKeepTheirAddress() {
        XCTAssertEqual(
            MiniNoteHTML.plainText(from: "<p>see <a href=\"https://example.com/x\">https://example.com/x</a> now</p>"),
            "see https://example.com/x now")
        XCTAssertEqual(
            MiniNoteHTML.plainText(from: "<p><a href=\"http://www.example.com/\">www.example.com</a></p>"),
            "www.example.com")
        XCTAssertEqual(
            MiniNoteHTML.plainText(from: "<p><a href=\"mailto:jo@example.com\">jo@example.com</a></p>"),
            "jo@example.com")
        XCTAssertEqual(
            MiniNoteHTML.plainText(from: "<p><a href=\"https://example.com/a?x=1&amp;y=2\">the doc</a></p>"),
            "the doc (https://example.com/a?x=1&y=2)")
    }

    func testMiniNoteBoldAndItalicBecomeMarkers() {
        XCTAssertEqual(MiniNoteHTML.plainText(from: "<p>a <b>bold </b>word and <i>slanted</i></p>"), "a **bold** word and *slanted*")
        XCTAssertEqual(MiniNoteHTML.plainText(from: "<p><b></b>plain</p>"), "plain", "empty bold leaves no markers")
        XCTAssertEqual(MiniNoteHTML.plainText(from: "<p><b>one</p><p>two</b></p>"), "**one**\n**two**", "bold across lines is closed on each line")
        XCTAssertEqual(MiniNoteHTML.plainText(from: "<p><u>under</u></p>"), "under")
    }

    func testImportSkipsNotesAlreadyImported() {
        let store = makeStore()
        let created = Date(timeIntervalSinceReferenceDate: 500_000_000)
        let batch = [
            ImportedNote(key: "k1", text: "one", created: created, modified: created.addingTimeInterval(10), starred: true),
            ImportedNote(key: "k2", text: "  ", created: created, modified: created, starred: false),
        ]
        var result = store.importNotes(batch, source: "mininote")
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.skipped, 1, "blank notes are not imported")
        let note = store.library.notes[0]
        XCTAssertEqual(note.createdAt, created)
        XCTAssertEqual(note.updatedAt, created.addingTimeInterval(10))
        XCTAssertTrue(note.starred)

        result = store.importNotes(batch + [ImportedNote(key: "k3", text: "three", created: created, modified: created, starred: false)], source: "mininote")
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(store.library.notes.count, 2)
    }
}

final class RenderingTests: XCTestCase {
    private func html(_ md: String) -> String { MarkdownRenderer.html(from: md) }

    func testHeadingsParagraphsAndEmphasis() {
        XCTAssertEqual(html("# Title\n\nSome **bold** and *italic* and `code <b>`."),
                       "<h1 id=\"title\">Title</h1>\n<p>Some <strong>bold</strong> and <em>italic</em> and <code>code &lt;b&gt;</code>.</p>\n")
        XCTAssertEqual(html("Title\n=====\n\nSub\n---"), "<h1 id=\"title\">Title</h1>\n<h2 id=\"sub\">Sub</h2>\n")
        XCTAssertEqual(html("snake_case_name stays, 2 * 3 * 4 stays"), "<p>snake_case_name stays, 2 * 3 * 4 stays</p>\n")
        XCTAssertEqual(html("a < b & c"), "<p>a &lt; b &amp; c</p>\n")
        XCTAssertEqual(html("#hashtag"), "<p>#hashtag</p>\n")
    }

    func testLinksImagesAndAutolinks() {
        XCTAssertEqual(html("[site](https://example.com/a_b_c \"T\") and ![pic](img.png)"),
                       "<p><a href=\"https://example.com/a_b_c\" title=\"T\">site</a> and <img src=\"img.png\" alt=\"pic\"></p>\n")
        XCTAssertEqual(html("see https://example.com/x?a=1&b=2."),
                       "<p>see <a href=\"https://example.com/x?a=1&amp;b=2\">https://example.com/x?a=1&amp;b=2</a>.</p>\n")
        XCTAssertEqual(html("[ref][r]\n\n[r]: https://example.com"), "<p><a href=\"https://example.com\">ref</a></p>\n")
        XCTAssertEqual(html("[x](javascript:alert(1))"), "<p><a href=\"#\">x</a></p>\n")
    }

    func testFencedCodeIsEscapedAndNotInterpreted() {
        XCTAssertEqual(html("```swift\nlet a = \"<b>\" // **not bold**\n```\nafter"),
                       "<pre><code class=\"language-swift\">let a = &quot;&lt;b&gt;&quot; // **not bold**</code></pre>\n<p>after</p>\n")
    }

    func testListsNestedAndTasks() {
        XCTAssertEqual(html("- one\n- two\n  - inner\n- three"),
                       "<ul>\n<li>one</li>\n<li>two\n<ul>\n<li>inner</li>\n</ul></li>\n<li>three</li>\n</ul>\n")
        XCTAssertEqual(html("3. a\n4. b"), "<ol start=\"3\">\n<li>a</li>\n<li>b</li>\n</ol>\n")
        XCTAssertEqual(html("- [x] done\n- [ ] todo"),
                       "<ul>\n<li class=\"task\"><input type=\"checkbox\" disabled checked> done</li>\n<li class=\"task\"><input type=\"checkbox\" disabled> todo</li>\n</ul>\n")
    }

    func testTableQuoteRuleAndFrontMatter() {
        XCTAssertEqual(html("| A | B |\n|---|--:|\n| 1 | 2 |"),
                       "<table>\n<thead><tr><th>A</th><th style=\"text-align:right\">B</th></tr></thead>\n<tbody>\n<tr><td>1</td><td style=\"text-align:right\">2</td></tr>\n</tbody></table>\n")
        XCTAssertEqual(html("> quoted\n> more\n\n---"), "<blockquote>\n<p>quoted\nmore</p>\n</blockquote>\n<hr>\n")
        XCTAssertEqual(html("---\ntitle: x\n---\nbody"), "<pre class=\"frontmatter\">title: x</pre>\n<p>body</p>\n")
    }

    private func kinds(_ code: String, _ file: String) -> [String] {
        let ns = code as NSString
        return SyntaxHighlighter.tokens(in: code, language: Languages.language(forFileNamed: file)!)
            .map { "\($0.kind.rawValue):\(ns.substring(with: $0.range))" }
    }

    func testSwiftTokens() {
        XCTAssertEqual(kinds("let x = 42 // note \"q\"\nlet s: String = \"a // b\"", "a.swift"),
                       ["keyword:let", "number:42", "comment:// note \"q\"", "keyword:let", "type:String", "string:\"a // b\""])
        XCTAssertEqual(kinds("/* multi\nline */ func f() {}", "a.swift"), ["comment:/* multi\nline */", "keyword:func"])
    }

    func testPythonAndShellTokens() {
        XCTAssertEqual(kinds("def f():\n    '''doc\n    string'''\n    return None  # it's fine", "a.py"),
                       ["keyword:def", "string:'''doc\n    string'''", "keyword:return", "keyword:None", "comment:# it's fine"])
        XCTAssertEqual(kinds("echo \"$HOME\" $USER # hi", "run.sh"), ["keyword:echo", "string:\"$HOME\"", "type:$USER", "comment:# hi"])
    }

    func testJSONAndMarkdownTokens() {
        XCTAssertEqual(kinds("{\"a\": \"b\", \"n\": 1.5, \"t\": true}", "x.json"),
                       ["keyword:\"a\"", "string:\"b\"", "keyword:\"n\"", "number:1.5", "keyword:\"t\"", "type:true"])
        XCTAssertEqual(kinds("# Head\ntext `code` here", "README.md"), ["heading:# Head", "string:`code`"])
    }

    func testLanguageLookup() {
        XCTAssertEqual(Languages.language(forFileNamed: "Dockerfile")?.name, "Dockerfile")
        XCTAssertEqual(Languages.language(forFileNamed: "App.TSX")?.name, "JavaScript")
        XCTAssertNil(Languages.language(forFileNamed: "notes.txt"))
        XCTAssertTrue(Languages.isMarkdown(fileNamed: "README.MD"))
    }

    func testUnicodeRangesStayAligned() {
        let code = "let s = \"héllo 👋\" // done"
        let ns = code as NSString
        let tokens = SyntaxHighlighter.tokens(in: code, language: Languages.language(forFileNamed: "a.swift")!)
        XCTAssertEqual(tokens.map { ns.substring(with: $0.range) }, ["let", "\"héllo 👋\"", "// done"])
    }
}

final class MiniNoteDatabaseTests: XCTestCase {
    /// Runs against a real Mini Note database when MININOTE_DB points at one; skipped otherwise.
    func testReadsARealDatabase() throws {
        guard let path = ProcessInfo.processInfo.environment["MININOTE_DB"] else {
            throw XCTSkip("Set MININOTE_DB to a Notes.sqlite file to run this test")
        }
        let notes = try MiniNoteImporter.readNotes(from: URL(fileURLWithPath: path))
        XCTAssertFalse(notes.isEmpty)
        XCTAssertEqual(Set(notes.map(\.key)).count, notes.count, "keys are unique")
        let leftovers = notes.filter { $0.text.range(of: #"</?(p|a|b|i|u)\b[^>]*>"#, options: .regularExpression) != nil }
        let withMarkers = notes.filter { $0.text.contains("**") }.count
        let earliest = notes.map(\.created).min()!, latest = notes.map(\.created).max()!
        print("MININOTE: \(notes.count) notes, \(notes.filter(\.starred).count) starred, \(notes.filter { $0.text.isEmpty }.count) empty, \(leftovers.count) with leftover tags, \(withMarkers) with bold markers, created \(earliest) … \(latest)")
        // A few leftovers are expected: notes where HTML was typed as text keep those tags literally.
        XCTAssertLessThan(leftovers.count, max(notes.count / 50, 5))
    }

    func testMissingDatabaseIsReported() {
        XCTAssertThrowsError(try MiniNoteImporter.readNotes(from: URL(fileURLWithPath: "/nonexistent/Notes.sqlite")))
    }
}

final class ExpiryTextTests: XCTestCase {
    func testTimeLeftLabels() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func left(_ seconds: TimeInterval) -> String { ExpiryText.remaining(until: now.addingTimeInterval(seconds), now: now) }
        XCTAssertEqual(left(-5), "now")
        XCTAssertEqual(left(30), "under a minute")
        XCTAssertEqual(left(90), "2 min")
        XCTAssertEqual(left(3600), "1 hour")
        XCTAssertEqual(left(5 * 3600 + 60), "5 hours")
        XCTAssertEqual(left(6 * 86_400 + 300), "6 days")
        XCTAssertEqual(left(31 * 86_400), "31 days")
        XCTAssertEqual(left(365 * 86_400), "12 months")
    }
}

final class LabelAndVaultTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("MyNotesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private var file: URL { dir.appendingPathComponent("notes.json") }

    private func makeStore() -> NotesStore {
        let store = NotesStore(fileURL: file, saveDelay: 60)
        store.passwordIterations = 1_000
        return store
    }

    // MARK: Several topics and colours

    func testANoteCanCarrySeveralTopics() {
        let store = makeStore()
        let work = store.addGroup(name: "Work")
        let cortex = store.addTopic(name: "Cortex", groupID: work)
        let pitch = store.addTopic(name: "Pitch", groupID: work)
        let home = store.addTopic(name: "Home")
        let id = store.createNote(text: "Shared note", topicID: pitch)
        store.assignTopic(cortex, to: [id])
        store.assignTopic(home, to: [id])
        store.assignTopic(home, to: [id])
        XCTAssertEqual(store.note(id)?.topicIDs, [pitch, cortex, home])

        for topic in [cortex, pitch, home] {
            XCTAssertEqual(store.notes(filter: .topic(topic)).map(\.id), [id])
        }
        XCTAssertEqual(store.notes(filter: .group(work)).map(\.id), [id])
        XCTAssertTrue(store.notes(filter: .unfiled).isEmpty)
        XCTAssertEqual(store.notes(filter: .all, search: "cortex").map(\.id), [id])
        XCTAssertEqual(store.notes(filter: .all, search: "home").map(\.id), [id])

        let counts = store.counts()
        XCTAssertEqual(counts.byTopic[cortex], 1)
        XCTAssertEqual(counts.byTopic[home], 1)
        XCTAssertEqual(counts.byGroup[work], 1, "two topics in one group count the note once")

        let sections = store.sections(store.notes(filter: .all), grouping: .topic)
        XCTAssertEqual(sections.map(\.title), ["Cortex"], "listed once, under the first topic by name")

        let md = Exporter(library: store.library).markdown(for: store.note(id)!)
        XCTAssertTrue(md.contains("topics: [\"Cortex\", \"Home\", \"Pitch\"]\n"), md)

        store.unassignTopic(pitch, from: [id])
        store.deleteTopic(cortex)
        XCTAssertEqual(store.note(id)?.topicIDs, [home])
        store.setTopic([id], nil)
        XCTAssertEqual(store.notes(filter: .unfiled).map(\.id), [id])
    }

    func testANoteCanSitInSeveralGroupsAndOnlyThoseGroups() {
        let store = makeStore()
        let work = store.addGroup(name: "Work")
        let personal = store.addGroup(name: "Personal")
        let travel = store.addGroup(name: "Travel")
        let trips = store.addTopic(name: "Trips", groupID: travel)

        // A note made while looking at a group belongs to that group and to no other.
        let inWork = store.createNote(text: "Quarterly plan", groupID: work)
        XCTAssertEqual(store.notes(filter: .group(work)).map(\.id), [inWork])
        XCTAssertTrue(store.notes(filter: .group(personal)).isEmpty)
        XCTAssertTrue(store.notes(filter: .group(travel)).isEmpty)
        XCTAssertTrue(store.notes(filter: .unfiled).isEmpty)

        store.assignGroup(personal, to: [inWork])
        store.assignTopic(trips, to: [inWork])
        XCTAssertEqual(store.groupIDs(of: store.note(inWork)!), [work, personal, travel])
        for group in [work, personal, travel] {
            XCTAssertEqual(store.notes(filter: .group(group)).map(\.id), [inWork])
            XCTAssertEqual(store.counts().byGroup[group], 1)
        }
        XCTAssertEqual(store.notes(filter: .all, search: "personal").map(\.id), [inWork])
        let md = Exporter(library: store.library).markdown(for: store.note(inWork)!)
        XCTAssertTrue(md.contains("groups: [\"Personal\", \"Travel\", \"Work\"]\n"), md)

        store.unassignGroup(work, from: [inWork])
        XCTAssertTrue(store.notes(filter: .group(work)).isEmpty)
        store.deleteGroup(personal)
        XCTAssertEqual(store.note(inWork)?.groupIDs, [])
        XCTAssertEqual(store.groupIDs(of: store.note(inWork)!), [travel], "still in Travel through its topic")
        store.flush()
        XCTAssertEqual(makeStore().notes(filter: .group(travel)).map(\.id), [inWork])
        store.clearTopicsAndGroups([inWork])
        XCTAssertEqual(store.notes(filter: .unfiled).map(\.id), [inWork])
    }

    func testATopicInsideAGroupCanBecomeItsOwnGroup() {
        let store = makeStore()
        let personal = store.addGroup(name: "Personal")
        let business = store.addTopic(name: "Business", groupID: personal)
        let note = store.createNote(text: "Invoice ideas", topicID: business)
        XCTAssertEqual(store.notes(filter: .group(personal)).map(\.id), [note], "before: it shows under Personal too")

        let group = store.convertTopicToGroup(business)
        XCTAssertEqual(store.sortedGroups.map(\.name), ["Business", "Personal"])
        XCTAssertTrue(store.library.topics.isEmpty)
        XCTAssertEqual(store.notes(filter: .group(group!)).map(\.id), [note])
        XCTAssertTrue(store.notes(filter: .group(personal)).isEmpty, "after: the two groups are independent")
        XCTAssertNil(store.convertTopicToGroup(business))
    }

    func testVIPNotesStayOnTopOfEveryOrderAndGrouping() {
        let store = makeStore()
        let topic = store.addTopic(name: "Alpha")
        let apple = store.createNote(text: "Apple", topicID: topic)
        let vip = store.createNote(text: "Zebra — the one that matters")
        let mango = store.createNote(text: "Mango")
        store.setText(apple, "Apple, edited last")   // newest edit, and first by title
        store.setVIP([vip], true)

        for sort in NoteSort.allCases {
            XCTAssertEqual(store.notes(filter: .all, sort: sort).first?.id, vip, "\(sort)")
        }
        XCTAssertEqual(store.notes(filter: .all, sort: .title).map(\.id), [vip, apple, mango])
        XCTAssertEqual(store.notes(filter: .vip).map(\.id), [vip])
        XCTAssertEqual(store.counts().vip, 1)

        let sections = store.sections(store.notes(filter: .all, sort: .title), grouping: .topic)
        XCTAssertEqual(sections.map(\.title), ["VIP", "Alpha", "No Topic"])
        XCTAssertEqual(sections.first?.notes.map(\.id), [vip])
        XCTAssertEqual(store.sections(store.notes(filter: .all), grouping: .none).first?.notes.first?.id, vip)

        store.flush()
        XCTAssertTrue(makeStore().note(vip)?.vip == true)
        XCTAssertTrue(Exporter(library: store.library).markdown(for: store.note(vip)!).contains("vip: true\n"))
        store.setVIP([vip], false)
        XCTAssertEqual(store.notes(filter: .all, sort: .title).first?.id, apple)
        store.trash([apple])
        store.setVIP([apple], true)
        XCTAssertEqual(store.notes(filter: .trash).map(\.id), [apple])
    }

    func testReferencesSitInsideTheText() {
        let store = makeStore()
        let id = store.createNote(text: "Plan\nsecond line")
        let link = Reference(kind: .web, title: "Docs", location: "https://example.com/docs", comment: "read this")
        let folder = Reference(kind: .folder, title: "App", location: "/tmp/App")
        store.addReference(link, to: id)
        store.addReference(folder, to: id)

        // References made without a place count as sitting at the end.
        XCTAssertEqual(store.note(id)!.placedText, "Plan\nsecond line\n\(ReferenceMarks.mark(link.id))\n\(ReferenceMarks.mark(folder.id))")
        XCTAssertEqual(store.note(id)!.plainText, "Plan\nsecond line")

        // The editor saves the text with the folder's card moved under the title.
        let body = "Plan\n\(ReferenceMarks.mark(folder.id))\nsecond line\n\(ReferenceMarks.mark(link.id))\n"
        store.setBody(id, body)
        var note = store.note(id)!
        XCTAssertEqual(note.text, body)
        XCTAssertEqual(note.placedText, body)
        XCTAssertEqual(note.references.count, 2)
        XCTAssertEqual(note.title, "Plan")
        XCTAssertEqual(note.preview, "second line")
        XCTAssertEqual(note.plainText, "Plan\nsecond line\n")
        XCTAssertTrue(store.notes(filter: .all, search: "read this").contains { $0.id == id })
        XCTAssertFalse(store.notes(filter: .all, search: "ref").contains { $0.id == id }, "marks are not searched")

        // Deleting a card deletes its reference; Undo brings both back.
        let without = "Plan\nsecond line\n\(ReferenceMarks.mark(link.id))\n"
        store.setBody(id, without)
        XCTAssertEqual(store.note(id)!.references.map(\.id), [link.id])
        store.setBody(id, body)
        XCTAssertEqual(Set(store.note(id)!.references.map(\.id)), [link.id, folder.id])
        XCTAssertEqual(store.note(id)!.references.first { $0.id == folder.id }?.title, "App")

        // A card cut from one note and pasted into another moves the reference.
        let other = store.createNote(text: "Other")
        store.setBody(id, without)
        store.setBody(other, "Other\n\(ReferenceMarks.mark(folder.id))")
        XCTAssertEqual(store.note(other)!.references.map(\.title), ["App"])

        // The remove button takes the mark away too.
        store.removeReference(noteID: id, refID: link.id)
        note = store.note(id)!
        XCTAssertTrue(note.references.isEmpty)
        XCTAssertEqual(note.text, "Plan\nsecond line\n")

        // A note that is only a reference is named after it.
        let only = store.createNote()
        store.addReference(link, to: only)
        store.setBody(only, ReferenceMarks.mark(link.id) + "\n")
        XCTAssertEqual(store.note(only)!.title, "Docs")
        XCTAssertFalse(store.note(only)!.isEmpty)
    }

    func testExportWritesReferencesWhereTheySit() {
        let store = makeStore()
        let id = store.createNote(text: "Trip")
        let link = Reference(kind: .web, title: "Map", location: "https://example.com/map", comment: "the route")
        let file = Reference(kind: .file, title: "ticket.pdf", location: "/tmp/ticket.pdf")
        store.addReference(link, to: id)
        store.addReference(file, to: id)
        // Set outside the editor, so the ticket keeps its reference without a place in the text.
        store.setText(id, "Trip\n\(ReferenceMarks.mark(link.id))\nafter the map")

        let markdown = Exporter(library: store.library).markdown(for: store.note(id)!)
        let map = markdown.range(of: "[Map](https://example.com/map)")
        let after = markdown.range(of: "after the map")
        XCTAssertNotNil(map)
        XCTAssertTrue(map!.lowerBound < after!.lowerBound, "the link is written where its card sits")
        XCTAssertTrue(markdown.contains("> the route"))
        XCTAssertTrue(markdown.contains("## References"), "a reference with no place is still listed")
        XCTAssertTrue(markdown.contains("ticket.pdf"))
        XCTAssertFalse(markdown.contains("[[ref:"))
    }

    func testPastedPathsOfRealFilesAndFolders() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mynotes paths \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("plan.md")
        try "x".write(to: file, atomically: true, encoding: .utf8)

        XCTAssertEqual(ReferenceFactory.existingPaths(inPasted: folder.path)?.map(\.path), [folder.standardizedFileURL.path])
        XCTAssertEqual(ReferenceFactory.existingPaths(inPasted: "  \(folder.path)\n\(file.path)\n")?.count, 2)
        XCTAssertEqual(ReferenceFactory.existingPaths(inPasted: "\"\(file.path)\"")?.count, 1)
        XCTAssertEqual(ReferenceFactory.existingPaths(inPasted: file.path.replacingOccurrences(of: " ", with: "\\ "))?.count, 1)
        XCTAssertEqual(ReferenceFactory.existingPaths(inPasted: file.absoluteString)?.count, 1)
        XCTAssertNil(ReferenceFactory.existingPaths(inPasted: "/no/such/place/anywhere"))
        XCTAssertNil(ReferenceFactory.existingPaths(inPasted: "see \(folder.path)"), "a sentence stays text")
        XCTAssertNil(ReferenceFactory.existingPaths(inPasted: "/"))
        XCTAssertNil(ReferenceFactory.existingPaths(inPasted: "and/or"))
    }

    func testOlderLibrariesWithOneTopicStillLoad() throws {
        let topic = UUID()
        let note = UUID()
        let json = """
            {"version":1,"topics":[{"id":"\(topic)","name":"Old"}],
             "notes":[{"id":"\(note)","text":"From before","createdAt":"2026-01-02T03:04:05Z","topicID":"\(topic)"}]}
            """
        let library = try LibraryCoding.decode(Data(json.utf8))
        XCTAssertEqual(library.notes.first?.topicIDs, [topic])
        XCTAssertNil(library.notes.first?.color)
        let again = try LibraryCoding.decode(try LibraryCoding.encode(library))
        XCTAssertEqual(again.notes.first?.topicIDs, [topic])
    }

    func testColoursFilterCountAndSurviveAReload() {
        let store = makeStore()
        let topic = store.addTopic(name: "Ideas")
        let a = store.createNote(text: "Red one")
        let b = store.createNote(text: "Blue one")
        store.createNote(text: "Plain")
        store.setColor([a], .red)
        store.setColor([b], .blue)
        store.setTopicColor(topic, .green)
        store.flush()

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.note(a)?.color, .red)
        XCTAssertEqual(reloaded.topic(topic)?.color, .green)
        XCTAssertEqual(reloaded.notes(filter: .color(.blue)).map(\.id), [b])
        XCTAssertEqual(reloaded.counts().byColor, [.red: 1, .blue: 1])
        reloaded.setColor([a, b], nil)
        XCTAssertTrue(reloaded.counts().byColor.isEmpty)
        XCTAssertTrue(Exporter(library: store.library).markdown(for: store.note(a)!).contains("colour: red\n"))
    }

    // MARK: Encrypted notes

    func testAnEncryptedNoteIsUnreadableOnDiskAndOpensWithThePassword() throws {
        let store = makeStore()
        let secret = store.createNote(text: "Bank details\nsort code 12-34-56")
        store.addReference(Reference(kind: .web, title: "Portal", location: "https://bank.example/login", comment: "use the blue fob"), to: secret)
        let plain = store.createNote(text: "Shopping list")
        store.flush()
        // The copy kept from a clean load must not keep the old readable text either.
        let backup = dir.appendingPathComponent("notes.backup.json")
        try FileManager.default.copyItem(at: file, to: backup)

        XCTAssertEqual(store.encrypt([secret]), 0, "nothing can be encrypted before a password exists")
        XCTAssertTrue(store.createVault(password: "correct horse"))
        XCTAssertFalse(store.createVault(password: "another"), "a second password cannot replace the first")
        XCTAssertEqual(store.encrypt([secret]), 1)
        XCTAssertEqual(store.note(secret)?.title, "Bank details", "still readable while unlocked")

        // The title is kept readable so the note can be told apart while locked. Nothing else is.
        for url in [file, backup] {
            let saved = try String(contentsOf: url, encoding: .utf8)
            for leak in ["12-34-56", "sort code", "bank.example", "Portal", "blue fob", "correct horse"] {
                XCTAssertFalse(saved.contains(leak), "\(leak) leaked into \(url.lastPathComponent)")
            }
            XCTAssertTrue(saved.contains("Bank details"))
            XCTAssertTrue(saved.contains("Shopping list"))
        }

        let reloaded = makeStore()
        XCTAssertFalse(reloaded.isUnlocked)
        XCTAssertTrue(reloaded.hasVault)
        XCTAssertEqual(reloaded.note(secret)?.title, "Bank details", "a locked note shows its title")
        XCTAssertEqual(reloaded.note(secret)?.preview, "", "but nothing of what follows")
        XCTAssertEqual(reloaded.note(secret)?.text, "")
        XCTAssertEqual(reloaded.note(secret)?.references, [])
        XCTAssertEqual(reloaded.notes(filter: .encrypted).map(\.id), [secret])
        XCTAssertEqual(reloaded.notes(filter: .all, search: "bank").map(\.id), [secret], "a locked note is found by its title")
        XCTAssertTrue(reloaded.notes(filter: .all, search: "sort code").isEmpty, "and not by what is inside")
        XCTAssertFalse(reloaded.discardIfEmpty(secret), "a locked note looks empty but must never be thrown away")
        reloaded.setText(secret, "overwritten while locked")
        XCTAssertEqual(reloaded.note(secret)?.text, "", "a locked note cannot be changed")

        XCTAssertFalse(reloaded.unlock(password: "wrong"))
        XCTAssertFalse(reloaded.isUnlocked)
        XCTAssertTrue(reloaded.unlock(password: "correct horse"))
        XCTAssertEqual(reloaded.note(secret)?.text, "Bank details\nsort code 12-34-56")
        XCTAssertEqual(reloaded.note(secret)?.references.first?.comment, "use the blue fob")
        XCTAssertEqual(reloaded.notes(filter: .all, search: "sort code").map(\.id), [secret])
        XCTAssertEqual(reloaded.note(plain)?.text, "Shopping list")
    }

    func testEditsToAnOpenEncryptedNoteAreSavedEncrypted() throws {
        let store = makeStore()
        let id = store.createNote(text: "Draft")
        store.createVault(password: "pw")
        store.encrypt([id])
        store.setText(id, "Draft\nnew secret line")
        store.addReference(Reference(kind: .file, title: "Keys", location: "/tmp/keys.txt"), to: id)
        store.flush()
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("new secret line"))

        store.lock()
        XCTAssertFalse(store.isUnlocked)
        XCTAssertEqual(store.note(id)?.text, "")
        XCTAssertTrue(store.note(id)?.isConcealed == true)
        XCTAssertEqual(store.encrypt([id]), 0)

        let reloaded = makeStore()
        XCTAssertTrue(reloaded.unlock(password: "pw"))
        XCTAssertEqual(reloaded.note(id)?.text, "Draft\nnew secret line")
        XCTAssertEqual(reloaded.note(id)?.references.map(\.title), ["Keys"])
    }

    func testChangingThePasswordAndRemovingEncryption() throws {
        let store = makeStore()
        let id = store.createNote(text: "Secret plan")
        store.createVault(password: "old")
        store.encrypt([id])
        XCTAssertFalse(store.changePassword(from: "nope", to: "new"))
        XCTAssertTrue(store.changePassword(from: "old", to: "new"))

        let reloaded = makeStore()
        XCTAssertFalse(reloaded.unlock(password: "old"))
        XCTAssertTrue(reloaded.unlock(password: "new"))
        XCTAssertEqual(reloaded.note(id)?.text, "Secret plan")

        XCTAssertEqual(reloaded.removeEncryption([id]), 1)
        reloaded.flush()
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("Secret plan"))
        XCTAssertFalse(reloaded.note(id)?.isEncrypted == true)
    }

    func testAJSONBackupKeepsEncryptedNotesEncryptedAndOpenable() throws {
        let store = makeStore()
        let id = store.createNote(text: "Vault\nwhat is inside it")
        store.createVault(password: "pw")
        store.encrypt([id])
        let data = try Exporter(library: store.library).json([store.note(id)!])
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("what is inside it"))
        let decoded = try LibraryCoding.decode(data)
        let key = try XCTUnwrap(decoded.vault.flatMap { NoteVault.open($0, password: "pw") })
        let sealed = try XCTUnwrap(decoded.notes.first?.sealed)
        XCTAssertEqual(try NoteVault.unseal(sealed, key: key).text, "Vault\nwhat is inside it")
    }

    // MARK: Pasted addresses

    func testOnlyTextThatIsNothingButAddressesBecomesReferences() {
        XCTAssertEqual(ReferenceFactory.webAddresses(inPasted: " https://example.com/a?b=1 \n")?.map(\.absoluteString), ["https://example.com/a?b=1"])
        XCTAssertEqual(ReferenceFactory.webAddresses(inPasted: "https://a.example\n\nwww.b.example/page")?.map(\.absoluteString),
                       ["https://a.example", "https://www.b.example/page"])
        for text in ["see https://example.com", "notes.txt", "e.g.", "", "https://example.com\nand a remark", "ftp://example.com", "http://"] {
            XCTAssertNil(ReferenceFactory.webAddresses(inPasted: text), text)
        }
    }

    func testPictureWidthIsKeptAndOlderNotesStillLoad() throws {
        var ref = Reference(kind: .file, title: "diagram.png", location: "/tmp/diagram.png")
        ref.displayWidth = 150
        let data = try JSONEncoder().encode(ref)
        XCTAssertEqual(try JSONDecoder().decode(Reference.self, from: data).displayWidth, 150)
        // A reference saved before pictures could be resized has no width.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "displayWidth")
        let older = try JSONSerialization.data(withJSONObject: object)
        XCTAssertNil(try JSONDecoder().decode(Reference.self, from: older).displayWidth)
    }

    func testWelcomeNoteOfAnEarlierVersionIsBroughtUpToDate() throws {
        let first = """
            Welcome to MyNotes

            Click the note icon in the menu bar, or press ⌃⌥N in any app, and start typing. The first line is the title.

            **Organise** — add topics with the + at the bottom left, and gather topics into groups. Sort or group the list by date created, topic or group with the ⇅ button.

            **References** — add a website, document or folder below a note and write your comments beside each one. ⌃⌥B starts a note about the page open in your browser.

            **Disappearing notes** — the hourglass makes a note vanish after an hour, a day, a month, or on a date you pick.

            **Several at once** — ⌘-click or ⇧-click notes to delete, move or export them together.

            **Export and import** — the gear at the bottom left exports everything as Markdown or JSON, and imports your notes from Mini Note.

            **Read files** — Markdown and code files open in a reader with preview, line numbers and syntax colours.
            """
        let second = """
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
        XCTAssertTrue(WelcomeNote.isEarlierVersion(first))
        XCTAssertTrue(WelcomeNote.isEarlierVersion(second))
        XCTAssertFalse(WelcomeNote.isEarlierVersion(WelcomeNote.text))
        XCTAssertTrue(ReferenceMarks.ids(in: WelcomeNote.text).isEmpty)

        let store = makeStore()
        let untouched = store.createNote(text: first)
        let edited = store.createNote(text: first + "\n\nMy own line.")
        let other = store.createNote(text: "Shopping")
        let editedAt = store.note(untouched)?.updatedAt
        XCTAssertNil(store.welcomeNoteID)

        XCTAssertEqual(store.refreshWelcomeNote(), 1)
        XCTAssertEqual(store.note(untouched)?.text, WelcomeNote.text)
        XCTAssertEqual(store.note(untouched)?.updatedAt, editedAt, "the note keeps its place in the list")
        XCTAssertEqual(store.note(edited)?.text, first + "\n\nMy own line.", "a welcome note you changed is yours")
        XCTAssertEqual(store.note(other)?.text, "Shopping")
        XCTAssertEqual(store.welcomeNoteID, untouched)
        XCTAssertEqual(store.refreshWelcomeNote(), 0)
    }

    func testTitlesOfLockedNotesCanBeHiddenAndComeBack() throws {
        let store = makeStore()
        let secret = store.createNote(text: "# Bank details\nsort code 12-34-56")
        let topic = store.addTopic(name: "Money")
        store.assignTopic(topic, to: [secret])
        XCTAssertTrue(store.createVault(password: "correct horse"))
        XCTAssertEqual(store.encrypt([secret]), 1)
        let backup = dir.appendingPathComponent("notes.backup.json")
        try? FileManager.default.removeItem(at: backup)
        try FileManager.default.copyItem(at: file, to: backup)

        // Editing the title while unlocked changes the title that is kept.
        store.setText(secret, "Savings account\nsort code 12-34-56")
        store.lock()
        XCTAssertEqual(store.note(secret)?.title, "Savings account")
        XCTAssertEqual(store.notes(filter: .topic(topic)).map(\.id), [secret], "a locked note stays under its topic")
        let later = store.addTopic(name: "Paperwork")
        store.assignTopic(later, to: [secret])
        XCTAssertEqual(store.notes(filter: .topic(later)).map(\.id), [secret], "a locked note can be filed under another topic")
        XCTAssertEqual(store.notes(filter: .all, search: "money").map(\.id), [secret], "and is found by its topic")

        // Hidden: the title goes from the notes file and from the copy kept beside it, even while locked.
        store.setShowsLockedTitles(false)
        XCTAssertEqual(store.note(secret)?.title, "Encrypted note")
        for url in [file, backup] {
            let saved = try String(contentsOf: url, encoding: .utf8)
            XCTAssertFalse(saved.contains("Savings account"), "the title is still in \(url.lastPathComponent)")
            XCTAssertFalse(saved.contains("Bank details"))
        }
        let hidden = makeStore()
        XCTAssertEqual(hidden.note(secret)?.title, "Encrypted note")
        XCTAssertTrue(hidden.notes(filter: .all, search: "savings").isEmpty)
        XCTAssertTrue(hidden.unlock(password: "correct horse"))
        hidden.setText(secret, "Savings account\nnew sort code")
        hidden.lock()
        XCTAssertEqual(hidden.note(secret)?.title, "Encrypted note", "edits do not bring the title back while it is hidden")

        // Shown again: the title is kept from the next unlock on.
        hidden.setShowsLockedTitles(true)
        XCTAssertEqual(hidden.note(secret)?.title, "Encrypted note", "it cannot be read until the notes are unlocked")
        XCTAssertTrue(hidden.unlock(password: "correct horse"))
        hidden.lock()
        XCTAssertEqual(hidden.note(secret)?.title, "Savings account")

        // Removing the encryption leaves no separate title behind.
        XCTAssertTrue(hidden.unlock(password: "correct horse"))
        XCTAssertEqual(hidden.removeEncryption([secret]), 1)
        XCTAssertNil(hidden.note(secret)?.lockedTitle)
        XCTAssertEqual(hidden.note(secret)?.title, "Savings account")
    }

    func testALockedNoteCannotBeDeletedUntilItIsUnlocked() throws {
        let store = makeStore()
        let secret = store.createNote(text: "Bank details\nsort code 12-34-56")
        let plain = store.createNote(text: "Shopping list")
        XCTAssertTrue(store.createVault(password: "correct horse"))
        XCTAssertEqual(store.encrypt([secret]), 1)
        store.lock()
        XCTAssertTrue(store.hasLockedNotes(among: [secret, plain]))
        XCTAssertFalse(store.hasLockedNotes(among: [plain]))

        // Locked: no way to the Trash, out of the library, or onto a timer.
        store.trash([secret, plain])
        XCTAssertEqual(store.note(secret)?.isTrashed, false, "a locked note is not moved to the Trash")
        XCTAssertEqual(store.note(plain)?.isTrashed, true, "the ordinary note beside it is")
        store.deletePermanently([secret])
        XCTAssertNotNil(store.note(secret), "a locked note is not deleted")
        store.setExpiry([secret], store.now().addingTimeInterval(-60))
        XCTAssertNil(store.note(secret)?.expiresAt, "a locked note cannot be set to disappear")
        store.sweep()
        XCTAssertNotNil(store.note(secret))

        // Unlocked: it can be trashed. Locked again in the Trash, it cannot be deleted for good.
        XCTAssertTrue(store.unlock(password: "correct horse"))
        XCTAssertFalse(store.hasLockedNotes(among: [secret]))
        store.trash([secret])
        XCTAssertEqual(store.note(secret)?.isTrashed, true)
        store.lock()
        store.emptyTrash()
        XCTAssertNotNil(store.note(secret), "emptying the Trash keeps a locked note")
        XCTAssertNil(store.note(plain), "and deletes the rest")
        store.restore([secret])
        XCTAssertEqual(store.note(secret)?.isTrashed, false, "a locked note can be taken back out of the Trash")

        XCTAssertTrue(store.unlock(password: "correct horse"))
        store.deletePermanently([secret])
        XCTAssertNil(store.note(secret))
    }
}

final class SearchTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mynotes-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeStore() -> NotesStore {
        let store = NotesStore(fileURL: dir.appendingPathComponent("notes.json"), saveDelay: 60)
        store.passwordIterations = 1_000
        return store
    }

    func testSearchLooksInTitlesBodiesCardsAndNames() {
        let store = makeStore()
        let plan = store.createNote(text: "# Quarterly planning\nThe budget for the Zürich offsite is approved.")
        let travel = store.createNote(text: "Zurich travel\nFlights and hotel.")
        let reading = store.createNote(text: "Reading list")
        store.addReference(Reference(kind: .web, title: "Swift concurrency guide", location: "https://example.com/concurrency", comment: "Read the part about actors\nbefore the offsite"), to: reading)
        let group = store.addGroup(name: "Clients")
        let topic = store.addTopic(name: "Acme", groupID: group)
        store.assignTopic(topic, to: [travel])
        func found(_ search: String) -> [UUID] { store.notes(filter: .all, search: search).map(\.id) }

        XCTAssertEqual(found("PLANNING"), [plan], "title, whatever the case")
        XCTAssertEqual(found("budget approved"), [plan], "every word, anywhere in the body")
        XCTAssertEqual(found("budget hotel"), [], "not when the words are in different notes")
        XCTAssertEqual(found("concurrency guide"), [reading], "card title")
        XCTAssertEqual(found("actors"), [reading], "card comment")
        XCTAssertEqual(found("example.com"), [reading], "card address")
        XCTAssertEqual(found("acme"), [travel], "topic name")
        XCTAssertEqual(found("clients"), [travel], "the name of the topic's group")
        XCTAssertEqual(found("zurich"), [travel, plan], "accents ignored; the note with the word in its title comes first")
        XCTAssertEqual(Set(found("offsite")), [plan, reading])
        XCTAssertEqual(found("xyzzy"), [])

        // What was found before is not remembered once the note changes.
        store.setText(plan, "# Quarterly planning\nThe budget was moved to Geneva.")
        XCTAssertEqual(found("zurich"), [travel])
        XCTAssertEqual(found("geneva"), [plan])
        store.updateReference(noteID: reading, refID: store.note(reading)!.references[0].id) { $0.comment = "Skip the part about actors, read tasks" }
        XCTAssertEqual(found("tasks"), [reading])
        XCTAssertEqual(found("offsite"), [])
    }

    func testEmailCards() throws {
        // What Mail puts on a dragged message, with and without the two slashes.
        XCTAssertNotNil(ReferenceFactory.messageURL(from: "message:%3CABC.123@mail.example.com%3E"))
        XCTAssertNotNil(ReferenceFactory.messageURL(from: " message://%3CABC.123@mail.example.com%3E\n"))
        XCTAssertNil(ReferenceFactory.messageURL(from: "message:"))
        XCTAssertNil(ReferenceFactory.messageURL(from: "https://example.com"))
        XCTAssertNil(ReferenceFactory.messageURL(from: "message: see you at five"))
        XCTAssertNil(ReferenceFactory.webURL(from: "message:%3CABC@x%3E"), "an email link is not a web page")

        let card = try XCTUnwrap(ReferenceFactory.email(from: "message:%3CABC.123@mail.example.com%3E", title: " Invoice for March "))
        XCTAssertEqual(card.kind, .email)
        XCTAssertEqual(card.title, "Invoice for March")
        XCTAssertEqual(card.location, "message:%3CABC.123@mail.example.com%3E")
        XCTAssertEqual(ReferenceFactory.email(from: "message:%3CABC@x%3E")?.title, "Email", "a name when Mail gives no subject")
        let resolved = ReferenceFactory.resolve(card)
        XCTAssertTrue(resolved.exists)
        XCTAssertEqual(resolved.url?.scheme, "message")

        // The link for a message id read from Mail; odd characters in the id are escaped.
        XCTAssertEqual(ReferenceFactory.messageLink(id: "ABC.123@mail.example.com"), "message://%3CABC.123@mail.example.com%3E")
        XCTAssertEqual(ReferenceFactory.messageLink(id: "<a+b/c=d@x.com>"), "message://%3Ca%2Bb%2Fc%3Dd@x.com%3E")
        XCTAssertNil(ReferenceFactory.messageLink(id: "  "))
        XCTAssertEqual(ReferenceFactory.messageAddresses(inPasted: "message:%3Ca@x%3E\nmessage:%3Cb@x%3E")?.count, 2)
        XCTAssertNil(ReferenceFactory.messageAddresses(inPasted: "message:%3Ca@x%3E and some words"))

        // Kept, found by search, and written out as a link.
        let store = makeStore()
        let id = store.createNote(text: "Suppliers")
        store.addReference(card, to: id)
        store.flush()
        let reloaded = makeStore()
        XCTAssertEqual(reloaded.note(id)?.references.first?.kind, .email)
        XCTAssertEqual(reloaded.notes(filter: .all, search: "invoice march").map(\.id), [id])
        XCTAssertEqual(reloaded.note(id)?.searchMatch(words: ["invoice"]), SearchMatch(place: .card, line: "Invoice for March"))
        XCTAssertTrue(Exporter.markdown(for: card).contains("[Invoice for March](message:%3CABC.123@mail.example.com%3E)"))
    }

    func testTheRowShowsTheLineThatWasFound() {
        let filler = (1...30).map { "Line \($0)" }.joined(separator: "\n")
        let long = "A sentence that goes on for quite a while before it gets to the word everybody was looking for, which is marzipan."
        var note = Note(text: "Planning\nSecond line\n\(filler)\n- The budget is approved\n\(long)")
        note.references = [Reference(kind: .web, title: "Guide", location: "https://example.com/x", comment: "first line\nread about actors")]

        XCTAssertEqual(note.searchMatch(words: ["planning"]), SearchMatch(place: .title))
        XCTAssertEqual(note.searchMatch(words: ["BUDGET"]), SearchMatch(place: .body, line: "The budget is approved"), "the line, without its list mark")
        XCTAssertEqual(note.searchMatch(words: ["planning", "budget"]), SearchMatch(place: .body, line: "The budget is approved"), "the word the title does not show")
        XCTAssertEqual(note.searchMatch(words: ["actors"]), SearchMatch(place: .card, line: "read about actors"))
        XCTAssertEqual(note.searchMatch(words: ["example.com"]), SearchMatch(place: .card, line: "https://example.com/x"))
        XCTAssertNil(note.searchMatch(words: ["nowhere"]))
        XCTAssertNil(note.searchMatch(words: []))
        let cut = note.searchMatch(words: ["marzipan"])?.line ?? ""
        XCTAssertTrue(cut.hasPrefix("…") && cut.hasSuffix("marzipan.") && cut.count < 60, "a long line is cut to the part with the word: \(cut)")

        let text = "Café society and cafe culture"
        XCTAssertEqual(SearchText.ranges(of: ["cafe", "CULT"], in: text).map { String(text[$0]) }, ["Café", "cafe", "cult"])
        XCTAssertEqual(SearchText.ranges(of: ["soc", "society"], in: text).map { String(text[$0]) }, ["society"], "overlapping finds are one mark")
    }

    func testALockedNoteIsNotFoundByWhatSearchSawWhileItWasOpen() {
        let store = makeStore()
        let secret = store.createNote(text: "Bank details\nsort code 12-34-56")
        XCTAssertTrue(store.createVault(password: "pw"))
        XCTAssertEqual(store.encrypt([secret]), 1)
        XCTAssertEqual(store.notes(filter: .all, search: "sort code").map(\.id), [secret])
        store.lock()
        XCTAssertEqual(store.notes(filter: .all, search: "sort code").map(\.id), [])
        XCTAssertEqual(store.notes(filter: .all, search: "bank").map(\.id), [secret], "still found by its title")
        XCTAssertEqual(store.note(secret)?.searchMatch(words: ["bank"]), SearchMatch(place: .title))
        XCTAssertNil(store.note(secret)?.searchMatch(words: ["sort"]))
    }
}

final class FocusedSearchAndTaskTests: XCTestCase {
    private var dir: URL!
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/London")!
        c.firstWeekday = 2
        return c
    }()
    /// Friday 18 December 2026, 10:00 in London.
    private lazy var now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 10))!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mynotes-focused-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private final class Clock { var now: Date; init(_ now: Date) { self.now = now } }
    private lazy var clock = Clock(now)

    private func makeStore() -> NotesStore {
        let clock = self.clock
        return NotesStore(fileURL: dir.appendingPathComponent("notes.json"), saveDelay: 60, now: { clock.now }, calendar: calendar)
    }

    private func day(_ d: Int, _ m: Int, _ y: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d))!
    }

    func testDatesAsTyped() {
        func range(_ text: String) -> Range<Date>? { DateQuery.parse(text, now: now, calendar: calendar) }
        XCTAssertEqual(range("today"), day(18, 12)..<day(19, 12))
        XCTAssertEqual(range("yesterday"), day(17, 12)..<day(18, 12))
        XCTAssertEqual(range("18/12/2026"), day(18, 12)..<day(19, 12), "day first, as in the UK")
        XCTAssertEqual(range("1/12"), day(1, 12)..<day(2, 12), "no year: this year")
        XCTAssertEqual(range("05.03.25"), day(5, 3, 2025)..<day(6, 3, 2025))
        XCTAssertEqual(range("2026-12-01"), day(1, 12)..<day(2, 12))
        XCTAssertEqual(range("2026-11"), day(1, 11)..<day(1, 12))
        XCTAssertEqual(range("3/2025"), day(1, 3, 2025)..<day(1, 4, 2025), "a month and its year")
        XCTAssertEqual(range("2025"), day(1, 1, 2025)..<day(1, 1, 2026))
        XCTAssertEqual(range("dec"), day(1, 12)..<day(1, 1, 2027))
        XCTAssertEqual(range("march-2025"), day(1, 3, 2025)..<day(1, 4, 2025))
        XCTAssertEqual(range("week"), day(14, 12)..<day(21, 12), "the week starting Monday")
        XCTAssertEqual(range("last-month"), day(1, 11)..<day(1, 12))
        XCTAssertEqual(range("7d"), day(12, 12)..<day(19, 12), "the last 7 days, today included")
        XCTAssertEqual(range("1/12..10/12"), day(1, 12)..<day(11, 12), "both days included")
        XCTAssertEqual(range("..1/12"), Date.distantPast..<day(2, 12))
        XCTAssertEqual(range(">15/12"), day(16, 12)..<Date.distantFuture)
        XCTAssertEqual(range("<15/12"), Date.distantPast..<day(15, 12))
        XCTAssertNil(range("31/02/2026"))
        XCTAssertNil(range("10/12..1/12"), "a span that ends before it starts")
        XCTAssertNil(range("soon"))
    }

    func testReadingTheSearchField() {
        let q = SearchQuery.parse("budget title:\"Q4 plan\" body:approved -draft -title:old card:example.com topic:acme date:week created:2026 task:open due:today", now: now, calendar: calendar)
        XCTAssertEqual(q.terms.map { "\($0.negated ? "-" : "")\($0.field.rawValue):\($0.text)" },
                       ["any:budget", "title:Q4 plan", "body:approved", "-any:draft", "-title:old", "card:example.com", "topic:acme"])
        XCTAssertEqual(q.edited, day(14, 12)..<day(21, 12))
        XCTAssertEqual(q.created, day(1, 1)..<day(1, 1, 2027))
        XCTAssertEqual(q.tasks, .open)
        XCTAssertEqual(q.due, day(18, 12)..<day(19, 12))
        XCTAssertTrue(q.problems.isEmpty)
        XCTAssertEqual(q.highlightWords, ["budget", "Q4 plan", "approved"])

        XCTAssertEqual(SearchQuery.parse("https://example.com/a title:", now: now, calendar: calendar).terms.map(\.text), ["https://example.com/a"],
                       "an address is a word, and a field with nothing after it yet is left out")
        XCTAssertEqual(SearchQuery.parse("\"title:literal\"").terms.first?.field, .any, "in quotes it is just text")
        XCTAssertEqual(SearchQuery.parse("TITLE:Zürich").terms.first?.folded, "zurich")
        XCTAssertEqual(SearchQuery.parse("task:invoice").terms.first?.field, .task)
        XCTAssertEqual(SearchQuery.parse("date:soon", now: now, calendar: calendar).problems.count, 1)
        XCTAssertTrue(SearchQuery.parse("   ").isEmpty)
    }

    func testFieldsDatesAndRanking() {
        let store = makeStore()
        let titled = store.createNote(text: "Invoice\nfor the March work")
        let mentioned = store.createNote(text: "Meeting notes\nWe talked about the invoice, the invoice and more invoices.")
        let carded = store.createNote(text: "Suppliers")
        store.addReference(Reference(kind: .email, title: "Invoice for March", location: "message:%3Ca@x%3E"), to: carded)
        let filed = store.createNote(text: "Accounts list")
        let topic = store.addTopic(name: "Invoices")
        store.assignTopic(topic, to: [filed])
        clock.now = day(1, 3)
        let old = store.createNote(text: "Old invoice")
        clock.now = day(2, 3).addingTimeInterval(3600)
        store.setText(old, "Old invoice\ndraft")
        clock.now = now
        func found(_ search: String) -> [UUID] { store.notes(filter: .all, search: search) .map(\.id) }

        XCTAssertEqual(found("invoice").first, titled, "the title that is just the word comes first")
        XCTAssertEqual(Set(found("invoice")), [titled, mentioned, carded, filed, old])
        XCTAssertEqual(Set(found("title:invoice")), [titled, old], "titles only")
        XCTAssertEqual(found("body:invoice"), [mentioned], "the text only, not the title")
        XCTAssertEqual(found("card:invoice"), [carded])
        XCTAssertEqual(found("topic:invoices"), [filed])
        XCTAssertEqual(Set(found("invoice -draft")), [titled, mentioned, carded, filed])
        XCTAssertEqual(found("invoice date:3/2026"), [old], "edited in March 2026")
        XCTAssertEqual(found("date:2/3/2026"), [old])
        XCTAssertEqual(found("created:..1/6"), [old])
        XCTAssertFalse(found("date:today").contains(old))
        XCTAssertEqual(found("title:\"old invoice\""), [old], "a phrase")
        XCTAssertEqual(found("title:\"invoice old\""), [], "in that order only")
        // Several mentions in the text beat one.
        let once = store.createNote(text: "Other\nan invoice once")
        let ranked = found("body:invoice")
        XCTAssertEqual(ranked, [mentioned, once])
    }

    func testTasksInNotes() throws {
        let text = """
        Launch plan
        - [ ] Write the press release due:20/12
        - [x] Book the venue
        * [ ] Send invites due:15/12
        1. [X] Order food
        Not a task: [ ] here
        ```
        - [ ] not a task inside code
        ```
          - [ ] Indented task
        """
        let tasks = Tasks.parse(text, now: now, calendar: calendar)
        XCTAssertEqual(tasks.map(\.text), ["Write the press release", "Book the venue", "Send invites", "Order food", "Indented task"])
        XCTAssertEqual(tasks.map(\.done), [false, true, false, true, false])
        XCTAssertEqual(tasks.map(\.line), [1, 2, 3, 4, 9])
        XCTAssertEqual(tasks[0].due, day(20, 12))
        let progress = Tasks.progress(of: tasks, now: now, calendar: calendar)
        XCTAssertEqual(progress, TaskProgress(done: 2, total: 5, overdue: 1, nextDue: day(15, 12)))
        XCTAssertEqual(progress.open, 3)

        let ticked = try XCTUnwrap(Tasks.toggling(line: 1, in: text))
        XCTAssertTrue(ticked.contains("- [x] Write the press release due:20/12"))
        XCTAssertEqual(Tasks.toggling(line: 2, in: ticked).map { $0.contains("- [ ] Book the venue") }, true)
        XCTAssertNil(Tasks.toggling(line: 0, in: text), "the title is not a task")

        let store = makeStore()
        let epic = store.createNote(text: text)
        let plain = store.createNote(text: "Just words")
        let done = store.createNote(text: "Finished\n- [x] all of it")
        XCTAssertEqual(store.taskProgress(of: store.note(epic)!).open, 3)
        XCTAssertEqual(store.notes(filter: .tasks).map(\.id), [epic], "notes with tasks still to do")
        XCTAssertEqual(store.notes(filter: .all, search: "task:open").map(\.id), [epic])
        XCTAssertEqual(store.notes(filter: .all, search: "task:done").map(\.id), [done])
        XCTAssertEqual(store.notes(filter: .all, search: "task:overdue").map(\.id), [epic])
        XCTAssertEqual(store.notes(filter: .all, search: "due:week").map(\.id), [epic])
        XCTAssertEqual(store.notes(filter: .all, search: "due:tomorrow").map(\.id), [])
        XCTAssertEqual(store.notes(filter: .all, search: "task:venue").map(\.id), [epic])
        XCTAssertEqual(store.note(epic)?.searchMatch(query: SearchQuery.parse("task:open", now: now, calendar: calendar), now: now, calendar: calendar),
                       SearchMatch(place: .task, line: "Write the press release"))
        XCTAssertEqual(store.note(epic)?.searchMatch(words: ["venue"]), SearchMatch(place: .task, line: "Book the venue"))
        XCTAssertFalse(store.notes(filter: .tasks).contains { $0.id == plain })

        store.toggleTask(epic, line: 1)
        store.toggleTask(epic, line: 3)
        store.toggleTask(epic, line: 9)
        XCTAssertEqual(store.taskProgress(of: store.note(epic)!).open, 0, "what was read before is not kept once the note changes")
        XCTAssertTrue(store.notes(filter: .tasks).isEmpty)
        store.setStarred([epic], true)
        store.toggleTask(epic, line: 1)
        let counts = store.counts()
        XCTAssertEqual(counts.openTasks, 1)
        XCTAssertEqual(counts.importantOpenTasks, 1)
        XCTAssertEqual(counts.importantOverdueTasks, 0)
    }

    func testALockedNoteShowsNoTasks() {
        let store = makeStore()
        let secret = store.createNote(text: "Secret plan\n- [ ] the hidden step")
        store.passwordIterations = 1_000
        XCTAssertTrue(store.createVault(password: "pw"))
        XCTAssertEqual(store.encrypt([secret]), 1)
        XCTAssertEqual(store.notes(filter: .tasks).map(\.id), [secret])
        store.lock()
        XCTAssertTrue(store.notes(filter: .tasks).isEmpty)
        XCTAssertTrue(store.notes(filter: .all, search: "task:hidden").isEmpty)
        XCTAssertEqual(store.counts().openTasks, 0)
    }
}

final class DueDateTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/London")!
        return c
    }
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d))!
    }

    func testSettingChangingAndRemovingADate() {
        let now = day(2026, 12, 18)
        let set = { (date: Date?, line: String) in Tasks.settingDue(date, onLine: line, now: now, calendar: self.calendar) }
        XCTAssertEqual(set(day(2026, 12, 21), "- [ ] Send the invoice"), "- [ ] Send the invoice due:2026-12-21")
        XCTAssertEqual(set(day(2027, 1, 8), "- [ ] Send the invoice due:20/12"), "- [ ] Send the invoice due:2027-01-08")
        XCTAssertEqual(set(nil, "- [ ] Send the invoice due:20/12"), "- [ ] Send the invoice")
        XCTAssertEqual(set(nil, "- [ ] Send the invoice"), "- [ ] Send the invoice")
        XCTAssertEqual(set(day(2026, 12, 21), "  1. [x] Done one"), "  1. [x] Done one due:2026-12-21")
        XCTAssertNil(set(day(2026, 12, 21), "Just a line"))
        // Words that only look like a date stay; cards stay at the end.
        XCTAssertEqual(set(day(2026, 12, 21), "- [ ] Finish due:diligence"), "- [ ] Finish due:diligence due:2026-12-21")
        let mark = ReferenceMarks.mark(UUID(uuidString: "11111111-2222-3333-4444-555555555555")!)
        XCTAssertEqual(set(day(2026, 12, 21), "- [ ] Read the brief \(mark)"), "- [ ] Read the brief due:2026-12-21 \(mark)")
        XCTAssertEqual(set(nil, "- [ ] Read the brief due:21/12 \(mark)"), "- [ ] Read the brief \(mark)")
        XCTAssertEqual(set(day(2026, 12, 22), "- [ ] Read the brief \u{FFFC}"), "- [ ] Read the brief due:2026-12-22 \u{FFFC}")

        // What is written is read back as the same day, and the task's words are unchanged.
        let task = Tasks.parse("x\n- [ ] Read the brief due:2026-12-21 \(mark)", now: now, calendar: calendar).first
        XCTAssertEqual(task?.text, "Read the brief")
        XCTAssertEqual(task?.due, day(2026, 12, 21))
    }

    func testQuickDates() {
        let friday = day(2026, 12, 18)
        let choices = Tasks.quickDates(now: friday, calendar: calendar)
        XCTAssertEqual(choices.map(\.label), ["Today", "Tomorrow", "Next Monday", "In a Week"])
        XCTAssertEqual(choices.map(\.date), [day(2026, 12, 18), day(2026, 12, 19), day(2026, 12, 21), day(2026, 12, 25)])
        let monday = Tasks.quickDates(now: day(2026, 12, 21), calendar: calendar)
        XCTAssertEqual(monday[2].date, day(2026, 12, 28), "next Monday from a Monday is a week on")
    }

    func testTheStoreSetsDates() {
        let store = NotesStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"), saveDelay: 60)
        let id = store.createNote(text: "Plan\n- [ ] Book the venue\nnot a task")
        store.setTaskDue(id, line: 1, to: day(2026, 12, 21))
        XCTAssertEqual(store.note(id)?.text, "Plan\n- [ ] Book the venue due:2026-12-21\nnot a task")
        XCTAssertEqual(store.tasks(of: store.note(id)!).first?.due.map { calendar.dateComponents([.day], from: $0).day }, 21)
        store.setTaskDue(id, line: 2, to: day(2026, 12, 21))
        XCTAssertEqual(store.note(id)?.text.hasSuffix("\nnot a task"), true, "a line that is not a task is left alone")
        store.setTaskDue(id, line: 1, to: nil)
        XCTAssertEqual(store.note(id)?.text, "Plan\n- [ ] Book the venue\nnot a task")
    }
}

final class FoundInTestingTests: XCTestCase {
    func testHasOperator() {
        let query = SearchQuery.parse("has:picture -has:video budget")
        XCTAssertEqual(query.has, [[.picture]])
        XCTAssertEqual(query.hasNot, [[.video]])
        XCTAssertEqual(query.positiveTerms.map(\.text), ["budget"])
        XCTAssertEqual(SearchQuery.parse("has:tasks").tasks, .any)
        XCTAssertFalse(SearchQuery.parse("has:nonsense").problems.isEmpty)
        XCTAssertTrue(SearchQuery.parse("has:file").has.first?.contains(.pdf) == true)

        let store = NotesStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"), saveDelay: 60)
        let pics = store.createNote(text: "Trip\nphotos")
        store.addReference(Reference(kind: .file, title: "beach.jpg", location: "/tmp/beach.jpg"), to: pics)
        let link = store.createNote(text: "Reading\nlist")
        store.addReference(Reference(kind: .web, title: "Article", location: "https://example.com"), to: link)
        let titles = { (q: String) in store.notes(filter: .all, query: SearchQuery.parse(q)).map(\.title).sorted() }
        XCTAssertEqual(titles("has:picture"), ["Trip"])
        XCTAssertEqual(titles("has:link"), ["Reading"])
        XCTAssertFalse(titles("-has:picture").contains("Trip"))
    }

    func testASecondBulletIsNotPartOfATask() {
        let tasks = Tasks.parse("- [ ] - Call the bank\n- [x] * Pay rent\n- [ ] Buy milk")
        XCTAssertEqual(tasks.map(\.text), ["Call the bank", "Pay rent", "Buy milk"])
    }

    func testPageTitlesComeClean() {
        XCTAssertEqual(WebText.cleanTitle("Docs <!-- --> | Site"), "Docs | Site")
        XCTAssertEqual(WebText.cleanTitle("Docs !-- -- Home"), "Docs Home")
        XCTAssertEqual(WebText.cleanTitle("A <b>bold</b> move"), "A bold move")
        XCTAssertEqual(WebText.cleanTitle("Plain title"), "Plain title")
    }
}

final class AgentEditTests: XCTestCase {
    private var dir: URL!
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/London")!
        return c
    }()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mynotes-edits-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeStore() -> NotesStore {
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 10))!
        return NotesStore(fileURL: dir.appendingPathComponent("notes.json"), saveDelay: 60, now: { now }, calendar: calendar)
    }

    func testAddingTasks() throws {
        let store = makeStore()
        let plan = store.createNote(text: "Plan\nIntro\n- [ ] First\n  - [x] Second\n\nNotes after the list")
        let task = try store.agentAddTask(to: plan, text: "- [ ] Third\nwith a break", due: "tomorrow")
        XCTAssertEqual(task.line, 4)
        XCTAssertEqual(task.text, "Third with a break")
        XCTAssertEqual(store.note(plan)?.text, "Plan\nIntro\n- [ ] First\n  - [x] Second\n  - [ ] Third with a break due:2026-12-19\n\nNotes after the list",
                       "after the last task, indented like it, with the date written plainly")
        let plain = store.createNote(text: "Shopping\nmilk\n\n")
        try store.agentAddTask(to: plain, text: "Eggs")
        XCTAssertEqual(store.note(plain)?.text, "Shopping\nmilk\n- [ ] Eggs")
        XCTAssertThrowsError(try store.agentAddTask(to: plain, text: "  "))
        XCTAssertThrowsError(try store.agentAddTask(to: plain, text: "Later", due: "someday")) { error in
            XCTAssertTrue("\(error)".contains("not a date"))
        }
        // Saved at once, for agents reading the file.
        let onDisk = try LibraryCoding.decode(Data(contentsOf: dir.appendingPathComponent("notes.json")))
        XCTAssertTrue(onDisk.notes.contains { $0.text.contains("- [ ] Eggs") })
    }

    func testChangingTasks() throws {
        let store = makeStore()
        let card = Reference(kind: .web, title: "Venue", location: "https://example.com")
        let plan = store.createNote(text: "Plan\n1. [ ] Book the venue \(ReferenceMarks.mark(card.id)) due:20/12\n- [ ] Invite people")
        store.addReference(card, to: plan)
        var task = try store.agentUpdateTask(in: plan, line: 1, expected: "Book the venue", done: true)
        XCTAssertTrue(task.done)
        XCTAssertEqual(store.note(plan)?.text.components(separatedBy: "\n")[1], "1. [x] Book the venue \(ReferenceMarks.mark(card.id)) due:2026-12-20",
                       "the number, the card and the date stay")
        task = try store.agentUpdateTask(in: plan, line: 2, text: "Invite the team", due: "2027-01-05")
        XCTAssertEqual(task.text, "Invite the team")
        XCTAssertEqual(store.note(plan)?.text.components(separatedBy: "\n")[2], "- [ ] Invite the team due:2027-01-05")
        try store.agentUpdateTask(in: plan, line: 2, due: "")
        XCTAssertEqual(store.note(plan)?.text.components(separatedBy: "\n")[2], "- [ ] Invite the team", "an empty date removes it")
        try store.agentUpdateTask(in: plan, line: 1, done: false)
        XCTAssertTrue(store.note(plan)?.text.contains("1. [ ] Book the venue") == true)

        XCTAssertThrowsError(try store.agentUpdateTask(in: plan, line: 0, done: true), "the title is not a task")
        XCTAssertThrowsError(try store.agentUpdateTask(in: plan, line: 9, done: true))
        XCTAssertThrowsError(try store.agentUpdateTask(in: plan, line: 2, expected: "Order food", done: true)) { error in
            XCTAssertTrue("\(error)".contains("has changed"))
        }
        XCTAssertFalse(store.note(plan)?.text.contains("[x] Invite") == true, "nothing changed after a refusal")
    }

    func testNotesAndWhatIsOffLimits() throws {
        let store = makeStore()
        let work = store.addTopic(name: "Work")
        let made = try store.agentCreateNote(title: "Call notes\nignored break", body: "- [ ] Follow up", topic: "work", starred: true)
        let note = try XCTUnwrap(store.note(made.id))
        XCTAssertEqual(note.text, "Call notes ignored break\n- [ ] Follow up")
        XCTAssertEqual(note.topicIDs, [work])
        XCTAssertEqual(made.filed, "Work")
        XCTAssertTrue(note.starred)
        let loose = try store.agentCreateNote(title: "Loose", topic: "Nowhere")
        XCTAssertNil(loose.filed)
        XCTAssertThrowsError(try store.agentCreateNote(title: "  "))

        try store.agentAppend(to: made.id, text: "Summary: all agreed.")
        XCTAssertEqual(store.note(made.id)?.text, "Call notes ignored break\n- [ ] Follow up\n\nSummary: all agreed.")

        let secret = store.createNote(text: "Secret\n- [ ] hidden")
        store.passwordIterations = 1_000
        XCTAssertTrue(store.createVault(password: "pw"))
        XCTAssertEqual(store.encrypt([secret]), 1)
        XCTAssertThrowsError(try store.agentAddTask(to: secret, text: "x"), "not even while it is unlocked")
        XCTAssertThrowsError(try store.agentAppend(to: secret, text: "x"))
        let old = store.createNote(text: "Old\n- [ ] thing")
        store.trash([old])
        XCTAssertThrowsError(try store.agentUpdateTask(in: old, line: 1, done: true))
        XCTAssertThrowsError(try store.agentAddTask(to: UUID(), text: "x"))
    }

    func testReadOnlyStoreWritesNothing() throws {
        let store = makeStore()
        _ = store.createNote(text: "Kept")
        store.flush()
        let file = dir.appendingPathComponent("notes.json")
        let before = try Data(contentsOf: file)
        let reader = NotesStore(fileURL: file, saveDelay: 0, readOnly: true)
        XCTAssertEqual(reader.library.notes.count, 1)
        _ = reader.createNote(text: "Not saved")
        reader.flush()
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("notes.backup.json").path))
        let access = AgentAccess(enabled: true)
        try access.save(to: dir)
        XCTAssertEqual(AgentAccess.load(from: dir), access)
        XCTAssertFalse(access.canWrite, "changes are off until turned on")
        try Data(#"{"enabled":true,"port":1,"token":"t"}"#.utf8).write(to: dir.appendingPathComponent(AgentAccess.fileName))
        XCTAssertEqual(AgentAccess.load(from: dir)?.canWrite, false, "a file from before changes existed still reads")
    }
}

final class RealLibrarySearchTests: XCTestCase {
    /// Times search on a real library when MYNOTES_LIBRARY points at a copy of notes.json; skipped otherwise.
    /// Prints counts and timings only, never what the notes say.
    func testSearchOnARealLibrary() throws {
        guard let path = ProcessInfo.processInfo.environment["MYNOTES_LIBRARY"] else {
            throw XCTSkip("Set MYNOTES_LIBRARY to a copy of notes.json to run this test")
        }
        let store = NotesStore(fileURL: URL(fileURLWithPath: path), saveDelay: 3600)
        let all = store.notes(filter: .all)
        let sizes = all.map { $0.text.utf8.count }.sorted()
        print("LIB notes=\(all.count) references=\(all.map(\.references.count).reduce(0, +)) bytes=\(sizes.reduce(0, +)) median=\(sizes[sizes.count / 2]) largest=\(sizes.last ?? 0)")

        func time(_ label: String, _ query: String) {
            let start = Date()
            var hits = 0
            for _ in 0..<5 { hits = store.notes(filter: .all, search: query).count }
            print("LIB \(label): hits=\(hits) ms=\(Int(Date().timeIntervalSince(start) * 1000 / 5))")
        }
        time("no search", "")
        time("one letter", "a")
        time("common word", "the")
        time("two words", "note test")
        time("no match", "zzqxjv")

        // Every note is found by a word of its title, of its body, and of each card.
        func word(_ text: String) -> String? {
            text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 4 }.last
        }
        var checked = (title: 0, body: 0, card: 0, address: 0, comment: 0)
        var missed = (title: 0, body: 0, card: 0, address: 0, comment: 0)
        for note in all.prefix(400) where !note.isConcealed {
            if let w = word(note.title) {
                checked.title += 1
                if !store.notes(filter: .all, search: w).contains(where: { $0.id == note.id }) { missed.title += 1 }
            }
            if let w = word(note.bodyWithoutTitle) {
                checked.body += 1
                if !store.notes(filter: .all, search: w).contains(where: { $0.id == note.id }) { missed.body += 1 }
            }
            for ref in note.references.prefix(2) {
                if let w = word(ref.title) {
                    checked.card += 1
                    if !store.notes(filter: .all, search: w).contains(where: { $0.id == note.id }) { missed.card += 1 }
                }
                if let w = word(ref.location) {
                    checked.address += 1
                    if !store.notes(filter: .all, search: w).contains(where: { $0.id == note.id }) { missed.address += 1 }
                }
                if let w = word(ref.comment) {
                    checked.comment += 1
                    if !store.notes(filter: .all, search: w).contains(where: { $0.id == note.id }) { missed.comment += 1 }
                }
            }
        }
        print("LIB found by a word: checked=\(checked) missed=\(missed)")
    }
}

final class TableTests: XCTestCase {
    func testLayingOutAndReading() {
        let table = MarkdownTable(cells: [["Name", "Role"], ["Ana", "Designer"], ["Bo", "Lead | PM"]])
        XCTAssertEqual(table.markdown(), """
        | Name | Role       |
        | ---- | ---------- |
        | Ana  | Designer   |
        | Bo   | Lead \\| PM |
        """)
        let back = MarkdownTable.parse(table.markdown().components(separatedBy: "\n"))
        XCTAssertEqual(back?.rows.last, ["Bo", "Lead \\| PM"], "an escaped pipe stays in its cell")
        XCTAssertEqual(table.markdown(maxWidth: 10), """
        | Name | Role |
        | --- | --- |
        | Ana | Designer |
        | Bo | Lead \\| PM |
        """, "too wide to line up: written plainly")
        XCTAssertEqual(MarkdownTable(cells: [["a"], ["two\nlines"]]).rows, [["two<br>lines"]])
        let aligned = MarkdownTable.parse(["| a | b | c |", "|:--|:-:|--:|", "| 1 | 2 | 3 |"])
        XCTAssertEqual(aligned?.alignments, [.left, .center, .right])
        XCTAssertEqual(aligned?.markdown().components(separatedBy: "\n")[1], "| :-- | :-: | --: |")
        XCTAssertEqual(MarkdownTable.width(of: "日本"), 4)
    }

    func testFindingTablesAndCells() {
        let lines = ["Intro", "", "| a | b |", "|---|---|", "| 1 | 2 |", "| 3 | 4 |", "", "After | not a table"]
        XCTAssertEqual(MarkdownTable.blocks(in: lines), [2..<6])
        XCTAssertEqual(MarkdownTable.block(containing: 4, in: lines), 2..<6)
        XCTAssertNil(MarkdownTable.block(containing: 7, in: lines))
        XCTAssertTrue(MarkdownTable.blocks(in: ["```", "| a | b |", "|---|---|", "```"]).isEmpty, "not inside code")
        let ranges = MarkdownTable.cellRanges(inLine: "| ab | `x|y` | c |")
        XCTAssertEqual(ranges.map { ("| ab | `x|y` | c |" as NSString).substring(with: $0) }, [" ab ", " `x|y` ", " c "])
        XCTAssertEqual(MarkdownTable.cells(of: "a | b"), ["a", "b"], "outer pipes are optional")
    }

    func testRowsAndColumns() {
        var table = MarkdownTable(cells: [["A", "B"], ["1", "2"]])
        table.insertRow(after: 0)
        table.insertRow(after: -1)
        XCTAssertEqual(table.rows, [["", ""], ["1", "2"], ["", ""]])
        table.insertColumn(after: 0)
        XCTAssertEqual(table.header, ["A", "", "B"])
        XCTAssertEqual(table.rows[1], ["1", "", "2"])
        table.removeColumn(1)
        table.removeRow(0)
        XCTAssertEqual(table, MarkdownTable(cells: [["A", "B"], ["1", "2"], ["", ""]]))
        var one = MarkdownTable(cells: [["Only"]])
        one.removeColumn(0)
        XCTAssertEqual(one.columnCount, 1, "a table keeps one column")
    }

    func testPastingPlainText() {
        XCTAssertEqual(PastedText.markdown(plain: "Name\tAge\nAna\t31\nBo\t4"), """
        | Name | Age |
        | ---- | --- |
        | Ana  | 31  |
        | Bo   | 4   |
        """)
        XCTAssertNil(PastedText.markdown(plain: "just\ttabs"), "one line is not a table")
        XCTAssertNil(PastedText.markdown(plain: "a\tb\nc"), "rows of different lengths are not a table")
        let fromClaude = "Here:\n\n|Name|Role|\n|-|-|\n|Ana|Designer|\n\nDone."
        XCTAssertEqual(PastedText.markdown(plain: fromClaude), "Here:\n\n| Name | Role     |\n| ---- | -------- |\n| Ana  | Designer |\n\nDone.")
        XCTAssertNil(PastedText.markdown(plain: "No table here | really"))
    }

    func testPastingHTML() throws {
        let html = """
        <html><body><h2>Team</h2><p>Who does <b>what</b>:</p>
        <table><thead><tr><th>Name</th><th>Role</th></tr></thead>
        <tbody><tr><td>Ana</td><td>Design <a href="https://example.com">site</a></td></tr>
        <tr><td>Bo</td><td>Lead<br>and PM</td></tr></tbody></table>
        <ul><li>First</li><li>Second</li></ul></body></html>
        """
        let md = try XCTUnwrap(PastedText.markdown(html: Data(html.utf8)))
        XCTAssertTrue(md.contains("| Name | Role"), md)
        XCTAssertTrue(md.contains("| Ana  | Design [site](https://example.com/)"), md)
        XCTAssertTrue(md.contains("Lead<br>and PM"), md)
        XCTAssertTrue(md.contains("**what**"), md)
        XCTAssertTrue(md.contains("- First\n- Second"), md)
        XCTAssertTrue(md.contains("\n\n| Name"), "a blank line before the table, so it reads as one")
        XCTAssertEqual(PastedText.markdown(html: Data("<p>No <b>table</b>, <i>just</i> <s>old</s> <code>x()</code></p><p>Two</p>".utf8)),
                       "No **table**, *just* ~~old~~ `x()`\n\nTwo")
        XCTAssertNil(PastedText.markdown(html: Data("<p>Plain words</p>".utf8)), "nothing to keep: pasted as before")
        XCTAssertNil(PastedText.markdown(html: Data("<pre>let x = 1\nprint(x)</pre>".utf8)), "code stays as it is")
    }

    func testCopyingOutAndBackIn() throws {
        let note = "Plan\n\n| Step | Who |\n| ---- | --- |\n| Book | Ana |\n| Pay  | Bo  |"
        let copy = try XCTUnwrap(PastedText.richCopy(ofMarkdown: note))
        XCTAssertTrue(copy.html.contains("<table>"))
        XCTAssertTrue(copy.html.contains("<td>Ana</td>"))
        let rtf = try XCTUnwrap(copy.rtf)
        XCTAssertTrue(String(decoding: rtf, as: UTF8.self).contains("\\trowd") || String(decoding: rtf, as: UTF8.self).contains("\\cell"), "real table in the rich text")
        let back = try XCTUnwrap(PastedText.markdown(rtf: rtf))
        XCTAssertTrue(back.contains("| Step | Who |"), back)
        XCTAssertTrue(back.contains("| Pay  | Bo  |"), back)
        let formatted = try XCTUnwrap(PastedText.richCopy(ofMarkdown: "## Title\n\nSome **bold** and a [link](https://example.com)\n\n- one\n- two"))
        XCTAssertTrue(formatted.html.contains("<strong>bold</strong>"))
        let again = try XCTUnwrap(PastedText.markdown(rtf: XCTUnwrap(formatted.rtf)))
        XCTAssertTrue(again.contains("**bold**"), again)
        XCTAssertTrue(again.contains("- one\n- two"), again)
        XCTAssertTrue(again.hasPrefix("#"), again)
    }
}
