import AppKit

// MyNotes lives in the menu bar. It only takes a Dock icon while a file reader window is open.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
