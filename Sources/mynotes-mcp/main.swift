import Foundation
import MyNotesAgent
import MyNotesCore

// The helper AI agents on this Mac use to search and read MyNotes, and, if you allow it, to add notes
// and tasks. It reads the notes file itself; changes go to the open MyNotes app, which makes them.
//   mynotes-mcp           MCP over stdin and stdout: Claude Desktop and Claude Code start it themselves.
//   mynotes-mcp --http    MCP over HTTP on 127.0.0.1, for agents that connect to an address (CortexOS).
//                         The MyNotes app runs this while sharing with agents is turned on.
// MYNOTES_DATA_DIR points it at another notes folder, as it does the app.

setvbuf(stdout, nil, _IOLBF, 0)

func log(_ message: String) {
    FileHandle.standardError.write(Data(("mynotes-mcp: " + message + "\n").utf8))
}

let dataDirectory: URL = {
    if let override = ProcessInfo.processInfo.environment["MYNOTES_DATA_DIR"], !override.isEmpty {
        return URL(fileURLWithPath: override, isDirectory: true)
    }
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MyNotes", isDirectory: true)
}()

let arguments = CommandLine.arguments.dropFirst()
if arguments.contains("--help") || arguments.contains("-h") {
    print("""
        mynotes-mcp: lets AI agents on this Mac search and read MyNotes, list tasks and, if you allow it,
        add notes and add or change tasks. Works only while MyNotes is open.
          mynotes-mcp           speak MCP over stdin/stdout (Claude Desktop, Claude Code)
          mynotes-mcp --http    speak MCP over HTTP on 127.0.0.1 (CortexOS); the MyNotes app starts this
        Turned on and off in the MyNotes gear menu: AI Agents on This Mac.
        """)
    exit(0)
}

/// Agents read notes only while MyNotes itself is open: quitting the app ends their access.
/// The app answers on a socket in the notes folder while sharing is on; no answer, no notes.
let writer = AppSocketWriter(directory: dataDirectory)

let server = MCPServer(connector: NotesConnector(dataDirectory: dataDirectory), writer: writer) {
    if let refusal = MCPServer.refusal(dataDirectory: dataDirectory) { return refusal }
    guard writer.appIsOpen else {
        return "MyNotes is not open. Agents can use the notes only while MyNotes is running; ask the user to open it."
    }
    return nil
}

if arguments.contains("--http") {
    guard let access = AgentAccess.load(from: dataDirectory), access.enabled else {
        log("sharing with agents is turned off in MyNotes")
        exit(2)
    }
    let http = LocalHTTPServer(port: UInt16(access.port), token: access.token, server: server)
    do {
        try http.start { problem in
            if let problem { log(problem); exit(3) }
            log("listening on http://127.0.0.1:\(access.port)/mcp")
        }
    } catch {
        log("could not start: \(error)")
        exit(3)
    }
    // Stops when sharing is turned off, or when the key changes, so it never answers with an old key.
    while true {
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        let now = AgentAccess.load(from: dataDirectory)
        // Started by the app: stop if the app is gone.
        let orphaned = arguments.contains("--from-app") && getppid() == 1
        if orphaned || now?.enabled != true || now?.token != access.token || now?.port != access.port {
            log("sharing changed; stopping")
            http.stop()
            exit(0)
        }
    }
} else {
    while let line = readLine(strippingNewline: true) {
        if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
        if let reply = await server.handle(line) {
            print(reply)
        }
    }
}
