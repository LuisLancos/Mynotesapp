// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MyNotes",
    platforms: [.macOS(.v14)],
    targets: [
        // Models, storage, expiry and export. No UI, fully unit-tested.
        .target(name: "MyNotesCore"),
        // What AI agents on this Mac can ask of the notes: search, read, attachments, tasks; changes go through the app.
        .target(name: "MyNotesAgent", dependencies: ["MyNotesCore"]),
        // The menu bar app.
        .executableTarget(name: "MyNotes", dependencies: ["MyNotesCore"]),
        // The helper agents start (stdio) or that the app runs on 127.0.0.1 (HTTP). Speaks MCP.
        .executableTarget(name: "mynotes-mcp", dependencies: ["MyNotesAgent"]),
        .testTarget(name: "MyNotesCoreTests", dependencies: ["MyNotesCore"]),
        .testTarget(name: "MyNotesAgentTests", dependencies: ["MyNotesAgent"]),
    ]
)
