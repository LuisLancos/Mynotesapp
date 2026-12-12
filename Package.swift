// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MyNotes",
    platforms: [.macOS(.v14)],
    targets: [
        // Models, storage, expiry and export. No UI, fully unit-tested.
        .target(name: "MyNotesCore"),
        // The menu bar app.
        .executableTarget(name: "MyNotes", dependencies: ["MyNotesCore"]),
        .testTarget(name: "MyNotesCoreTests", dependencies: ["MyNotesCore"]),
    ]
)
