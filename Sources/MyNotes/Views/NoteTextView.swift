import AppKit
import MyNotesCore
import SwiftUI

/// The formatting buttons above a note. Each one writes plain Markdown marks into the text.
enum FormatCommand {
    case bold, italic, strike, code, heading, bullet, checkbox, quote
}

/// The note editor. The text stays plain; while you type it is dressed up for reading:
/// the first line is shown as a title, headings are larger, web addresses become clickable,
/// and `**bold**`, `*italic*`, `~~struck~~` and `code` are styled.
struct NoteTextView: NSViewRepresentable {
    @Binding var text: String
    var isEditable = true
    var focusToken = 0
    var focusOnAppear = false
    var format: FormatCommand?
    var formatToken = 0
    /// Links, files and pictures that were pasted or dropped. Returns true if the note took them.
    var onIncoming: (([IncomingItem]) -> Bool)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NoteNSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        guard let textView = scroll.documentView as? NoteNSTextView else { return scroll }

        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        textView.isEditable = isEditable
        textView.onIncoming = onIncoming
        textView.string = text
        context.coordinator.textView = textView
        context.coordinator.lastFocusToken = focusToken
        context.coordinator.lastFormatToken = formatToken
        NoteTextStyle.apply(to: textView)

        if focusOnAppear {
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
                textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? NoteNSTextView else { return }
        textView.onIncoming = onIncoming
        if textView.string != text {
            textView.string = text
            NoteTextStyle.apply(to: textView)
        }
        if textView.isEditable != isEditable { textView.isEditable = isEditable }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
        if context.coordinator.lastFormatToken != formatToken {
            context.coordinator.lastFormatToken = formatToken
            if let format {
                DispatchQueue.main.async { textView.applyFormat(format) }
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteTextView
        weak var textView: NSTextView?
        var lastFocusToken = 0
        var lastFormatToken = 0

        init(_ parent: NoteTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            parent.text = textView.string
            // Leave text alone while an accent or other multi-key character is being composed.
            if !textView.hasMarkedText() {
                NoteTextStyle.apply(to: textView)
            }
        }
    }
}

/// The text view behind a note. On top of ordinary editing it turns pasted or dropped links,
/// files and pictures into references, and applies the formatting buttons.
final class NoteNSTextView: NSTextView {
    var onIncoming: (([IncomingItem]) -> Bool)?

    // MARK: Paste

    /// Turns links, files or a picture on the pasteboard into references. Returns false when it holds ordinary text.
    func takeIncoming(from pasteboard: NSPasteboard) -> Bool {
        guard isEditable, let onIncoming else { return false }
        let items = Incoming.items(from: pasteboard, plainText: true, images: true)
        return !items.isEmpty && onIncoming(items)
    }

    override func paste(_ sender: Any?) {
        if takeIncoming(from: .general) { return }
        super.paste(sender)
    }

    // MARK: Drag and drop

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + Incoming.dragTypes
    }

    private func incoming(_ sender: NSDraggingInfo) -> [IncomingItem] {
        guard isEditable, onIncoming != nil else { return [] }
        return Incoming.items(from: sender.draggingPasteboard, plainText: false)
    }

    private func setDropHighlight(_ on: Bool) {
        guard let scroll = enclosingScrollView else { return }
        scroll.wantsLayer = true
        scroll.layer?.borderColor = NSColor.controlAccentColor.cgColor
        scroll.layer?.borderWidth = on ? 3 : 0
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !incoming(sender).isEmpty else { return super.draggingEntered(sender) }
        setDropHighlight(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        incoming(sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setDropHighlight(false)
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        incoming(sender).isEmpty ? super.prepareForDragOperation(sender) : true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let items = incoming(sender)
        setDropHighlight(false)
        guard !items.isEmpty else { return super.performDragOperation(sender) }
        return onIncoming?(items) ?? false
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        setDropHighlight(false)
        super.concludeDragOperation(sender)
    }

    // MARK: Formatting

    private func replace(_ range: NSRange, with replacement: String, select: NSRange) {
        guard shouldChangeText(in: range, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: range, with: replacement)
        didChangeText()
        setSelectedRange(select)
    }

    func applyFormat(_ command: FormatCommand) {
        guard isEditable else { return }
        window?.makeFirstResponder(self)
        switch command {
        case .bold: wrapSelection("**")
        case .italic: wrapSelection("*")
        case .strike: wrapSelection("~~")
        case .code: wrapSelection("`")
        case .heading: changeLines { lines in
            lines.map { line in
                let hashes = line.prefix { $0 == "#" }.count
                let rest = line.dropFirst(hashes).drop { $0 == " " }
                // Each press goes one level down, then back to plain text.
                let level = hashes >= 3 ? 0 : hashes + 1
                return level == 0 ? String(rest) : String(repeating: "#", count: level) + " " + rest
            }
        }
        case .bullet: toggleLinePrefix("- ")
        case .checkbox: toggleLinePrefix("- [ ] ")
        case .quote: toggleLinePrefix("> ")
        }
    }

    private func wrapSelection(_ marker: String) {
        let selection = selectedRange()
        let selected = (string as NSString).substring(with: selection)
        let length = (marker as NSString).length
        if selected.hasPrefix(marker), selected.hasSuffix(marker), (selected as NSString).length >= 2 * length {
            let inner = String(selected.dropFirst(marker.count).dropLast(marker.count))
            replace(selection, with: inner, select: NSRange(location: selection.location, length: (inner as NSString).length))
        } else if selection.length == 0 {
            replace(selection, with: marker + marker, select: NSRange(location: selection.location + length, length: 0))
        } else {
            let wrapped = marker + selected + marker
            replace(selection, with: wrapped, select: NSRange(location: selection.location, length: (wrapped as NSString).length))
        }
    }

    private func changeLines(_ change: ([String]) -> [String]) {
        let ns = string as NSString
        let range = ns.lineRange(for: selectedRange())
        let block = ns.substring(with: range)
        let endsWithNewline = block.hasSuffix("\n")
        var lines = block.components(separatedBy: "\n")
        if endsWithNewline { lines.removeLast() }
        let result = change(lines).joined(separator: "\n")
        replace(range, with: result + (endsWithNewline ? "\n" : ""),
                select: NSRange(location: range.location + (result as NSString).length, length: 0))
    }

    private func toggleLinePrefix(_ prefix: String) {
        changeLines { lines in
            let filled = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let allMarked = !filled.isEmpty && filled.allSatisfy { $0.hasPrefix(prefix) }
            return lines.map { line in
                if allMarked { return line.hasPrefix(prefix) ? String(line.dropFirst(prefix.count)) : line }
                if line.trimmingCharacters(in: .whitespaces).isEmpty && lines.count > 1 { return line }
                return prefix + line
            }
        }
    }
}

enum NoteTextStyle {
    static let bodyFont = NSFont.systemFont(ofSize: 14)
    static let titleFont = NSFont.systemFont(ofSize: 18, weight: .semibold)
    private static let headingFonts = [
        NSFont.systemFont(ofSize: 18, weight: .semibold),
        NSFont.systemFont(ofSize: 16, weight: .semibold),
        NSFont.systemFont(ofSize: 14, weight: .bold),
    ]
    private static let boldFont = NSFont.systemFont(ofSize: 14, weight: .bold)
    private static let italicFont = NSFontManager.shared.convert(NSFont.systemFont(ofSize: 14), toHaveTrait: .italicFontMask)
    private static let codeFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)

    private static let paragraph: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 3
        return p
    }()

    private static let base: [NSAttributedString.Key: Any] = [
        .font: bodyFont,
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: paragraph,
    ]

    private static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: options)
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let bold = regex(#"(\*\*)(?=\S)([^\n]+?)(?<=\S)(\*\*)"#)
    private static let italic = regex(#"(?<![\*\w])(\*)(?=[^\s\*])([^\n\*]+?)(?<=[^\s\*])(\*)(?![\*\w])"#)
    private static let strike = regex(#"(~~)(?=\S)([^\n]+?)(?<=\S)(~~)"#)
    private static let heading = regex(#"^(#{1,6})[ \t]+(.+)$"#, .anchorsMatchLines)
    private static let quote = regex(#"^>[ \t]?.*$"#, .anchorsMatchLines)
    private static let doneTask = regex(#"^[ \t]*[-*] \[[xX]\] .*$"#, .anchorsMatchLines)
    private static let listMark = regex(#"^[ \t]*([-*+]|\d+\.)(?: \[[ xX]\])? "#, .anchorsMatchLines)
    private static let codeSpan = regex(#"`[^`\n]+`"#)
    private static let codeBlock = regex(#"^```[^\n]*\n[\s\S]*?^```[ \t]*$"#, .anchorsMatchLines)

    static func apply(to textView: NSTextView) {
        guard let storage = textView.textStorage else { return }
        let text = storage.string
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)

        storage.beginEditing()
        storage.setAttributes(base, range: full)

        // The first line that has text is the title.
        var location = 0
        while location < ns.length {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            if !ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                storage.addAttribute(.font, value: titleFont, range: line)
                break
            }
            location = NSMaxRange(line)
        }

        // Very long notes skip the decoration so typing stays quick.
        if ns.length < 200_000 {
            let faint = NSColor.tertiaryLabelColor
            heading?.enumerateMatches(in: text, range: full) { match, _, _ in
                guard let match else { return }
                let level = min(match.range(at: 1).length, headingFonts.count)
                storage.addAttribute(.font, value: headingFonts[level - 1], range: match.range)
                storage.addAttribute(.foregroundColor, value: faint, range: match.range(at: 1))
            }
            quote?.enumerateMatches(in: text, range: full) { match, _, _ in
                guard let match else { return }
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: match.range)
            }
            listMark?.enumerateMatches(in: text, range: full) { match, _, _ in
                guard let match else { return }
                storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: match.range)
            }
            doneTask?.enumerateMatches(in: text, range: full) { match, _, _ in
                guard let match else { return }
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: match.range)
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: match.range)
            }
            for (regex, font) in [(bold, boldFont), (italic, italicFont)] {
                regex?.enumerateMatches(in: text, range: full) { match, _, _ in
                    guard let match else { return }
                    storage.addAttribute(.font, value: font, range: match.range(at: 2))
                    storage.addAttribute(.foregroundColor, value: faint, range: match.range(at: 1))
                    storage.addAttribute(.foregroundColor, value: faint, range: match.range(at: 3))
                }
            }
            strike?.enumerateMatches(in: text, range: full) { match, _, _ in
                guard let match else { return }
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: match.range(at: 2))
                storage.addAttribute(.foregroundColor, value: faint, range: match.range(at: 1))
                storage.addAttribute(.foregroundColor, value: faint, range: match.range(at: 3))
            }
            // Code is drawn last and as it is written: marks inside it are not formatting.
            let codeBackground = NSColor.labelColor.withAlphaComponent(0.07)
            for regex in [codeSpan, codeBlock] {
                regex?.enumerateMatches(in: text, range: full) { match, _, _ in
                    guard let match else { return }
                    storage.addAttributes([
                        .font: codeFont,
                        .foregroundColor: NSColor.labelColor,
                        .backgroundColor: codeBackground,
                    ], range: match.range)
                    storage.removeAttribute(.strikethroughStyle, range: match.range)
                }
            }
            detector?.enumerateMatches(in: text, range: full) { match, _, _ in
                guard let match, let url = match.url else { return }
                storage.addAttribute(.link, value: url, range: match.range)
            }
        }
        storage.endEditing()
        textView.typingAttributes = base
    }
}
