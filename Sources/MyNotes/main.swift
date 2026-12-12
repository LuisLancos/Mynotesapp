import AppKit

// MyNotes lives in the menu bar and has no Dock icon. Notes and files both show in its panel.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
