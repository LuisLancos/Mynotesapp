import AppKit

/// The dialog that asks for the notes password: to set it, to unlock, or to change it.
/// What you type is kept as you type it, the dialog shows straight away whether a password and
/// its repeat are the same, and the button only works once they are.
///
/// It is made of plain AppKit controls on purpose. The dialog is opened from buttons in the notes
/// panel, and controls drawn by SwiftUI did not answer clicks while that button was still at work.
final class PasswordPrompt: NSObject, NSTextFieldDelegate {
    let title: String
    let text: String
    let problem: String
    let labels: [String]
    let button: String
    /// The fields that have to hold the same text: a new password and its repeat.
    let matching: [Int]

    private(set) var values: [String]
    private(set) var showsText = false

    private var accepted = false
    private var finished = false

    private var hiddenFields: [NSSecureTextField] = []
    private var plainFields: [NSTextField] = []
    private var statusIcon: NSImageView?
    private var statusText: NSTextField?
    private var acceptButton: NSButton?
    private var cancelButton: NSButton?
    private var showBox: NSButton?

    /// The prompt on screen now, if any, and its window.
    private(set) static weak var current: PasswordPrompt?
    private(set) weak var window: NSWindow?

    /// The width of the fields; the dialog is this plus a margin on each side.
    private static let width: CGFloat = 352

    init(title: String, text: String, problem: String = "", labels: [String], matching: [Int] = [], button: String) {
        self.title = title
        self.text = text
        self.problem = problem
        self.labels = labels
        self.matching = matching
        self.button = button
        values = Array(repeating: "", count: labels.count)
    }

    /// Whether the password and its repeat are the same. Nil while there is nothing to compare yet.
    var matches: Bool? {
        let typed = matching.map { values[$0] }
        guard typed.count > 1, !typed.contains(where: \.isEmpty) else { return nil }
        return Set(typed).count == 1
    }

    var ready: Bool {
        !values.contains(where: \.isEmpty) && (matching.count < 2 || matches == true)
    }

    func finish(accept: Bool) {
        guard !finished, !accept || ready else { return }
        accepted = accept
        finished = true
    }

    /// Ticks or unticks "Show what I type".
    func setShowsText(_ on: Bool) {
        showBox?.state = on ? .on : .off
        toggleShow(nil)
    }

    // MARK: Where things are, for the app's own checks

    private func centre(of view: NSView?) -> NSPoint? {
        view.map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) }
    }

    var acceptButtonCentre: NSPoint? { centre(of: acceptButton) }
    var cancelButtonCentre: NSPoint? { centre(of: cancelButton) }
    var showBoxCentre: NSPoint? { centre(of: showBox) }
    func field(_ index: Int) -> NSTextField { showsText ? plainFields[index] : hiddenFields[index] }
    func fieldCentre(_ index: Int) -> NSPoint? { centre(of: field(index)) }

    /// The field the cursor is in, if any.
    var focusedField: Int? {
        guard let editor = window?.firstResponder as? NSTextView, let owner = editor.delegate as? NSTextField else { return nil }
        return (hiddenFields + plainFields).contains(owner) ? owner.tag : nil
    }

    // MARK: Building the dialog

    private static let margin: CGFloat = 24
    private static let iconSize: CGFloat = 40

    private func label(_ string: String, size: CGFloat, weight: NSFont.Weight = .regular, colour: NSColor, width: CGFloat) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: string)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = colour
        label.isSelectable = false
        label.preferredMaxLayoutWidth = width
        return label
    }

    private func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    private func makeContent() -> NSView {
        let width = Self.width

        // A padlock on the accent colour, with the title and the explanation beside it.
        let tile = NSBox()
        tile.boxType = .custom
        tile.borderWidth = 0
        tile.cornerRadius = 10
        tile.fillColor = .controlAccentColor
        tile.translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        icon.contentTintColor = .white
        icon.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(icon)
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: Self.iconSize),
            tile.heightAnchor.constraint(equalToConstant: Self.iconSize),
            icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
        ])
        let beside = width - Self.iconSize - 14
        let words = column([
            label(title, size: 15, weight: .semibold, colour: .labelColor, width: beside),
            label(text, size: 12, colour: .secondaryLabelColor, width: beside),
        ], spacing: 4)
        let header = NSStackView(views: [tile, words])
        header.alignment = .top
        header.spacing = 14

        // Each password has its name above it, and two fields in the same place:
        // one that hides what is typed and one that shows it.
        var rows: [NSView] = []
        for (index, name) in labels.enumerated() {
            let hidden = NSSecureTextField()
            let plain = NSTextField()
            for field in [hidden, plain] {
                field.tag = index
                field.delegate = self
                field.bezelStyle = .roundedBezel
                field.controlSize = .large
                field.font = .systemFont(ofSize: NSFont.systemFontSize(for: .large))
                field.setAccessibilityLabel(name)
                field.translatesAutoresizingMaskIntoConstraints = false
                field.widthAnchor.constraint(equalToConstant: width).isActive = true
            }
            plain.isHidden = true
            hiddenFields.append(hidden)
            plainFields.append(plain)
            rows.append(column([label(name, size: 11, weight: .medium, colour: .secondaryLabelColor, width: width), hidden, plain], spacing: 4))
        }
        let fields = column(rows, spacing: 10)

        let show = NSButton(checkboxWithTitle: "Show what I type", target: self, action: #selector(toggleShow(_:)))
        showBox = show

        // One line for what the dialog has to say: a wrong password, or whether the two entries match.
        var status: NSView?
        if matching.count > 1 || !problem.isEmpty {
            let image = NSImageView()
            image.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            let words = NSTextField(labelWithString: " ")
            words.font = .systemFont(ofSize: 12, weight: .medium)
            statusIcon = image
            statusText = words
            let row = NSStackView(views: [image, words])
            row.spacing = 6
            status = row
        }

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed(_:)))
        cancel.keyEquivalent = "\u{1B}"
        let accept = NSButton(title: button, target: self, action: #selector(acceptPressed(_:)))
        accept.keyEquivalent = "\r"
        for item in [cancel, accept] {
            item.controlSize = .large
            item.translatesAutoresizingMaskIntoConstraints = false
            item.widthAnchor.constraint(greaterThanOrEqualToConstant: 84).isActive = true
        }
        cancelButton = cancel
        acceptButton = accept
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancel, accept])
        buttons.spacing = 10
        buttons.translatesAutoresizingMaskIntoConstraints = false
        buttons.widthAnchor.constraint(equalToConstant: width).isActive = true

        let stack = column([header, fields, show] + [status].compactMap { $0 } + [buttons], spacing: 14)
        stack.setCustomSpacing(18, after: header)
        stack.setCustomSpacing(18, after: status ?? show)
        stack.translatesAutoresizingMaskIntoConstraints = false

        // The same margin on every side.
        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.margin),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.margin),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.margin),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.margin),
            root.widthAnchor.constraint(equalToConstant: width + 2 * Self.margin),
        ])
        refresh()
        return root
    }

    /// Brings the status line and the button in line with what has been typed.
    private func refresh() {
        let say: (symbol: String, text: String, colour: NSColor)?
        switch matches {
        case true?: say = ("checkmark.circle.fill", "The two passwords match", .systemGreen)
        case false?: say = ("exclamationmark.triangle.fill", "The two passwords are different", .systemOrange)
        case nil: say = problem.isEmpty ? nil : ("xmark.octagon.fill", problem, .systemRed)
        }
        if let say {
            statusIcon?.image = NSImage(systemSymbolName: say.symbol, accessibilityDescription: nil)
            statusIcon?.contentTintColor = say.colour
            statusText?.stringValue = say.text
            statusText?.textColor = say.colour
        }
        // The line keeps its place when there is nothing to say, so the dialog does not jump.
        statusIcon?.alphaValue = say == nil ? 0 : 1
        statusText?.alphaValue = say == nil ? 0 : 1
        acceptButton?.isEnabled = ready
    }

    // MARK: Typing

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, values.indices.contains(field.tag) else { return }
        values[field.tag] = field.stringValue
        refresh()
    }

    /// Return goes to the next field that is still empty, and finishes once everything is in order.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        let index = control.tag
        if ready {
            finish(accept: true)
        } else if let next = values.indices.first(where: { $0 > index && values[$0].isEmpty })
                    ?? values.indices.first(where: { values[$0].isEmpty }) {
            window?.makeFirstResponder(field(next))
        } else {
            // Everything is filled in but the repeat is different: select it, ready to be typed again.
            textView.selectAll(nil)
        }
        return true
    }

    @objc private func acceptPressed(_ sender: Any?) {
        finish(accept: true)
    }

    @objc private func cancelPressed(_ sender: Any?) {
        finish(accept: false)
    }

    /// Shows the passwords as ordinary text, or hides them again. The cursor stays in its field.
    @objc private func toggleShow(_ sender: Any?) {
        let focused = focusedField
        showsText = showBox?.state == .on
        for index in values.indices {
            hiddenFields[index].stringValue = values[index]
            plainFields[index].stringValue = values[index]
            hiddenFields[index].isHidden = showsText
            plainFields[index].isHidden = !showsText
        }
        window?.recalculateKeyViewLoop()
        if let focused {
            window?.makeFirstResponder(field(focused))
            // Put the cursor at the end rather than selecting everything.
            (window?.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: (values[focused] as NSString).length, length: 0))
        }
    }

    // MARK: Running

    /// Shows the dialog and waits for it. Returns what was typed, or nil when cancelled.
    func run() -> [String]? {
        let content = makeContent()
        let window = NSPanel(
            contentRect: NSRect(origin: .zero, size: content.fittingSize),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.level = .modalPanel
        window.contentView = content
        window.setContentSize(content.fittingSize)
        window.autorecalculatesKeyViewLoop = true
        window.center()

        Self.current = self
        self.window = window
        // The window that had the keyboard gets it back afterwards, so the notes panel does not
        // take the dialog closing for you leaving, and close (which would lock the notes again).
        let before = NSApp.keyWindow
        NSApp.activate(ignoringOtherApps: true)
        let session = NSApp.beginModalSession(for: window)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(hiddenFields.first)
        // The dialog's own loop: it ends as soon as a button or Return has said so.
        while !finished {
            if NSApp.runModalSession(session) != .continue { break }
            RunLoop.current.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.03))
        }
        NSApp.endModalSession(session)
        window.orderOut(nil)
        if let before, before.isVisible { before.makeKey() }
        Self.current = nil
        return accepted ? values : nil
    }
}
