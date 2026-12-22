import AppKit
import AVFoundation
import XCTest
@testable import MyNotesAgent
@testable import MyNotesCore

final class AgentTests: XCTestCase {
    private var dir: URL!
    private var files: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mynotes-agent-\(UUID().uuidString)")
        files = dir.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Making a library

    private func picture(words: String, name: String) throws -> URL {
        let size = NSSize(width: 900, height: 300)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        (words as NSString).draw(at: NSPoint(x: 40, y: 110), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 64), .foregroundColor: NSColor.black])
        image.unlockFocus()
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        let url = files.appendingPathComponent(name)
        try rep.representation(using: .png, properties: [:])!.write(to: url)
        return url
    }

    private func pdf(text: String) throws -> URL {
        let url = files.appendingPathComponent("contract.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        for page in 1...2 {
            context.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(text) page \(page)", attributes: [.font: NSFont.systemFont(ofSize: 18)]))
            context.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    /// Two seconds of video, red then blue.
    private func video() async throws -> URL {
        let url = files.appendingPathComponent("demo.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<20 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            let base = CVPixelBufferGetBaseAddress(buffer!)!.assumingMemoryBound(to: UInt8.self)
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer!)
            for y in 0..<240 { for x in 0..<320 {
                let p = base + y * rowBytes + x * 4
                p[0] = 255; p[1] = frame < 10 ? 255 : 0; p[2] = 0; p[3] = frame < 10 ? 0 : 255
            } }
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    private struct Library {
        var plan: UUID
        var media: UUID
        var secret: UUID
        var trashed: UUID
    }

    static let venueDue = Tasks.dueToken(for: Calendar.current.date(byAdding: .day, value: 10, to: Date())!)

    private func makeLibrary() async throws -> Library {
        let store = NotesStore(fileURL: dir.appendingPathComponent("notes.json"), saveDelay: 60)
        // Due in ten days, whatever day the tests run.
        let plan = store.createNote(text: "Quarterly plan\nThe budget for the offsite is approved.\n- [ ] Book the venue \(Self.venueDue)\n- [x] Pick dates")
        let topic = store.addTopic(name: "Work")
        store.assignTopic(topic, to: [plan])
        store.setStarred([plan], true)

        let media = store.createNote(text: "Launch material\nEverything for the launch.")
        let shot = try picture(words: "INVOICE 4821", name: "screenshot.png")
        let notesFile = files.appendingPathComponent("notes.md")
        try "# Speaker notes\nRemember the budget slide.".write(to: notesFile, atomically: true, encoding: .utf8)
        let folder = files.appendingPathComponent("assets")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("logo.svg"))
        let refs = [
            ReferenceFactory.file(at: shot),
            ReferenceFactory.file(at: try pdf(text: "Master services agreement")),
            ReferenceFactory.file(at: try await video()),
            ReferenceFactory.file(at: notesFile),
            ReferenceFactory.file(at: folder),
            Reference(kind: .web, title: "Launch page", location: "https://example.com/launch", comment: "The public page"),
            Reference(kind: .email, title: "Re: launch date", location: "message:%3Cabc@example.com%3E"),
        ]
        for var ref in refs {
            if ref.kind == .file, ref.location.hasSuffix(".png") { ref.comment = "The invoice we sent" }
            store.addReference(ref, to: media)
        }

        let secret = store.createNote(text: "Bank codes\nbudget 1234")
        store.passwordIterations = 1_000
        XCTAssertTrue(store.createVault(password: "pw"))
        XCTAssertEqual(store.encrypt([secret]), 1)
        store.lock()
        let trashed = store.createNote(text: "Old budget\nthrown away")
        store.trash([trashed])
        store.flush()
        return Library(plan: plan, media: media, secret: secret, trashed: trashed)
    }

    private func call(_ server: MCPServer, _ method: String, _ params: [String: Any] = [:], id: Int = 1) async throws -> [String: Any] {
        let line = MCPServer.encode(["jsonrpc": "2.0", "id": id, "method": method, "params": params] as [String: Any])
        let reply = await server.handle(line)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(reply).utf8)) as? [String: Any])
    }

    private func turnOn() throws {
        try AgentAccess(enabled: true, port: 0, token: "test-key").save(to: dir)
    }

    private func server() -> MCPServer {
        let dir = self.dir!
        return MCPServer(connector: NotesConnector(dataDirectory: dir)) { MCPServer.refusal(dataDirectory: dir) }
    }

    // MARK: Tests

    func testTheProtocol() async throws {
        try turnOn()
        let server = server()
        let hello = try await call(server, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]])
        let result = try XCTUnwrap(hello["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
        XCTAssertEqual((result["serverInfo"] as? [String: Any])?["name"] as? String, "mynotes")
        XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
        let old = try await call(server, "initialize", ["protocolVersion": "1999-01-01"])
        XCTAssertEqual((old["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-06-18", "an unknown version gets ours")

        let silent = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        XCTAssertNil(silent, "notifications get no answer")

        let tools = try await call(server, "tools/list")
        let names = ((tools["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        XCTAssertEqual(names, ["search_notes", "read_note", "get_attachment", "list_tasks", "add_task", "update_task", "create_note", "append_to_note"])

        let unknown = try await call(server, "notes/delete")
        XCTAssertEqual((unknown["error"] as? [String: Any])?["code"] as? Int, -32601)
        let bad = await server.handle("{nope")
        XCTAssertTrue(bad?.contains("-32700") == true)
        let pinged = await server.handle(MCPServer.encode(["jsonrpc": "2.0", "id": "a\nb", "method": "ping"]))
        let reply = try XCTUnwrap(pinged)
        XCTAssertFalse(reply.contains("\n"), "one message, one line")
        let wrongTool = try await call(server, "tools/call", ["name": "delete_note", "arguments": [:]])
        XCTAssertEqual((wrongTool["error"] as? [String: Any])?["code"] as? Int, -32602)
    }

    func testNothingWithoutPermission() async throws {
        _ = try await makeLibrary()
        let server = server()
        let off = try await call(server, "tools/call", ["name": "search_notes", "arguments": ["query": "budget"]])
        let result = try XCTUnwrap(off["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertTrue("\(result["content"] ?? "")".contains("not sharing notes"))
        try AgentAccess(enabled: false, port: 0, token: "k").save(to: dir)
        let stillOff = try await call(server, "tools/call", ["name": "read_note", "arguments": ["id": "Quarterly plan"]])
        XCTAssertEqual((stillOff["result"] as? [String: Any])?["isError"] as? Bool, true)
        let attributes = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(AgentAccess.fileName).path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, "only you can read the key")
    }

    func testSearchSharesNoSecrets() async throws {
        let lib = try await makeLibrary()
        let connector = NotesConnector(dataDirectory: dir)
        let found = connector.search("budget")
        XCTAssertFalse(found.isError)
        XCTAssertTrue(found.text.contains("Quarterly plan"))
        XCTAssertTrue(found.text.contains(lib.plan.uuidString))
        XCTAssertTrue(found.text.contains("found in the text: “The budget for the offsite is approved.”"), found.text)
        XCTAssertTrue(found.text.contains("topics: Work"))
        XCTAssertTrue(found.text.contains("tasks: 1 of 2 done"))
        XCTAssertFalse(found.text.contains("Bank codes"), "encrypted notes are not shared, not even their titles")
        XCTAssertFalse(found.text.contains(lib.secret.uuidString))
        XCTAssertFalse(found.text.contains("Old budget"), "the Trash is not shared")

        let byTitle = connector.search("title:launch")
        XCTAssertTrue(byTitle.text.contains("Launch material"))
        XCTAssertTrue(byTitle.text.contains("holds: 1 picture, 1 video, 1 pdf, 1 text file, 1 folder, 1 link, 1 email"), byTitle.text)
        XCTAssertTrue(connector.search("card:invoice").text.contains("Launch material"), "found by a picture's comment")
        XCTAssertTrue(connector.search("zzzz").text.contains("No notes match"))
        XCTAssertTrue(connector.search("", limit: 1).text.contains("showing 1"))

        let secret = await connector.readNote(lib.secret.uuidString)
        XCTAssertTrue(secret.isError)
        XCTAssertFalse(secret.text.contains("1234"))
        let thrown = await connector.readNote(lib.trashed.uuidString)
        XCTAssertTrue(thrown.isError)
    }

    func testWhatTheTestSessionFound() async throws {
        let lib = try await makeLibrary()
        let store = NotesStore(fileURL: dir.appendingPathComponent("notes.json"), saveDelay: 60)
        // A VIP note edited long ago, and one with private details in its first line.
        let old = store.createNote(text: "Old VIP\nfrom last year")
        store.setVIP([old], true)
        store.updateNote(old, touch: false) { $0.updatedAt = Date(timeIntervalSinceNow: -400 * 86_400) }
        let login = store.createNote(text: "Logins\nme@example.com password: hunter2 key sk_live_51Hc9aZQ2fT7mWx3LpR8vN")
        // Cards placed in the text in the opposite order to the list.
        let placed = store.createNote(text: "Placed\nIntro")
        let first = Reference(kind: .web, title: "Page <!-- --> One", location: "https://example.com/1")
        let second = Reference(kind: .web, title: "Page Two", location: "https://example.com/2")
        store.addReference(first, to: placed)
        store.addReference(second, to: placed)
        store.setText(placed, "Placed\nIntro\n\(ReferenceMarks.mark(second.id))\nthen\n\(ReferenceMarks.mark(first.id))")
        store.flush()
        let connector = NotesConnector(dataDirectory: dir)

        // Newest first when there are no words to rank by, VIP or not.
        let latest = connector.search("", limit: 50).text
        let oldAt = try XCTUnwrap(latest.range(of: "Old VIP")), loginAt = try XCTUnwrap(latest.range(of: "Logins"))
        XCTAssertLessThan(loginAt.lowerBound, oldAt.lowerBound, latest)

        // Previews hide addresses and secrets.
        XCTAssertFalse(latest.contains("me@example.com"), latest)
        XCTAssertFalse(latest.contains("hunter2"))
        XCTAssertFalse(latest.contains("sk_live_51Hc9aZQ2fT7mWx3LpR8vN"))
        XCTAssertTrue(latest.contains("[email]"))
        _ = login

        // has: finds notes by what they hold.
        XCTAssertTrue(connector.search("has:picture").text.contains("Launch material"))
        XCTAssertTrue(connector.search("has:pdf").text.contains("Launch material"))
        XCTAssertTrue(connector.search("has:video has:email").text.contains("Launch material"))
        XCTAssertFalse(connector.search("has:picture").text.contains("Quarterly plan"))
        XCTAssertFalse(connector.search("-has:link").text.contains("Launch material"))
        XCTAssertTrue(connector.search("has:spaceship").text.contains("has:spaceship"), "an unknown kind is explained")

        // Numbered where they sit in the text, titles without page leftovers.
        let read = await connector.readNote("Placed").text
        XCTAssertTrue(read.contains("[Link 1: Page Two]"), read)
        XCTAssertTrue(read.contains("[Link 2: Page One]"), read)
        XCTAssertFalse(read.contains("!--"))
        let one = await connector.attachment(noteID: "Placed", attachmentID: "1")
        XCTAssertTrue(one.text.contains("example.com/2"), one.text)

        // Saying when nothing is late.
        XCTAssertTrue(connector.tasks().text.contains("(none late)"), connector.tasks().text)
        _ = lib
    }

    func testPathsAndPreviews() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(Redact.path(home + "/Documents/a.pdf"), "~/Documents/a.pdf")
        XCTAssertEqual(Redact.path("/private" + home + "/x"), "~/x")
        XCTAssertEqual(Redact.path("/Volumes/Disk/a.pdf"), "/Volumes/Disk/a.pdf")
        XCTAssertEqual(Redact.preview("PIN 4321 for the door"), "PIN [hidden] for the door")
        XCTAssertEqual(Redact.preview("Call Ana about the budget"), "Call Ana about the budget")
        XCTAssertTrue(Redact.preview(String(repeating: "word ", count: 40)).hasSuffix("…"))
    }

    func testReadingANoteWithEverythingInIt() async throws {
        let lib = try await makeLibrary()
        let before = try Data(contentsOf: dir.appendingPathComponent("notes.json"))
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("notes.backup.json"))
        let connector = NotesConnector(dataDirectory: dir)

        let note = await connector.readNote(String(lib.media.uuidString.prefix(8)))
        XCTAssertFalse(note.isError)
        let text = note.text
        XCTAssertTrue(text.hasPrefix("# Launch material"))
        XCTAssertTrue(text.contains("[Picture 1: screenshot.png]"), "cards shown where they sit")
        XCTAssertTrue(text.contains("[Video 3: demo.mov]"))
        XCTAssertTrue(text.contains("words in the picture: INVOICE 4821"), text)
        XCTAssertTrue(text.contains("comment: The invoice we sent"))
        XCTAssertTrue(text.contains("2 pages"))
        XCTAssertTrue(text.contains("length: 0:02, 320×240"), text)
        XCTAssertTrue(text.contains("address: https://example.com/launch"))
        XCTAssertTrue(text.contains("comment: The public page"))
        XCTAssertTrue(text.contains("Mail's link to the message: message:%3Cabc@example.com%3E"))
        XCTAssertTrue(text.contains("/files/notes.md"), "the path, so agents on this Mac can open the file")
        XCTAssertEqual(note.imageCount, 2, "the picture and a frame of the video")

        let plain = await connector.readNote("Launch material", includeMedia: false)
        XCTAssertEqual(plain.imageCount, 0)
        XCTAssertTrue(plain.text.contains("INVOICE 4821"), "the words in a picture come even without pictures")

        // Reading never writes: not the notes, not a backup.
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("notes.json")), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("notes.backup.json").path))
    }

    func testAttachmentsInFull() async throws {
        let lib = try await makeLibrary()
        let connector = NotesConnector(dataDirectory: dir)
        let id = lib.media.uuidString

        let picture = await connector.attachment(noteID: id, attachmentID: "1")
        XCTAssertEqual(picture.imageCount, 1)
        XCTAssertTrue(picture.text.contains("INVOICE 4821"))
        let pdf = await connector.attachment(noteID: id, attachmentID: "2")
        XCTAssertTrue(pdf.text.contains("Master services agreement page 1"), pdf.text)
        XCTAssertTrue(pdf.text.contains("Master services agreement page 2"))
        let video = await connector.attachment(noteID: id, attachmentID: "3")
        XCTAssertEqual(video.imageCount, 4, "four frames")
        XCTAssertTrue(video.text.contains("length: 0:02"))
        let text = await connector.attachment(noteID: id, attachmentID: "4")
        XCTAssertTrue(text.text.contains("Remember the budget slide."))
        let folder = await connector.attachment(noteID: id, attachmentID: "5")
        XCTAssertTrue(folder.text.contains("- logo.svg"))
        let link = await connector.attachment(noteID: id, attachmentID: "6")
        XCTAssertTrue(link.text.contains("https://example.com/launch"))
        let email = await connector.attachment(noteID: id, attachmentID: "7")
        XCTAssertTrue(email.text.contains("stays in Mail"))
        let missing = await connector.attachment(noteID: id, attachmentID: "9")
        XCTAssertTrue(missing.isError)

        // A file that was deleted is reported, not fatal.
        try FileManager.default.removeItem(at: files.appendingPathComponent("notes.md"))
        let gone = await connector.attachment(noteID: id, attachmentID: "4")
        XCTAssertTrue(gone.isError)
        XCTAssertTrue(gone.text.contains("no longer there"))
    }

    func testSeesChangesTheAppSaves() async throws {
        _ = try await makeLibrary()
        let connector = NotesConnector(dataDirectory: dir)
        XCTAssertTrue(connector.search("pineapple").text.contains("No notes match"))
        try await Task.sleep(nanoseconds: 1_100_000_000)
        let store = NotesStore(fileURL: dir.appendingPathComponent("notes.json"), saveDelay: 60)
        _ = store.createNote(text: "Shopping\npineapple")
        store.flush()
        XCTAssertTrue(connector.search("pineapple").text.contains("Shopping"))
    }

    func testOverHTTP() async throws {
        _ = try await makeLibrary()
        try AgentAccess(enabled: true, port: 0, token: "the-key").save(to: dir)
        let port = UInt16.random(in: 40000...49000)
        let http = LocalHTTPServer(port: port, token: "the-key", server: server())
        let ready = expectation(description: "listening")
        try http.start { problem in XCTAssertNil(problem); ready.fulfill() }
        await fulfillment(of: [ready], timeout: 5)
        defer { http.stop() }

        func post(_ body: String, key: String?, origin: String? = nil) async throws -> (Int, String) {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
            request.httpMethod = "POST"
            request.httpBody = Data(body.utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            if let key { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
            let (data, response) = try await URLSession.shared.data(for: request)
            return ((response as! HTTPURLResponse).statusCode, String(decoding: data, as: UTF8.self))
        }
        let search = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"search_notes","arguments":{"query":"budget"}}}"#
        let (ok, body) = try await post(search, key: "the-key")
        XCTAssertEqual(ok, 200)
        XCTAssertTrue(body.contains("Quarterly plan"))
        XCTAssertTrue(body.contains(#""id":7"#))
        let (noKey, _) = try await post(search, key: nil)
        XCTAssertEqual(noKey, 401)
        let (wrongKey, _) = try await post(search, key: "the-kez")
        XCTAssertEqual(wrongKey, 401)
        let (fromPage, _) = try await post(search, key: "the-key", origin: "https://evil.example")
        XCTAssertEqual(fromPage, 403, "web pages in a browser are turned away")
        let (note, empty) = try await post(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, key: "the-key")
        XCTAssertEqual(note, 202)
        XCTAssertEqual(empty, "")
    }

    /// Stands in for the app: makes the changes in a store of its own, as the app does.
    private final class FakeApp: NotesWriter {
        let store: NotesStore
        var allowed = true
        init(_ store: NotesStore) { self.store = store }
        func send(_ request: [String: Any]) -> [String: Any] {
            guard allowed else { return ["ok": false, "error": "MyNotes does not let agents add or change notes."] }
            do {
                let note = (request["note"] as? String).flatMap(UUID.init(uuidString:))
                switch request["op"] as? String {
                case "add_task":
                    let task = try store.agentAddTask(to: note!, text: request["text"] as? String ?? "", due: request["due"] as? String)
                    return ["ok": true, "line": task.line, "text": task.text]
                case "update_task":
                    let task = try store.agentUpdateTask(in: note!, line: request["line"] as! Int, expected: request["expected"] as? String,
                                                         done: request["done"] as? Bool, text: request["text"] as? String, due: request["due"] as? String)
                    return ["ok": true, "line": task.line, "text": task.text, "done": task.done]
                case "create_note":
                    let made = try store.agentCreateNote(title: request["title"] as! String, body: request["body"] as? String ?? "", topic: request["topic"] as? String)
                    return ["ok": true, "id": made.id.uuidString, "topic": made.filed ?? NSNull()]
                case "append":
                    try store.agentAppend(to: note!, text: request["text"] as? String ?? "")
                    return ["ok": true]
                default:
                    return ["ok": false, "error": "unknown"]
                }
            } catch {
                return ["ok": false, "error": "\(error)"]
            }
        }
    }

    private func text(_ reply: [String: Any]) -> String {
        let result = reply["result"] as? [String: Any]
        return ((result?["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    private func failed(_ reply: [String: Any]) -> Bool {
        (reply["result"] as? [String: Any])?["isError"] as? Bool == true
    }

    func testTasksAndChanges() async throws {
        let lib = try await makeLibrary()
        try AgentAccess(enabled: true, canWrite: true, port: 0, token: "k").save(to: dir)
        let app = FakeApp(NotesStore(fileURL: dir.appendingPathComponent("notes.json"), saveDelay: 60))
        let dir = self.dir!
        let server = MCPServer(connector: NotesConnector(dataDirectory: dir), writer: app) { MCPServer.refusal(dataDirectory: dir) }
        func tool(_ name: String, _ arguments: [String: Any]) async throws -> [String: Any] {
            try await call(server, "tools/call", ["name": name, "arguments": arguments])
        }

        let open = text(try await tool("list_tasks", [:]))
        XCTAssertTrue(open.contains("1 open task (none late) in 1 note"), open)
        XCTAssertTrue(open.contains("Quarterly plan — id \(lib.plan.uuidString) · 1 of 2 done · starred"))
        XCTAssertTrue(open.contains("line 2: [ ] Book the venue — due \(Self.venueDue.dropFirst(4))"), open)
        XCTAssertFalse(open.contains("Pick dates"), "done tasks only when asked")
        let said1 = text(try await tool("list_tasks", ["state": "all"]))
        XCTAssertTrue(said1.contains("line 3: [x] Pick dates"))
        let said2 = text(try await tool("list_tasks", ["scope": "vip_and_starred", "query": "title:launch"]))
        XCTAssertFalse(said2.contains("Quarterly"))
        XCTAssertFalse(open.contains("hidden"), "no tasks from encrypted notes")

        let added = try await tool("add_task", ["note_id": String(lib.plan.uuidString.prefix(8)), "text": "Send the agenda", "due": "2026-12-22"])
        XCTAssertFalse(failed(added), text(added))
        XCTAssertTrue(text(added).contains("Added to “Quarterly plan” on line 4: [ ] Send the agenda"), text(added))
        let ticked = try await tool("update_task", ["note_id": lib.plan.uuidString, "line": 2, "current_text": "Book the venue", "done": true])
        XCTAssertTrue(text(ticked).contains("is now: [x] Book the venue"), text(ticked))
        let stale = try await tool("update_task", ["note_id": lib.plan.uuidString, "line": 4, "current_text": "Something else", "done": true])
        XCTAssertTrue(failed(stale))
        // The helper reads the change back from the notes file.
        let after = text(try await tool("list_tasks", [:]))
        XCTAssertTrue(after.contains("line 4: [ ] Send the agenda — due 2026-12-22"), after)
        XCTAssertFalse(after.contains("Book the venue"))

        let made = try await tool("create_note", ["title": "Agent summary", "text": "Short and sweet", "topic": "Work"])
        XCTAssertTrue(text(made).contains("Filed under Work"), text(made))
        let appended = try await tool("append_to_note", ["note_id": "Agent summary", "text": "One more line"])
        XCTAssertFalse(failed(appended), text(appended))
        let read = await NotesConnector(dataDirectory: dir).readNote("Agent summary")
        XCTAssertTrue(read.text.contains("Short and sweet\n\nOne more line"), read.text)

        let secret = try await tool("add_task", ["note_id": lib.secret.uuidString, "text": "x"])
        XCTAssertTrue(failed(secret))
        app.allowed = false
        let refused = try await tool("create_note", ["title": "Nope"])
        XCTAssertTrue(failed(refused))
        XCTAssertTrue(text(refused).contains("does not let agents"))
    }

    func testChangesNeedTheApp() {
        let reply = AppSocketWriter(directory: dir).send(["op": "create_note", "title": "x"])
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertTrue((reply["error"] as? String)?.contains("MyNotes is not open") == true)
    }

    func testKeyComparison() {
        XCTAssertTrue(LocalHTTPServer.sameKey("Bearer abc", "Bearer abc"))
        XCTAssertFalse(LocalHTTPServer.sameKey("Bearer abc", "Bearer abd"))
        XCTAssertFalse(LocalHTTPServer.sameKey("Bearer ab", "Bearer abc"))
        XCTAssertFalse(LocalHTTPServer.sameKey("", "Bearer abc"))
        XCTAssertNotEqual(AgentAccess.newToken(), AgentAccess.newToken())
        XCTAssertGreaterThanOrEqual(AgentAccess.newToken().count, 40)
    }
}
