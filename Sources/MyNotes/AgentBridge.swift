import Darwin
import Foundation
import MyNotesCore

/// Where the helper for AI agents (mynotes-mcp) sends the changes agents ask for: a socket in the
/// notes folder that only you can open. The app makes each change to the notes it holds, so nothing
/// an agent does can clash with what you are typing, and nothing changes while the app is closed.
/// One JSON request per connection, one JSON reply.
final class AgentBridge {
    private let store: NotesStore
    private let directory: URL
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "app.mynotes.agent-bridge")
    /// Called after a change, with what changed, so the app can say so.
    var onChange: ((String) -> Void)?

    init(store: NotesStore, directory: URL) {
        self.store = store
        self.directory = directory
    }

    var path: String { AgentAccess.socketURL(in: directory).path }

    func start() {
        guard listenFD < 0 else { return }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { close(fd); return }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        // Only you: the socket is made with no access for others, then checked again on every connection.
        let oldMask = umask(0o077)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(oldMask)
        guard bound == 0, listen(fd, 8) == 0 else { close(fd); return }
        chmod(path, 0o600)
        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.accept() }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    func stop() {
        source?.cancel()
        source = nil
        listenFD = -1
        unlink(path)
    }

    private func accept() {
        let client = Darwin.accept(listenFD, nil, nil)
        guard client >= 0 else { return }
        defer { close(client) }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { return }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while data.count < 4 << 20 {
            let n = read(client, &buffer, buffer.count)
            if n <= 0 { break }
            data.append(contentsOf: buffer[0..<n])
            if data.last == UInt8(ascii: "\n") { break }
        }
        let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        var reply: [String: Any] = [:]
        DispatchQueue.main.sync { reply = self.perform(request) }
        var out = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data(#"{"ok":false,"error":"No reply."}"#.utf8)
        out.append(UInt8(ascii: "\n"))
        out.withUnsafeBytes { _ = write(client, $0.baseAddress, out.count) }
    }

    /// Makes one change. Runs on the main thread, where the notes live.
    func perform(_ request: [String: Any]) -> [String: Any] {
        // "Is MyNotes open?" The helper asks before every answer to an agent.
        if request["op"] as? String == "ping" { return ["ok": true] }
        guard let access = AgentAccess.load(from: directory), access.enabled, access.canWrite else {
            return ["ok": false, "error": "MyNotes does not let agents add or change notes. In MyNotes, open the gear menu → AI Agents on This Mac → Let AI Agents Add Notes and Edit Tasks."]
        }
        func string(_ key: String) -> String? { request[key] as? String }
        func note() throws -> UUID {
            guard let text = string("note"), let id = UUID(uuidString: text) else { throw AgentEditError("The note's id is missing.") }
            return id
        }
        do {
            switch string("op") {
            case "add_task":
                let id = try note()
                let task = try store.agentAddTask(to: id, text: string("text") ?? "", due: string("due"))
                onChange?("added a task to “\(store.note(id)?.title ?? "a note")”")
                return ["ok": true, "line": task.line, "text": task.text, "due": Self.day(task.due) ?? NSNull()]
            case "update_task":
                let id = try note()
                guard let line = (request["line"] as? NSNumber)?.intValue else { throw AgentEditError("The task's line is missing.") }
                let task = try store.agentUpdateTask(in: id, line: line, expected: string("expected"),
                                                     done: request["done"] as? Bool, text: string("text"), due: string("due"))
                onChange?("changed a task in “\(store.note(id)?.title ?? "a note")”")
                return ["ok": true, "line": task.line, "text": task.text, "done": task.done, "due": Self.day(task.due) ?? NSNull()]
            case "create_note":
                let made = try store.agentCreateNote(title: string("title") ?? "", body: string("body") ?? "",
                                                     topic: string("topic"), starred: request["starred"] as? Bool ?? false)
                onChange?("added the note “\(store.note(made.id)?.title ?? "")”")
                return ["ok": true, "id": made.id.uuidString, "topic": made.filed ?? NSNull()]
            case "append":
                let id = try note()
                try store.agentAppend(to: id, text: string("text") ?? "")
                onChange?("added text to “\(store.note(id)?.title ?? "a note")”")
                return ["ok": true]
            default:
                return ["ok": false, "error": "MyNotes does not know that change."]
            }
        } catch {
            return ["ok": false, "error": "\(error)"]
        }
    }

    private static func day(_ date: Date?) -> String? {
        guard let date else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
