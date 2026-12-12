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
/// Each reference shows as a card in the text, at the place its mark holds.
struct NoteTextView: NSViewRepresentable {
    /// The note's text with a mark for each reference (see `ReferenceMarks`).
    @Binding var text: String
    var isEditable = true
    var focusToken = 0
    var focusOnAppear = false
    var format: FormatCommand?
    var formatToken = 0
    /// The references this note has; only their marks become cards.
    var references: Set<UUID> = []
    /// Builds the card for a reference. The closure it is given removes the card from the text.
    var makeCard: ((UUID, @escaping () -> Void) -> AnyView)?
    /// What other apps get in place of a card when text is copied.
    var describeReference: ((UUID) -> String?)?
    /// Links, files and pictures that were pasted or dropped. Returns the references to put at the
    /// cursor (none if the note already had them), or nil if the note did not take them.
    var onIncoming: (([IncomingItem]) -> [UUID]?)?
    /// Things to add at the cursor, sent by the buttons above the note.
    var incoming: [IncomingItem] = []
    var incomingToken = 0

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NoteNSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        guard let textView = scroll.documentView as? NoteNSTextView else { return scroll }

        // Cards are placed from the classic layout manager, so make sure it is the one in use.
        textView.layoutManager?.delegate = textView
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
        textView.makeCard = makeCard
        textView.describeReference = describeReference
        textView.setMarkedString(text, references: references)
        context.coordinator.textView = textView
        context.coordinator.currentText = text
        context.coordinator.lastFocusToken = focusToken
        context.coordinator.lastFormatToken = formatToken
        context.coordinator.lastIncomingToken = incomingToken
        NoteTextStyle.apply(to: textView)

        if focusOnAppear {
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
                textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
            }
        }
        DispatchQueue.main.async { textView.layoutCards() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? NoteNSTextView else { return }
        textView.onIncoming = onIncoming
        textView.makeCard = makeCard
        textView.describeReference = describeReference
        if context.coordinator.currentText != text {
            // The note changed somewhere else (a reference was added from a button, say).
            context.coordinator.currentText = text
            let selection = textView.selectedRange()
            textView.setMarkedString(text, references: references)
            NoteTextStyle.apply(to: textView)
            let length = (textView.string as NSString).length
            textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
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
        if context.coordinator.lastIncomingToken != incomingToken {
            context.coordinator.lastIncomingToken = incomingToken
            let items = incoming
            DispatchQueue.main.async { _ = textView.take(items) }
        }
        // A card may have grown or shrunk (a longer comment, a new title).
        DispatchQueue.main.async { textView.layoutCards() }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteTextView
        weak var textView: NoteNSTextView?
        /// The text the view holds, as last given to it or last read from it.
        var currentText = ""
        var lastFocusToken = 0
        var lastFormatToken = 0
        var lastIncomingToken = 0

        init(_ parent: NoteTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            let marked = textView.markedString
            currentText = marked
            parent.text = marked
            // Leave text alone while an accent or other multi-key character is being composed.
            if !textView.hasMarkedText() {
                NoteTextStyle.apply(to: textView)
            }
            textView.layoutCards()
        }
    }
}

/// Holds a reference's place in the text. It draws nothing itself: the card is a view laid over it.
final class ReferenceAttachment: NSTextAttachment {
    let referenceID: UUID

    init(referenceID: UUID) {
        self.referenceID = referenceID
        super.init(data: nil, ofType: nil)
        attachmentCell = ReferenceAttachmentCell(imageCell: nil)
    }

    required init?(coder: NSCoder) {
        nil
    }
}

/// Reserves a full-width block in the text, as tall as the card that sits on it.
final class ReferenceAttachmentCell: NSTextAttachmentCell {
    var height: CGFloat = 90

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect, glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        NSRect(x: 0, y: 0, width: max(160, lineFrag.width - 2 * textContainer.lineFragmentPadding), height: height)
    }

    override func cellSize() -> NSSize {
        NSSize(width: 160, height: height)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {}
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int) {}
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int, layoutManager: NSLayoutManager) {}
    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView?) {}
    override func wantsToTrackMouse() -> Bool { false }
}

/// The text view behind a note. On top of ordinary editing it turns pasted or dropped links,
/// files and pictures into references shown as cards in the text, and applies the formatting buttons.
final class NoteNSTextView: NSTextView, NSLayoutManagerDelegate {
    var onIncoming: (([IncomingItem]) -> [UUID]?)?
    var makeCard: ((UUID, @escaping () -> Void) -> AnyView)?
    var describeReference: ((UUID) -> String?)?
    /// Where Paste reads from. Only the self-check points this somewhere else.
    var pasteSource: NSPasteboard = .general

    /// Text copied from a note, with the marks that stand for its cards.
    static let markedTextType = NSPasteboard.PasteboardType("app.mynotes.marked-text")

    // MARK: Cards in the text

    private var cards: [UUID: NSHostingController<AnyView>] = [:]
    private var layingOutCards = false
    private var cardLayoutPending = false

    private func referenceAttachments(in range: NSRange? = nil) -> [(attachment: ReferenceAttachment, range: NSRange)] {
        guard let storage = textStorage, storage.length > 0 else { return [] }
        var found: [(ReferenceAttachment, NSRange)] = []
        storage.enumerateAttribute(.attachment, in: range ?? NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let attachment = value as? ReferenceAttachment { found.append((attachment, range)) }
        }
        return found
    }

    var cardIDs: [UUID] {
        referenceAttachments().map(\.attachment.referenceID)
    }

    /// The card views now showing, by reference.
    var cardFrames: [UUID: NSRect] {
        cards.compactMapValues { $0.view.superview === self ? $0.view.frame : nil }
    }

    private func attachmentString(for id: UUID) -> NSAttributedString {
        let string = NSMutableAttributedString(attachment: ReferenceAttachment(referenceID: id))
        string.addAttributes(NoteTextStyle.base, range: NSRange(location: 0, length: string.length))
        return string
    }

    /// Marked text as it is shown: a card's placeholder for each mark of a known reference that is not
    /// shown yet. Other marks are dropped, so a reference never shows twice.
    private func attributed(fromMarked text: String, allowing allowed: (UUID) -> Bool) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: NoteTextStyle.base)
        var seen = Set<UUID>()
        var plan: [(NSRange, UUID?)] = []
        for (range, id) in ReferenceMarks.marks(in: text) {
            plan.append((range, allowed(id) && seen.insert(id).inserted ? id : nil))
        }
        for (range, id) in plan.reversed() {
            if let id {
                result.replaceCharacters(in: range, with: attachmentString(for: id))
            } else {
                result.replaceCharacters(in: range, with: "")
            }
        }
        return result
    }

    /// Replaces everything in the view. Not an edit: nothing is recorded for Undo.
    func setMarkedString(_ text: String, references: Set<UUID>) {
        textStorage?.setAttributedString(attributed(fromMarked: text) { references.contains($0) })
        undoManager?.removeAllActions()
        layoutCards()
    }

    /// The text with a mark in place of each card.
    func markedString(in range: NSRange? = nil) -> String {
        let ns = string as NSString
        let whole = range ?? NSRange(location: 0, length: ns.length)
        var out = ""
        var cursor = whole.location
        for (attachment, at) in referenceAttachments(in: whole) {
            out += ns.substring(with: NSRange(location: cursor, length: at.location - cursor))
            out += ReferenceMarks.mark(attachment.referenceID)
            cursor = NSMaxRange(at)
        }
        out += ns.substring(with: NSRange(location: cursor, length: NSMaxRange(whole) - cursor))
        return out
    }

    var markedString: String { markedString(in: nil) }

    private func edit(_ range: NSRange, with replacement: NSAttributedString, selectAfter: Bool = true) {
        guard isEditable, shouldChangeText(in: range, replacementString: replacement.string) else { return }
        textStorage?.replaceCharacters(in: range, with: replacement)
        didChangeText()
        if selectAfter {
            let end = NSRange(location: range.location + replacement.length, length: 0)
            setSelectedRange(end)
            scrollRangeToVisible(end)
        }
    }

    /// Puts cards for these references at the cursor, each on a line of its own.
    func insertCards(_ ids: [UUID]) {
        let present = Set(cardIDs)
        let new = ids.filter { !present.contains($0) }
        guard !new.isEmpty else { return }
        let ns = string as NSString
        let selection = selectedRange()
        let out = NSMutableAttributedString()
        let newline = NSAttributedString(string: "\n", attributes: NoteTextStyle.base)
        if selection.location > 0, ns.character(at: selection.location - 1) != 10 { out.append(newline) }
        for (index, id) in new.enumerated() {
            if index > 0 { out.append(newline) }
            out.append(attachmentString(for: id))
        }
        // Leave the cursor on a fresh line below, unless one is already there.
        let end = NSMaxRange(selection)
        if end >= ns.length || ns.character(at: end) != 10 { out.append(newline) }
        edit(selection, with: out)
        if NSMaxRange(selectedRange()) < (string as NSString).length, out.string.last != "\n" {
            setSelectedRange(NSRange(location: selectedRange().location + 1, length: 0))
        }
    }

    /// Takes a card out of the text. The note drops the reference with it; Undo brings both back.
    func removeCard(_ id: UUID) {
        guard let found = referenceAttachments().first(where: { $0.attachment.referenceID == id }) else { return }
        let ns = string as NSString
        var range = found.range
        // The card had a line to itself, so the line goes too.
        let line = ns.lineRange(for: range)
        if ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines) == "\u{FFFC}" { range = line }
        window?.makeFirstResponder(self)
        edit(range, with: NSAttributedString(string: ""))
    }

    /// Text copied from a note and pasted back: its marks become cards again.
    private func insertMarked(_ marked: String) {
        let present = Set(cardIDs)
        edit(selectedRange(), with: attributed(fromMarked: marked) { !present.contains($0) })
    }

    /// Sizes each card's block to fit the card, and puts the card's view on top of it.
    func layoutCards() {
        guard !layingOutCards, let layoutManager, let textContainer else { return }
        layingOutCards = true
        defer { layingOutCards = false }

        let found = referenceAttachments()
        let width = max(160, textContainer.size.width - 2 * textContainer.lineFragmentPadding)
        var live = Set<UUID>()
        for (attachment, range) in found {
            let id = attachment.referenceID
            guard live.insert(id).inserted else { continue }
            if cards[id] == nil, let makeCard {
                let host = NSHostingController(rootView: makeCard(id) { [weak self] in self?.removeCard(id) })
                host.sizingOptions = []
                host.view.autoresizingMask = []
                cards[id] = host
            }
            guard let host = cards[id], let cell = attachment.attachmentCell as? ReferenceAttachmentCell else { continue }
            let wanted = ceil(host.sizeThatFits(in: CGSize(width: width, height: 100_000)).height) + 8
            if abs(cell.height - wanted) > 0.5 {
                cell.height = wanted
                layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
                needsDisplay = true
            }
        }
        let origin = textContainerOrigin
        var placed = Set<UUID>()
        for (attachment, range) in found {
            let id = attachment.referenceID
            guard placed.insert(id).inserted, let host = cards[id],
                  let cell = attachment.attachmentCell as? ReferenceAttachmentCell else { continue }
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let block = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            let frame = NSRect(x: origin.x + block.minX, y: origin.y + block.minY + 4, width: width, height: cell.height - 8)
            if host.view.frame != frame { host.view.frame = frame }
            if host.view.superview !== self { addSubview(host.view) }
        }
        for (id, host) in cards where !live.contains(id) {
            host.view.removeFromSuperview()
            cards[id] = nil
        }
    }

    private func layoutCardsSoon() {
        guard !cardLayoutPending, !layingOutCards else { return }
        cardLayoutPending = true
        DispatchQueue.main.async { [weak self] in
            self?.cardLayoutPending = false
            self?.layoutCards()
        }
    }

    func layoutManager(_ layoutManager: NSLayoutManager, didCompleteLayoutFor textContainer: NSTextContainer?, atEnd layoutFinishedFlag: Bool) {
        if !cards.isEmpty || !referenceAttachments().isEmpty { layoutCardsSoon() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged { layoutCardsSoon() }
    }

    // MARK: Copy and paste

    private func hasCards(in range: NSRange) -> Bool {
        range.length > 0 && !referenceAttachments(in: range).isEmpty
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let range = selectedRange()
        guard hasCards(in: range) else { return super.writeSelection(to: pboard, types: types) }
        // MyNotes reads the marks back as cards; other apps get each reference as a line of text.
        let marked = markedString(in: range)
        pboard.declareTypes([Self.markedTextType, .string], owner: nil)
        pboard.setString(marked, forType: Self.markedTextType)
        pboard.setString(ReferenceMarks.replacing(in: marked) { self.describeReference?($0) }, forType: .string)
        return true
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        // Pictures, files and links can be pasted too, which keeps Paste switched on for them.
        super.readablePasteboardTypes + [.png, .tiff, .fileURL, .URL]
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), isEditable,
           pasteSource.availableType(from: [Self.markedTextType, .png, .tiff, .fileURL, .URL, .string]) != nil {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }

    /// Adds links, files and pictures to the note and shows them at the cursor. False if the note did not take them.
    @discardableResult
    func take(_ items: [IncomingItem]) -> Bool {
        guard isEditable, !items.isEmpty, let ids = onIncoming?(items) else { return false }
        insertCards(ids)
        return true
    }

    /// Turns links, files or a picture on the pasteboard into references. Returns false when it holds ordinary text.
    func takeIncoming(from pasteboard: NSPasteboard) -> Bool {
        guard isEditable, onIncoming != nil else { return false }
        return take(Incoming.items(from: pasteboard, plainText: true, images: true))
    }

    override func paste(_ sender: Any?) {
        if isEditable, let marked = pasteSource.string(forType: Self.markedTextType) {
            insertMarked(marked)
            return
        }
        if takeIncoming(from: pasteSource) { return }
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

    /// Dragging text that holds a card to another place in the same note would lose the card, so it is refused.
    /// Cut and paste moves a card.
    private func isOwnDragWithCards(_ sender: NSDraggingInfo) -> Bool {
        (sender.draggingSource as AnyObject?) === self && hasCards(in: selectedRange())
    }

    private func setDropHighlight(_ on: Bool) {
        guard let scroll = enclosingScrollView else { return }
        scroll.wantsLayer = true
        scroll.layer?.borderColor = NSColor.controlAccentColor.cgColor
        scroll.layer?.borderWidth = on ? 3 : 0
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if isOwnDragWithCards(sender) { return [] }
        guard !incoming(sender).isEmpty else { return super.draggingEntered(sender) }
        setDropHighlight(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if isOwnDragWithCards(sender) { return [] }
        guard !incoming(sender).isEmpty else { return super.draggingUpdated(sender) }
        // Show where the cards will go.
        let point = convert(sender.draggingLocation, from: nil)
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setDropHighlight(false)
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if isOwnDragWithCards(sender) { return false }
        return incoming(sender).isEmpty ? super.prepareForDragOperation(sender) : true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if isOwnDragWithCards(sender) { return false }
        let items = incoming(sender)
        setDropHighlight(false)
        guard !items.isEmpty else { return super.performDragOperation(sender) }
        if sender.draggingDestinationWindow != nil {
            let point = convert(sender.draggingLocation, from: nil)
            setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
        }
        return take(items)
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

    static let base: [NSAttributedString.Key: Any] = [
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

        // Cards keep their place: everything is restyled except their placeholders.
        var cardRanges: [NSRange] = []
        storage.enumerateAttribute(.attachment, in: full) { value, range, _ in
            if value != nil { cardRanges.append(range) }
        }

        storage.beginEditing()
        var plain = 0
        for range in cardRanges {
            if range.location > plain { storage.setAttributes(base, range: NSRange(location: plain, length: range.location - plain)) }
            plain = NSMaxRange(range)
        }
        if plain < ns.length { storage.setAttributes(base, range: NSRange(location: plain, length: ns.length - plain)) }

        // The first line that has writing is the title. A card is not writing.
        let blank = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FFFC}"))
        var location = 0
        while location < ns.length {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            if !ns.substring(with: line).trimmingCharacters(in: blank).isEmpty {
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
