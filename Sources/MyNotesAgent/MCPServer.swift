import Foundation
import MyNotesCore

/// Answers agents in the Model Context Protocol: JSON-RPC messages, one at a time.
/// The same answers go out over stdio (Claude Desktop, Claude Code) and over local HTTP (CortexOS).
public actor MCPServer {
    public static let version = "1.0"
    static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    private let connector: NotesConnector
    /// Nil while agents may read the notes; otherwise why they may not.
    private let refusal: () -> String?
    /// Where changes go: the app, which makes them.
    private let writer: NotesWriter?

    public init(connector: NotesConnector, writer: NotesWriter? = nil, refusal: @escaping () -> String?) {
        self.connector = connector
        self.writer = writer
        self.refusal = refusal
    }

    /// Whether agents may read the notes, as set in the app's gear menu.
    public static func refusal(dataDirectory: URL) -> String? {
        guard let access = AgentAccess.load(from: dataDirectory), access.enabled else {
            return "MyNotes is not sharing notes with AI agents. In MyNotes, open the gear menu → AI Agents on This Mac → Let AI Agents Read My Notes."
        }
        return nil
    }

    // MARK: Messages

    /// One line of JSON in, one line of JSON out; nil when nothing is to be sent back.
    public func handle(_ line: String) async -> String? {
        guard let data = line.data(using: .utf8), let message = try? JSONSerialization.jsonObject(with: data) else {
            return Self.encode(Self.failure(id: NSNull(), code: -32700, "That is not JSON."))
        }
        if let batch = message as? [Any] {
            var replies: [[String: Any]] = []
            for item in batch {
                if let reply = await handle(message: item) { replies.append(reply) }
            }
            return replies.isEmpty ? nil : Self.encode(replies)
        }
        return await handle(message: message).map(Self.encode)
    }

    func handle(message: Any) async -> [String: Any]? {
        guard let message = message as? [String: Any], let method = message["method"] as? String else {
            // A reply to something this server never asks, or nonsense: answer only nonsense that has an id.
            if let message = message as? [String: Any], message["result"] != nil || message["error"] != nil { return nil }
            return Self.failure(id: (message as? [String: Any])?["id"] ?? NSNull(), code: -32600, "Not a JSON-RPC request.")
        }
        let id = message["id"]
        let params = message["params"] as? [String: Any] ?? [:]
        guard let id else { return nil } // A notification, such as notifications/initialized.

        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            return Self.success(id: id, [
                "protocolVersion": Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[1],
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "mynotes", "title": "MyNotes", "version": Self.version],
                "instructions": Self.instructions,
            ])
        case "ping":
            return Self.success(id: id, [:])
        case "tools/list":
            return Self.success(id: id, ["tools": Self.tools])
        case "tools/call":
            guard let name = params["name"] as? String else { return Self.failure(id: id, code: -32602, "The tool's name is missing.") }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            guard Self.tools.contains(where: { $0["name"] as? String == name }) else {
                return Self.failure(id: id, code: -32602, "There is no tool called “\(name)”.")
            }
            let result: ToolResult
            if let refusal = refusal() {
                result = .error(refusal)
            } else {
                result = await call(name, arguments)
            }
            return Self.success(id: id, Self.encode(result))
        case "resources/list":
            return Self.success(id: id, ["resources": []])
        case "prompts/list":
            return Self.success(id: id, ["prompts": []])
        default:
            return Self.failure(id: id, code: -32601, "MyNotes does not know “\(method)”.")
        }
    }

    private func call(_ name: String, _ arguments: [String: Any]) async -> ToolResult {
        func string(_ key: String) -> String? {
            if let s = arguments[key] as? String { return s }
            if let n = arguments[key] as? NSNumber { return n.stringValue }
            return nil
        }
        switch name {
        case "search_notes":
            let limit = (arguments["limit"] as? NSNumber)?.intValue ?? 10
            return connector.search(string("query") ?? "", limit: limit)
        case "read_note":
            guard let id = string("id"), !id.isEmpty else { return .error("Give the id of a note, from search_notes.") }
            let media = (arguments["include_media"] as? Bool) ?? true
            return await connector.readNote(id, includeMedia: media)
        case "get_attachment":
            guard let note = string("note_id"), let attachment = string("attachment_id") else {
                return .error("Give note_id and attachment_id, from read_note.")
            }
            return await connector.attachment(noteID: note, attachmentID: attachment)
        case "list_tasks":
            let scope = NotesConnector.TaskScope(rawValue: string("scope") == "vip_and_starred" ? "important" : "all") ?? .all
            let state = NotesConnector.TaskState(rawValue: string("state") ?? "open") ?? .open
            return connector.tasks(query: string("query") ?? "", scope: scope, state: state,
                                   limit: (arguments["limit"] as? NSNumber)?.intValue ?? 30)
        case "add_task", "update_task", "append_to_note":
            guard let id = string("note_id"), !id.isEmpty else { return .error("Give note_id, from search_notes or list_tasks.") }
            guard let note = connector.editableNote(id) else {
                return .error("There is no note “\(id)” that agents may change. Encrypted notes and the Trash cannot be changed.")
            }
            var request: [String: Any] = ["note": note.id.uuidString]
            switch name {
            case "add_task":
                request["op"] = "add_task"
                request["text"] = string("text") ?? ""
                if let due = string("due") { request["due"] = due }
            case "update_task":
                guard let line = (arguments["line"] as? NSNumber)?.intValue ?? string("line").flatMap(Int.init) else {
                    return .error("Give the task's line, from list_tasks.")
                }
                request["op"] = "update_task"
                request["line"] = line
                if let current = string("current_text") { request["expected"] = current }
                if let done = arguments["done"] as? Bool { request["done"] = done }
                if let text = string("text") { request["text"] = text }
                if let due = string("due") { request["due"] = due }
            default:
                request["op"] = "append"
                request["text"] = string("text") ?? ""
            }
            return change(request) { reply in
                switch name {
                case "add_task":
                    return "Added to “\(note.title)” on line \(reply["line"] ?? "?"): [ ] \(reply["text"] ?? "")" + Self.dueWords(reply["due"])
                case "update_task":
                    let done = reply["done"] as? Bool == true
                    return "Task on line \(reply["line"] ?? "?") of “\(note.title)” is now: [\(done ? "x" : " ")] \(reply["text"] ?? "")" + Self.dueWords(reply["due"])
                default:
                    return "Added the text to the end of “\(note.title)”."
                }
            }
        case "create_note":
            guard let title = string("title"), !title.trimmingCharacters(in: .whitespaces).isEmpty else { return .error("Give the new note a title.") }
            var request: [String: Any] = ["op": "create_note", "title": title, "body": string("text") ?? ""]
            if let topic = string("topic") { request["topic"] = topic }
            if let starred = arguments["starred"] as? Bool { request["starred"] = starred }
            return change(request) { reply in
                var words = "Made the note “\(title)”, id \(reply["id"] ?? "?")."
                if let topic = reply["topic"] as? String { words += " Filed under \(topic)." }
                else if let topic = self.string(request["topic"]) { words += " No topic is called “\(topic)”, so it has none." }
                return words
            }
        default:
            return .error("There is no tool called “\(name)”.")
        }
    }

    private nonisolated func string(_ value: Any?) -> String? { value as? String }

    private func change(_ request: [String: Any], describe: ([String: Any]) -> String) -> ToolResult {
        guard let writer else { return .error("Changes are not possible from here.") }
        let reply = writer.send(request)
        guard reply["ok"] as? Bool == true else { return .error(reply["error"] as? String ?? "MyNotes did not make the change.") }
        return ToolResult([.text(describe(reply))])
    }

    private static func dueWords(_ due: Any?) -> String {
        guard let due = due as? String else { return "" }
        return " due:" + due
    }

    // MARK: What the agent is told

    static let instructions = """
        MyNotes holds the user's notes on this Mac. Search with search_notes, then read the notes that matter with read_note: \
        it gives the whole text with its pictures, video frames, files, links and emails in place. get_attachment gives one \
        attachment in full (a picture at full size, more frames of a video, the text of a PDF or document, a folder's contents). \
        list_tasks gives tasks note by note (each note is a project, its checklist lines its tasks). If the user allows it in \
        MyNotes, add_task, update_task, create_note and append_to_note make changes; they work only while MyNotes is open. \
        Encrypted notes and notes in the Trash are never shared or changed.
        """

    static let searchHelp = """
        Searches the user's notes, best match first. Words are looked for in titles, text, attachments (title, address, comment), \
        tasks and topic names; every word must be found. Narrow it with: title:word, body:word (text only), card:word (attachments), \
        topic:name, task:word; date:today, date:week, date:30d, date:dec, date:2026-11, date:18/12/2026, date:1/12..18/12, \
        date:>1/12 or date:<1/12 (when edited; dates are day first); created:… (same forms, when made); task:open, task:done, \
        task:overdue, due:week; has:picture, has:video, has:pdf, has:document, has:file, has:link, has:email, has:folder \
        (notes holding that kind of attachment). "Quoted words" stay together and -word (or -has:…) leaves out notes that \
        have it. card:word matches an attachment's title, address and comment, not its kind: use has: for kinds. \
        Order: with words, best match first (title matches count most); with only operators or an empty query, the most \
        recently edited first. An empty query lists the latest notes.
        """

    static let tools: [[String: Any]] = [
        [
            "name": "search_notes",
            "title": "Search notes",
            "description": searchHelp,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "What to look for, with the operators above if useful."],
                    "limit": ["type": "integer", "description": "How many notes to return, 1 to 50. 10 if left out.", "minimum": 1, "maximum": 50],
                ],
                "required": ["query"],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false, "idempotentHint": true],
        ],
        [
            "name": "read_note",
            "title": "Read a note",
            "description": "Gives one note in full: its title, dates, topics and tasks, its text with each attachment shown where it sits, and the list of attachments (pictures with the words found in them, videos with a frame and their length, PDFs, documents, folders, links, emails) with their ids, paths and comments. Up to 6 pictures and 3 video frames come with it as images; include_media: false gives a lighter answer with the words read from pictures but no images. Attachments are numbered in the order they sit in the text.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "The note's id from search_notes (its first 8 characters are enough), or its exact title."],
                    "include_media": ["type": "boolean", "description": "Send pictures and video frames as images. True if left out."],
                ],
                "required": ["id"],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false, "idempotentHint": true],
        ],
        [
            "name": "get_attachment",
            "title": "Open an attachment",
            "description": "Gives one attachment of a note in full: a picture at up to 1568 pixels with the words in it, four frames and the length of a video, the text of a PDF, Word, RTF, Markdown, code or other text file, the contents of a folder, or a link's address and preview.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "note_id": ["type": "string", "description": "The note's id."],
                    "attachment_id": ["type": "string", "description": "The attachment's id from read_note, or its number in the list there."],
                ],
                "required": ["note_id", "attachment_id"],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false, "idempotentHint": true],
        ],
        [
            "name": "list_tasks",
            "title": "List tasks",
            "description": "Gives tasks (checklist lines such as “- [ ] Call the bank due:2026-12-20”) note by note, with each note's id, progress, and each task's line, words, due date and whether it is late. Notes with late tasks come first.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "Only notes that match this search (same operators as search_notes). All notes if left out."],
                    "scope": ["type": "string", "enum": ["all", "vip_and_starred"], "description": "vip_and_starred: only the user's VIP and starred notes. all if left out."],
                    "state": ["type": "string", "enum": ["open", "done", "all"], "description": "Which tasks. open if left out."],
                    "limit": ["type": "integer", "description": "How many notes, 1 to 100. 30 if left out.", "minimum": 1, "maximum": 100],
                ],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false, "idempotentHint": true],
        ],
        [
            "name": "add_task",
            "title": "Add a task",
            "description": "Adds a task to a note, after its last task (or at the end). Needs the user to allow changes in MyNotes, and MyNotes to be open.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "note_id": ["type": "string", "description": "The note's id."],
                    "text": ["type": "string", "description": "What is to be done, one line."],
                    "due": ["type": "string", "description": "When it is due: 2026-12-20, 20/12/2026, today, tomorrow, next-week. Optional."],
                ],
                "required": ["note_id", "text"],
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false],
        ],
        [
            "name": "update_task",
            "title": "Change a task",
            "description": "Ticks or unticks a task, changes its words, or sets or removes its due date. Find it with list_tasks; pass its current words as current_text so a note that changed meanwhile is not edited in the wrong place. Needs the user to allow changes in MyNotes, and MyNotes to be open.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "note_id": ["type": "string", "description": "The note's id."],
                    "line": ["type": "integer", "description": "The task's line, from list_tasks."],
                    "current_text": ["type": "string", "description": "The task's words now, from list_tasks."],
                    "done": ["type": "boolean", "description": "true to tick it, false to untick it."],
                    "text": ["type": "string", "description": "New words for the task."],
                    "due": ["type": "string", "description": "A new due date, or an empty string to remove it."],
                ],
                "required": ["note_id", "line"],
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": true, "openWorldHint": false],
        ],
        [
            "name": "create_note",
            "title": "Add a note",
            "description": "Makes a new note. Its title is its first line; text can hold Markdown and tasks (“- [ ] …”). Needs the user to allow changes in MyNotes, and MyNotes to be open.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "title": ["type": "string", "description": "The note's title."],
                    "text": ["type": "string", "description": "What goes under the title. Optional."],
                    "topic": ["type": "string", "description": "The name of an existing topic to file it under. Optional."],
                    "starred": ["type": "boolean", "description": "Star the note. Optional."],
                ],
                "required": ["title"],
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false],
        ],
        [
            "name": "append_to_note",
            "title": "Add to a note",
            "description": "Adds text at the end of an existing note, after a blank line. Needs the user to allow changes in MyNotes, and MyNotes to be open.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "note_id": ["type": "string", "description": "The note's id."],
                    "text": ["type": "string", "description": "The text to add (Markdown)."],
                ],
                "required": ["note_id", "text"],
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false],
        ],
    ]

    // MARK: JSON

    static func encode(_ result: ToolResult) -> [String: Any] {
        [
            "content": result.content.map { block -> [String: Any] in
                switch block {
                case .text(let text): return ["type": "text", "text": text]
                case .image(let data, let mime): return ["type": "image", "data": data.base64EncodedString(), "mimeType": mime]
                }
            },
            "isError": result.isError,
        ]
    }

    static func success(id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func failure(id: Any, code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    /// One line: JSON never holds a raw line break.
    static func encode(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else {
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"The answer could not be written."}}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}
