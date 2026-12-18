import Darwin
import Foundation
import MyNotesCore

/// Sends a change an agent asked for to the MyNotes app, which makes it. Changes go through the
/// app, never straight to the notes file, so they cannot clash with your own typing.
public protocol NotesWriter {
    func send(_ request: [String: Any]) -> [String: Any]
}

/// Talks to the app over the socket it keeps in the notes folder.
public struct AppSocketWriter: NotesWriter {
    /// Whether the MyNotes app that keeps these notes is open and answering.
    public var appIsOpen: Bool { send(["op": "ping"])["ok"] as? Bool == true }

    public let path: String

    public init(directory: URL) {
        path = AgentAccess.socketURL(in: directory).path
    }

    public func send(_ request: [String: Any]) -> [String: Any] {
        let closed: [String: Any] = ["ok": false, "error": "MyNotes is not open, so nothing can be changed. Ask the user to open MyNotes."]
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return closed }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return closed }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return closed }
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        guard var out = try? JSONSerialization.data(withJSONObject: request) else { return ["ok": false, "error": "The change could not be written."] }
        out.append(UInt8(ascii: "\n"))
        let sent = out.withUnsafeBytes { write(fd, $0.baseAddress, out.count) }
        guard sent == out.count else { return closed }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            data.append(contentsOf: buffer[0..<n])
            if data.last == UInt8(ascii: "\n") { break }
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            ?? ["ok": false, "error": "MyNotes did not answer."]
    }
}
