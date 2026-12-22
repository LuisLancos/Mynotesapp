import AppKit
import MyNotesCore
import SwiftUI

/// The formatting buttons above a note. Each one writes plain Markdown marks into the text.
enum FormatCommand {
    case bold, italic, strike, code, heading, bullet, checkbox, quote, table
}

/// What a card can ask of the text it sits in.
struct CardHooks {
    /// Takes the card out of the text.
    var remove: () -> Void
    /// The card's handle is being dragged, and then let go: the card moves to the line under the pointer.
    /// The point is where the pointer is, measured from the card's own top left corner.
    var dragChanged: (CGPoint) -> Void
    var dragEnded: (CGPoint) -> Void
    /// The name of the card's own coordinate space, which those points are in.
    static let space = "card"
    /// The card's text was replaced from outside, so what was typed there can no longer be undone step by step.
    var forgetUndo: () -> Void
}

/// Holds a card's view inside the note's text. Typing in a card (its title, its comments) has its own
/// Undo history, so ⌘Z in the note never reaches into a card, and the other way round.
final class CardContainer: NSView {
    let host: NSHostingController<AnyView>
    private let cardUndo = UndoManager()

    init(host: NSHostingController<AnyView>) {
        self.host = host
        super.init(frame: .zero)
        host.view.autoresizingMask = [.width, .height]
        addSubview(host.view)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }
    override var undoManager: UndoManager? { cardUndo }

    func forgetUndo() {
        cardUndo.removeAllActions()
    }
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
    /// Builds the card for a reference.
    var makeCard: ((UUID, CardHooks) -> AnyView)?
    /// What other apps get in place of a card when text is copied.
    var describeReference: ((UUID) -> String?)?
    /// Links, files and pictures that were pasted or dropped. Returns the references to put at the
    /// cursor (none if the note already had them), or nil if the note did not take them.
    var onIncoming: (([IncomingItem]) -> [UUID]?)?
    /// Things to add at the cursor, sent by the buttons above the note.
    var incoming: [IncomingItem] = []
    var incomingToken = 0
    /// A line to bring into view with the cursor at its end, then `onRevealed` is called.
    var revealLine: Int?
    var onRevealed: (() -> Void)?
    /// The words being searched for: they are marked in the text, and the first one is brought into view.
    var highlight: [String] = []
    /// The card to bring into view when the words are in a card and not in the text.
    var highlightReference: UUID?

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
        let replaced = context.coordinator.currentText != text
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
        let coordinator = context.coordinator
        if let line = revealLine {
            let done = onRevealed
            DispatchQueue.main.async {
                let ns = textView.string as NSString
                var location = 0
                for _ in 0..<line where location < ns.length {
                    location = NSMaxRange(ns.lineRange(for: NSRange(location: location, length: 0)))
                }
                let range = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0))
                let end = NSMaxRange(range) - (ns.substring(with: range).hasSuffix("\n") ? 1 : 0)
                textView.window?.makeFirstResponder(textView)
                textView.setSelectedRange(NSRange(location: end, length: 0))
                textView.scrollRangeToVisible(range)
                textView.showFindIndicator(for: range)
                done?()
            }
        }
        if coordinator.lastHighlight != highlight || (replaced && !highlight.isEmpty) {
            let changed = coordinator.lastHighlight != highlight
            coordinator.lastHighlight = highlight
            DispatchQueue.main.async { coordinator.showSearch(reveal: changed) }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteTextView
        weak var textView: NoteNSTextView?
        /// The text the view holds, as last given to it or last read from it.
        var currentText = ""
        var lastFocusToken = 0
        var lastFormatToken = 0
        var lastIncomingToken = 0
        var lastHighlight: [String] = []

        /// Marks the searched words in the text. With `reveal`, also scrolls to the first of them, or to
        /// the card that has them. The marks are drawn over the text and are not part of the note.
        func showSearch(reveal: Bool) {
            guard let textView, let layout = textView.layoutManager else { return }
            let string = textView.string
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: (string as NSString).length))
            guard !lastHighlight.isEmpty else { return }
            let found = SearchText.ranges(of: lastHighlight, in: string).map { NSRange($0, in: string) }
            for range in found {
                layout.addTemporaryAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.5), forCharacterRange: range)
            }
            guard reveal else { return }
            if let first = found.first {
                textView.scrollRangeToVisible(first)
            } else if let card = parent.highlightReference, let storage = textView.textStorage {
                storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                    guard (value as? ReferenceAttachment)?.referenceID == card else { return }
                    textView.scrollRangeToVisible(range)
                    stop.pointee = true
                }
            }
        }

        /// The note's own Undo history. The cards are SwiftUI views, and SwiftUI takes over the grouping of
        /// whatever Undo history its views find; sharing one made a single Undo take back many changes.
        private let undo = StepUndoManager()

        init(_ parent: NoteTextView) {
            self.parent = parent
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            undo
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            undo.openStep()
            return true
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
            if !lastHighlight.isEmpty { showSearch(reveal: false) }
        }
    }
}

/// An Undo history that makes its own steps: everything changed in one go (a key, a paste, a button)
/// is one step. The usual automatic grouping stopped closing its steps once a note had cards in it,
/// so one Undo took back many changes; here each step is opened and closed explicitly.
final class StepUndoManager: UndoManager {
    private var closing = false

    override init() {
        super.init()
        groupsByEvent = false
    }

    /// Call before something is recorded. Opens a step if none is open, and closes it when the app is next idle.
    func openStep() {
        guard !isUndoing, !isRedoing, isUndoRegistrationEnabled else { return }
        if groupingLevel == 0 { beginUndoGrouping() }
        guard !closing else { return }
        closing = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.closing = false
            if self.groupingLevel > 0, !self.isUndoing, !self.isRedoing { self.endUndoGrouping() }
        }
    }

    override func registerUndo(withTarget target: Any, selector: Selector, object: Any?) {
        openStep()
        super.registerUndo(withTarget: target, selector: selector, object: object)
    }

    override func prepare(withInvocationTarget target: Any) -> Any {
        openStep()
        return super.prepare(withInvocationTarget: target)
    }

    override func undo() {
        if groupingLevel > 0, !isUndoing, !isRedoing { endUndoGrouping() }
        super.undo()
    }

    override func redo() {
        if groupingLevel > 0, !isUndoing, !isRedoing { endUndoGrouping() }
        super.redo()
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
    var makeCard: ((UUID, CardHooks) -> AnyView)?
    var describeReference: ((UUID) -> String?)?
    /// Where Paste reads from. Only the self-check points this somewhere else.
    var pasteSource: NSPasteboard = .general

    /// Text copied from a note, with the marks that stand for its cards.
    static let markedTextType = NSPasteboard.PasteboardType("app.mynotes.marked-text")

    // MARK: Cards in the text

    private var cards: [UUID: CardContainer] = [:]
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
        cards.compactMapValues { $0.superview === self ? $0.frame : nil }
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
        editedTable = nil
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

    // MARK: Moving a card by its handle

    private var dropLine: NSView?
    private var draggedCard: UUID?

    /// Where the pointer is in the note, given where the drag says it is over the card being dragged.
    private func pointer(_ inCard: CGPoint, of id: UUID) -> NSPoint? {
        guard let card = cards[id], card.superview === self else { return nil }
        return NSPoint(x: card.frame.minX + inCard.x, y: card.frame.minY + inCard.y)
    }

    /// The start of the line a card dropped at this point would go in front of (the end of the text for below everything).
    func lineStart(forDropAt point: NSPoint) -> Int {
        let ns = string as NSString
        guard ns.length > 0, let layoutManager, let textContainer else { return 0 }
        let origin = textContainerOrigin
        let inContainer = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        if inContainer.y <= 0 { return 0 }
        if inContainer.y >= layoutManager.usedRect(for: textContainer).maxY { return ns.length }
        let glyph = layoutManager.glyphIndex(for: inContainer, in: textContainer)
        let line = ns.lineRange(for: NSRange(location: layoutManager.characterIndexForGlyph(at: glyph), length: 0))
        let rect = layoutManager.boundingRect(forGlyphRange: layoutManager.glyphRange(forCharacterRange: line, actualCharacterRange: nil), in: textContainer)
        return inContainer.y < rect.midY ? line.location : NSMaxRange(line)
    }

    private func dropLineY(for index: Int) -> CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        let ns = string as NSString
        let y: CGFloat
        if index < ns.length {
            y = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: index), effectiveRange: nil).minY
        } else if layoutManager.extraLineFragmentRect.height > 0 {
            y = layoutManager.extraLineFragmentRect.minY
        } else {
            y = layoutManager.usedRect(for: textContainer).maxY
        }
        return y + textContainerOrigin.y
    }

    func cardDragChanged(_ id: UUID, at inCard: CGPoint) {
        guard isEditable, let point = pointer(inCard, of: id), let textContainer else { return }
        draggedCard = id
        cards[id]?.alphaValue = 0.4
        let line = dropLine ?? {
            let view = NSView()
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            view.layer?.cornerRadius = 1.5
            addSubview(view)
            dropLine = view
            return view
        }()
        let x = textContainerOrigin.x + textContainer.lineFragmentPadding
        line.frame = NSRect(x: x, y: dropLineY(for: lineStart(forDropAt: point)) - 2, width: textContainer.size.width - 2 * textContainer.lineFragmentPadding, height: 3)
        // Near the top or bottom edge, the note scrolls so the card can go further.
        let visible = visibleRect
        if point.y < visible.minY + 30 {
            scroll(NSPoint(x: visible.minX, y: max(0, visible.minY - 18)))
        } else if point.y > visible.maxY - 30 {
            scroll(NSPoint(x: visible.minX, y: min(max(0, bounds.height - visible.height), visible.minY + 18)))
        }
    }

    func cardDragEnded(_ id: UUID, at inCard: CGPoint) {
        let target = draggedCard == id ? pointer(inCard, of: id).map(lineStart(forDropAt:)) : nil
        draggedCard = nil
        dropLine?.removeFromSuperview()
        dropLine = nil
        cards[id]?.alphaValue = 1
        if let target { moveCard(id, toLineStartAt: target) }
    }

    /// Moves a card in front of the line that starts at `target` (or to the end of the text), as one change that Undo reverses.
    func moveCard(_ id: UUID, toLineStartAt target: Int) {
        guard isEditable, let storage = textStorage,
              let found = referenceAttachments().first(where: { $0.attachment.referenceID == id }) else { return }
        let ns = string as NSString
        let target = min(max(0, target), ns.length)
        // What leaves: the card's whole line when it has the line to itself.
        let line = ns.lineRange(for: found.range)
        let alone = ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines) == "\u{FFFC}"
        let source = alone ? line : found.range
        guard target < source.location || target > NSMaxRange(source) else { return }

        let newline = NSAttributedString(string: "\n", attributes: NoteTextStyle.base)
        let card = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: found.range))
        let replacement = NSMutableAttributedString()
        let union: NSRange
        let cardAt: Int
        if target < source.location {
            union = NSRange(location: target, length: NSMaxRange(source) - target)
            let between = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: NSRange(location: target, length: source.location - target)))
            // The card was the last line and had no line break after it: the text that follows it now should not gain one.
            if alone, !ns.substring(with: source).hasSuffix("\n"), between.string.hasSuffix("\n") {
                between.deleteCharacters(in: NSRange(location: between.length - 1, length: 1))
                replacement.append(card)
                replacement.append(newline)
                replacement.append(between)
            } else {
                replacement.append(card)
                replacement.append(newline)
                replacement.append(between)
            }
            cardAt = target
        } else {
            union = NSRange(location: source.location, length: target - source.location)
            let between = storage.attributedSubstring(from: NSRange(location: NSMaxRange(source), length: target - NSMaxRange(source)))
            replacement.append(between)
            if between.length > 0, !between.string.hasSuffix("\n") { replacement.append(newline) }
            cardAt = union.location + replacement.length
            replacement.append(card)
            if target < ns.length { replacement.append(newline) }
        }
        edit(union, with: replacement, selectAfter: false)
        let after = min(cardAt + 1, (string as NSString).length)
        setSelectedRange(NSRange(location: after, length: 0))
        scrollRangeToVisible(NSRange(location: cardAt, length: 1))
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
                let hooks = CardHooks(
                    remove: { [weak self] in self?.removeCard(id) },
                    dragChanged: { [weak self] in self?.cardDragChanged(id, at: $0) },
                    dragEnded: { [weak self] in self?.cardDragEnded(id, at: $0) },
                    forgetUndo: { [weak self] in self?.cards[id]?.forgetUndo() }
                )
                let host = NSHostingController(rootView: makeCard(id, hooks))
                host.sizingOptions = []
                cards[id] = CardContainer(host: host)
            }
            guard let card = cards[id], let cell = attachment.attachmentCell as? ReferenceAttachmentCell else { continue }
            let wanted = ceil(card.host.sizeThatFits(in: CGSize(width: width, height: 100_000)).height) + 8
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
            guard placed.insert(id).inserted, let card = cards[id],
                  let cell = attachment.attachmentCell as? ReferenceAttachmentCell else { continue }
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let block = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            let frame = NSRect(x: origin.x + block.minX, y: origin.y + block.minY + 4, width: width, height: cell.height - 8)
            if card.frame != frame { card.frame = frame }
            if card.superview !== self { addSubview(card) }
        }
        for (id, card) in cards where !live.contains(id) {
            card.removeFromSuperview()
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
        guard range.length > 0 else { return super.writeSelection(to: pboard, types: types) }
        // MyNotes reads its own copy back exactly, cards and all. Apps that take plain text get the Markdown,
        // with each card as a line of text; apps that take formatting (Word, Mail, Pages) get it formatted,
        // tables as tables, as the Formatted view shows it.
        let marked = hasCards(in: range) ? markedString(in: range) : (string as NSString).substring(with: range)
        let plain = ReferenceMarks.replacing(in: marked) { self.describeReference?($0) }
        let rich = PastedText.richCopy(ofMarkdown: plain)
        var kinds: [NSPasteboard.PasteboardType] = [Self.markedTextType, .string]
        if rich != nil { kinds += [.html, .rtf] }
        pboard.declareTypes(kinds, owner: nil)
        pboard.setString(marked, forType: Self.markedTextType)
        pboard.setString(plain, forType: .string)
        if let rich {
            pboard.setString(rich.html, forType: .html)
            if let rtf = rich.rtf { pboard.setData(rtf, forType: .rtf) }
        }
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
        if isEditable, let markdown = formattedPaste(from: pasteSource) {
            insertBlock(markdown)
            return
        }
        if takeIncoming(from: pasteSource) { return }
        if pasteSource != NSPasteboard.general {
            readSelection(from: pasteSource)
            return
        }
        super.paste(sender)
    }

    /// What other apps copied, as Markdown: formatting and tables from rich text or HTML, and tables from
    /// Markdown or tab-separated text. Nil for plain text, which pastes as it always has.
    /// (Edit → Paste and Match Style pastes the plain words.)
    func formattedPaste(from pasteboard: NSPasteboard) -> String? {
        let width = tableWidthInCharacters
        if let html = pasteboard.data(forType: .html), let markdown = PastedText.markdown(html: html, maxWidth: width) {
            return markdown
        }
        if let rtf = pasteboard.data(forType: .rtf), let markdown = PastedText.markdown(rtf: rtf, maxWidth: width) {
            return markdown
        }
        if pasteboard.availableType(from: [.html, .rtf]) == nil, let plain = pasteboard.string(forType: .string),
           let markdown = PastedText.markdown(plain: plain, maxWidth: width) {
            return markdown
        }
        return nil
    }

    /// How many letters of a table fit across the note, so a pasted table is lined up only when it fits.
    var tableWidthInCharacters: Int {
        let advance = ("0" as NSString).size(withAttributes: [.font: NoteTextStyle.tableFont]).width
        let width = (textContainer?.size.width ?? 600) - 2 * (textContainer?.lineFragmentPadding ?? 5)
        return max(20, Int(width / max(advance, 1)))
    }

    /// Puts Markdown in at the cursor. A table or heading gets its own lines, so it reads as one.
    func insertBlock(_ markdown: String) {
        let ns = string as NSString
        let range = selectedRange()
        let lineStart = ns.lineRange(for: NSRange(location: range.location, length: 0)).location
        let before = ns.substring(with: NSRange(location: lineStart, length: range.location - lineStart))
        let startsBlock = markdown.hasPrefix("|") || markdown.hasPrefix("#")
        var text = markdown
        if startsBlock, !before.trimmingCharacters(in: .whitespaces).isEmpty {
            text = "\n\n" + text
        } else if startsBlock, lineStart > 0 {
            let previous = ns.lineRange(for: NSRange(location: lineStart - 1, length: 0))
            if !ns.substring(with: previous).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = "\n" + text }
        }
        let end = NSMaxRange(range)
        let rest = end < ns.length ? ns.substring(with: ns.lineRange(for: NSRange(location: end, length: 0))) : ""
        if markdown.contains("\n|") || markdown.hasPrefix("|"), markdown.components(separatedBy: "\n").last?.hasPrefix("|") == true,
           !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text += "\n\n"
        }
        insertText(text, replacementRange: range)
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

    // MARK: Tasks

    /// The "[ ]" or "[x]" of the task on the line that holds `index`, if that line is a task.
    func taskBox(onLineAt index: Int) -> NSRange? {
        let ns = string as NSString
        guard index >= 0, index <= ns.length else { return nil }
        let line = ns.lineRange(for: NSRange(location: index, length: 0))
        let text = ns.substring(with: line).trimmingCharacters(in: .newlines)
        guard let match = Tasks.pattern.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else { return nil }
        return NSRange(location: line.location + match.range(at: 1).location - 1, length: 3)
    }

    /// The task box under a point of the view, if there is one there.
    private func taskBox(at point: NSPoint) -> NSRange? {
        guard let layout = layoutManager, let container = textContainer, !string.isEmpty else { return nil }
        let inContainer = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layout.glyphIndex(for: inContainer, in: container)
        let index = layout.characterIndexForGlyph(at: glyph)
        guard let box = taskBox(onLineAt: index) else { return nil }
        let glyphs = layout.glyphRange(forCharacterRange: box, actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            .insetBy(dx: -4, dy: -3)
        return rect.contains(point) ? box : nil
    }

    /// Ticks the tasks on the lines of `range`, or unticks them when they are all ticked already.
    /// Returns false when none of those lines is a task.
    @discardableResult
    func toggleTasks(in range: NSRange) -> Bool {
        let ns = string as NSString
        var boxes: [NSRange] = []
        var location = ns.lineRange(for: NSRange(location: range.location, length: 0)).location
        let end = NSMaxRange(range)
        repeat {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            if let box = taskBox(onLineAt: line.location) { boxes.append(box) }
            location = NSMaxRange(line)
        } while location < end && location < ns.length
        guard !boxes.isEmpty else { return false }
        let allDone = boxes.allSatisfy { ns.substring(with: $0).lowercased() == "[x]" }
        let mark = allDone ? " " : "x"
        let selection = selectedRange()
        for box in boxes.reversed() {
            let inside = NSRange(location: box.location + 1, length: 1)
            if ns.substring(with: inside).lowercased() == mark { continue }
            replace(inside, with: mark, select: selection)
        }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        // A click on a task's box ticks it; anywhere else in the line edits as usual.
        if isEditable, event.clickCount == 1, event.modifierFlags.intersection([.shift, .command, .option]).isEmpty,
           let box = taskBox(at: convert(event.locationInWindow, from: nil)) {
            window?.makeFirstResponder(self)
            toggleTasks(in: NSRange(location: box.location, length: 0))
            return
        }
        super.mouseDown(with: event)
    }

    // MARK: Tables

    /// Where the cursor is in a table: the table's lines, which row (-1 the header, 0 the first row under
    /// it) and which column.
    struct TableSpot {
        var lines: Range<Int>
        var lineStarts: [Int]
        var table: MarkdownTable
        var row: Int
        var column: Int
        /// The characters of the whole table, from its first letter to its last.
        var range: NSRange
    }

    func tableSpot(at index: Int) -> TableSpot? {
        let ns = string as NSString
        let lines = string.components(separatedBy: "\n")
        var starts: [Int] = []
        var at = 0
        for line in lines {
            starts.append(at)
            at += (line as NSString).length + 1
        }
        guard let lineIndex = starts.lastIndex(where: { $0 <= index }),
              let block = MarkdownTable.block(containing: lineIndex, in: lines),
              let table = MarkdownTable.parse(Array(lines[block])) else { return nil }
        let offset = index - starts[lineIndex]
        let cells = MarkdownTable.cellRanges(inLine: lines[lineIndex])
        let column = cells.lastIndex { $0.location <= offset } ?? 0
        let last = block.upperBound - 1
        let range = NSRange(location: starts[block.lowerBound], length: starts[last] + (lines[last] as NSString).length - starts[block.lowerBound])
        guard NSMaxRange(range) <= ns.length else { return nil }
        let row = lineIndex - block.lowerBound
        return TableSpot(lines: block, lineStarts: starts, table: table, row: row == 0 ? -1 : max(0, row - 2),
                         column: min(column, table.columnCount - 1), range: range)
    }

    /// Writes the table back laid out neatly, with the cursor on a cell's words (all of them selected, so
    /// typing replaces them). Tables holding cards are left as they are.
    private func writeTable(_ table: MarkdownTable, over spot: TableSpot, selectRow row: Int, column: Int) {
        let ns = string as NSString
        guard !ns.substring(with: spot.range).contains("\u{FFFC}") else { NSSound.beep(); return }
        let text = table.markdown(maxWidth: tableWidthInCharacters)
        let lines = text.components(separatedBy: "\n")
        let lineIndex = row < 0 ? 0 : min(row + 2, lines.count - 1)
        var lineStart = spot.range.location
        for line in lines.prefix(lineIndex) { lineStart += (line as NSString).length + 1 }
        let cells = MarkdownTable.cellRanges(inLine: lines[lineIndex])
        let cell = cells[min(max(column, 0), cells.count - 1)]
        let words = (lines[lineIndex] as NSString).substring(with: cell)
        let leading = words.prefix { $0 == " " }.count
        let trimmed = words.trimmingCharacters(in: .whitespaces)
        let select = NSRange(location: lineStart + cell.location + min(leading, max(cell.length, 0)), length: (trimmed as NSString).length)
        if ns.substring(with: spot.range) == text {
            setSelectedRange(select)
        } else {
            replace(spot.range, with: text, select: select)
        }
        scrollRangeToVisible(select)
    }

    /// The table being typed in, lined up again once the cursor leaves it.
    private var editedTable: NSRange?
    private var tidyingTable = false

    override func didChangeText() {
        super.didChangeText()
        if !tidyingTable, let spot = tableSpot(at: selectedRange().location) { editedTable = spot.range }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard !stillSelecting, !tidyingTable, let edited = editedTable else { return }
        let caret = selectedRange().location
        if let here = tableSpot(at: caret), here.range.location == edited.location { return }   // still in it
        editedTable = nil
        guard edited.location <= (string as NSString).length, let old = tableSpot(at: edited.location),
              old.range.location == edited.location else { return }
        let ns = string as NSString
        let current = ns.substring(with: old.range)
        let text = old.table.markdown(maxWidth: tableWidthInCharacters)
        guard text != current, !current.contains("\u{FFFC}") else { return }
        tidyingTable = true
        defer { tidyingTable = false }
        let selection = selectedRange()
        let change = (text as NSString).length - old.range.length
        let keep = selection.location >= NSMaxRange(old.range)
            ? NSRange(location: selection.location + change, length: selection.length) : selection
        replace(old.range, with: text, select: keep)
    }

    /// Tab goes to the next cell (a new row after the last one); ⇧Tab to the one before.
    private func moveInTable(forward: Bool) -> Bool {
        guard let spot = tableSpot(at: selectedRange().location) else { return false }
        var table = spot.table
        var row = spot.row, column = spot.column + (forward ? 1 : -1)
        if column >= table.columnCount {
            column = 0
            row += 1
            if row >= table.rows.count { table.insertRow(after: table.rows.count - 1) }
        } else if column < 0 {
            if row < 0 { column = 0 } else { column = table.columnCount - 1; row -= 1 }
        }
        writeTable(table, over: spot, selectRow: row, column: column)
        return true
    }

    override func insertTab(_ sender: Any?) {
        if isEditable, moveInTable(forward: true) { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        if isEditable, moveInTable(forward: false) { return }
        super.insertBacktab(sender)
    }

    /// Return in a table starts a new row under the cursor's; Return on an empty last row leaves the table.
    private func newlineInTable() -> Bool {
        guard selectedRange().length == 0, let spot = tableSpot(at: selectedRange().location) else { return false }
        var table = spot.table
        if spot.row == table.rows.count - 1, spot.row >= 0, table.rows[spot.row].allSatisfy(\.isEmpty) {
            table.removeRow(spot.row)
            let text = table.markdown(maxWidth: tableWidthInCharacters)
            let after = NSRange(location: spot.range.location + (text as NSString).length + 2, length: 0)
            replace(spot.range, with: text + "\n\n", select: after)
            // An empty line was already there: don't leave two.
            let ns = string as NSString
            if NSMaxRange(after) < ns.length, ns.character(at: after.location) == 10 {
                replace(NSRange(location: after.location, length: 1), with: "", select: after)
            }
            return true
        }
        table.insertRow(after: spot.row)
        writeTable(table, over: spot, selectRow: spot.row + 1, column: 0)
        return true
    }

    /// A new table with three columns and two rows, the first heading selected to type over.
    func insertNewTable() {
        let table = MarkdownTable(header: ["Column 1", "Column 2", "Column 3"], rows: [["", "", ""], ["", "", ""]])
        let start = selectedRange().location
        insertBlock(table.markdown())
        let ns = string as NSString
        let found = ns.range(of: "Column 1", options: [], range: NSRange(location: start, length: ns.length - start))
        if found.location != NSNotFound { setSelectedRange(found) }
    }

    /// The Table submenu for the table under the cursor: rows, columns, tidy.
    func tableItem(at index: Int) -> NSMenuItem? {
        guard tableSpot(at: index) != nil else { return nil }
        let sub = NSMenu(title: "Table")
        let actions: [(String, TableEdit)] = [
            ("Add Row Above", .rowAbove), ("Add Row Below", .rowBelow),
            ("Add Column Left", .columnLeft), ("Add Column Right", .columnRight),
            ("Delete Row", .deleteRow), ("Delete Column", .deleteColumn),
            ("Tidy Table", .tidy),
        ]
        for (i, (title, edit)) in actions.enumerated() {
            if i == 2 || i == 4 || i == 6 { sub.addItem(.separator()) }
            let item = NSMenuItem(title: title, action: #selector(editTableFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = TableEditChoice(index: index, edit: edit)
            sub.addItem(item)
        }
        let item = NSMenuItem(title: "Table", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "tablecells", accessibilityDescription: nil)
        item.submenu = sub
        return item
    }

    enum TableEdit { case rowAbove, rowBelow, columnLeft, columnRight, deleteRow, deleteColumn, tidy }

    final class TableEditChoice: NSObject {
        let index: Int
        let edit: TableEdit
        init(index: Int, edit: TableEdit) {
            self.index = index
            self.edit = edit
        }
    }

    @objc func editTableFromMenu(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? TableEditChoice else { return }
        editTable(choice.edit, at: choice.index)
    }

    func editTable(_ edit: TableEdit, at index: Int) {
        guard let spot = tableSpot(at: index) else { return }
        var table = spot.table
        var row = spot.row, column = spot.column
        switch edit {
        case .rowAbove:
            table.insertRow(after: max(row, 0) - 1)
            row = max(row, 0)
        case .rowBelow:
            table.insertRow(after: row)
            row += 1
        case .columnLeft:
            table.insertColumn(after: column - 1)
        case .columnRight:
            table.insertColumn(after: column)
            column += 1
        case .deleteRow:
            if row < 0 { NSSound.beep(); return }
            table.removeRow(row)
            row = min(row, table.rows.count - 1)
        case .deleteColumn:
            if table.columnCount == 1 { NSSound.beep(); return }
            table.removeColumn(column)
            column = min(column, table.columnCount - 1)
        case .tidy:
            break
        }
        writeTable(table, over: spot, selectRow: row, column: column)
        undoManager?.setActionName("Table")
    }

    // MARK: Due dates

    /// Right-click on a task: a Due Date menu to give it a date, change it or take it away.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard isEditable, let layout = layoutManager, let container = textContainer else { return menu }
        let point = convert(event.locationInWindow, from: nil)
        let inContainer = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let index = layout.characterIndexForGlyph(at: layout.glyphIndex(for: inContainer, in: container))
        let extra = [dueDateItem(forLineAt: index), tableItem(at: index)].compactMap { $0 }
        guard !extra.isEmpty else { return menu }
        for (i, item) in extra.enumerated() { menu.insertItem(item, at: i) }
        menu.insertItem(.separator(), at: extra.count)
        return menu
    }

    /// The Due Date submenu for the task on the line holding `index`. Nil when that line is not a task.
    func dueDateItem(forLineAt index: Int) -> NSMenuItem? {
        let ns = string as NSString
        guard index >= 0, index <= ns.length else { return nil }
        let line = ns.lineRange(for: NSRange(location: min(index, ns.length), length: 0))
        guard Tasks.isTask(ns.substring(with: line)) else { return nil }
        let sub = NSMenu(title: "Due Date")
        for choice in Tasks.quickDates() {
            let item = NSMenuItem(title: "\(choice.label) — \(choice.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))",
                                  action: #selector(setDueFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = DueChoice(line: line.location, date: choice.date)
            sub.addItem(item)
        }
        sub.addItem(.separator())
        let pick = NSMenuItem(title: "Pick a Date…", action: #selector(pickDueDate(_:)), keyEquivalent: "")
        pick.target = self
        pick.representedObject = DueChoice(line: line.location, date: nil)
        sub.addItem(pick)
        if Tasks.dueRange(inLine: ns.substring(with: line)) != nil {
            let remove = NSMenuItem(title: "Remove Date", action: #selector(setDueFromMenu(_:)), keyEquivalent: "")
            remove.target = self
            remove.representedObject = DueChoice(line: line.location, date: nil)
            sub.addItem(remove)
        }
        let item = NSMenuItem(title: "Due Date", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "calendar", accessibilityDescription: nil)
        item.submenu = sub
        return item
    }

    final class DueChoice: NSObject {
        let line: Int
        let date: Date?
        init(line: Int, date: Date?) {
            self.line = line
            self.date = date
        }
    }

    @objc func setDueFromMenu(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? DueChoice else { return }
        setDue(choice.date, onLineAt: choice.line)
    }

    /// Gives the task on the line holding `index` a date, or takes its date away. It can be undone.
    func setDue(_ date: Date?, onLineAt index: Int) {
        let ns = string as NSString
        guard index <= ns.length else { return }
        let whole = ns.lineRange(for: NSRange(location: index, length: 0))
        var line = whole
        while line.length > 0, [10, 13].contains(ns.character(at: NSMaxRange(line) - 1)) { line.length -= 1 }
        guard let edit = Tasks.dueEdit(date, onLine: ns.substring(with: line)) else { return }
        // Only the date changes, so cards on the line keep their pictures.
        let range = NSRange(location: line.location + edit.range.location, length: edit.range.length)
        let change = (edit.replacement as NSString).length - range.length
        let caret = selectedRange()
        let keep = caret.location >= NSMaxRange(range)
            ? NSRange(location: caret.location + change, length: caret.length)
            : caret.location > range.location ? NSRange(location: range.location, length: 0) : caret
        replace(range, with: edit.replacement, select: keep)
        undoManager?.setActionName(date == nil ? "Remove Date" : "Set Date")
    }

    private var datePopover: NSPopover?

    @objc func pickDueDate(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? DueChoice, let layout = layoutManager, let container = textContainer else { return }
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: min(choice.line, ns.length), length: 0))
        let lineText = ns.substring(with: line)
        var start = Date()
        if let due = Tasks.dueRange(inLine: lineText) {
            let token = (lineText as NSString).substring(with: due).trimmingCharacters(in: .whitespaces).dropFirst(4)
            start = DateQuery.parse(String(token))?.lowerBound ?? start
        }
        let picker = NSDatePicker()
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.dateValue = start
        let popover = NSPopover()
        popover.behavior = .transient
        let host = DatePickerController(picker: picker) { [weak self, weak popover] date in
            if let date { self?.setDue(date, onLineAt: choice.line) }
            popover?.close()
        }
        popover.contentViewController = host
        let glyphs = layout.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        datePopover = popover
        popover.show(relativeTo: NSRect(x: rect.minX, y: rect.minY, width: min(rect.width, 200), height: rect.height), of: self, preferredEdge: .maxY)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⇧⌘U ticks or unticks the tasks on the selected lines, as in Apple Notes.
        if isEditable, window?.firstResponder === self,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "u" {
            if !toggleTasks(in: selectedRange()) { NSSound.beep() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private static let listStart = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+]|\d+\.)( \[[ xX]\])? "#)

    /// Return in a list carries the list on: a new task, bullet or number. Return on an empty item ends the list.
    override func insertNewline(_ sender: Any?) {
        let caret = selectedRange()
        guard isEditable, !hasMarkedText(), caret.length == 0 else { return super.insertNewline(sender) }
        if newlineInTable() { return }
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: caret.location, length: 0))
        let before = ns.substring(with: NSRange(location: line.location, length: caret.location - line.location))
        guard let match = Self.listStart.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) else {
            return super.insertNewline(sender)
        }
        let lineText = ns.substring(with: line).trimmingCharacters(in: .newlines)
        let prefixLength = match.range.length
        let rest = (lineText as NSString).substring(from: min(prefixLength, (lineText as NSString).length))
        if rest.trimmingCharacters(in: .whitespaces).isEmpty {
            // Nothing written after the mark: take the mark away and stop the list.
            replace(NSRange(location: line.location, length: prefixLength), with: "", select: NSRange(location: line.location, length: 0))
            return
        }
        let b = before as NSString
        let indent = b.substring(with: match.range(at: 1))
        var mark = b.substring(with: match.range(at: 2))
        if let number = Int(mark.dropLast()) { mark = "\(number + 1)." }
        let box = match.range(at: 3).location != NSNotFound ? " [ ]" : ""
        insertText("\n" + indent + mark + box + " ", replacementRange: caret)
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
        case .table: insertNewTable()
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

/// A calendar with Cancel and Set Date, shown in a popover from a task.
final class DatePickerController: NSViewController {
    private let picker: NSDatePicker
    private let done: (Date?) -> Void

    init(picker: NSDatePicker, done: @escaping (Date?) -> Void) {
        self.picker = picker
        self.done = done
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        let set = NSButton(title: "Set Date", target: self, action: #selector(set(_:)))
        set.keyEquivalent = "\r"
        let buttons = NSStackView(views: [cancel, set])
        let stack = NSStackView(views: [picker, buttons])
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view = stack
    }

    @objc private func cancel(_ sender: Any?) { done(nil) }
    @objc private func set(_ sender: Any?) { done(picker.dateValue) }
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
    static let tableFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    private static let tableHeaderFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold)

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
    private static let taskBox = regex(#"^[ \t]*(?:[-*+]|\d+\.) (\[[ xX]\]) "#, .anchorsMatchLines)
    private static let openTaskLine = regex(#"^[ \t]*(?:[-*+]|\d+\.) \[ \] .*due:.*$"#, [.anchorsMatchLines, .caseInsensitive])
    private static let boxFont = NSFont.monospacedSystemFont(ofSize: 14, weight: .semibold)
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
            // The box of a task can be clicked: it shows the hand and stands out a little.
            taskBox?.enumerateMatches(in: text, range: full) { match, _, _ in
                guard let match else { return }
                storage.addAttributes([.font: boxFont, .cursor: NSCursor.pointingHand], range: match.range(at: 1))
            }
            doneTask?.enumerateMatches(in: text, range: full) { match, _, _ in
                guard let match else { return }
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: match.range)
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: match.range)
            }
            // A task's date stands out: red once it has passed, orange on the day.
            openTaskLine?.enumerateMatches(in: text, range: full) { match, _, _ in
                guard let match else { return }
                let line = ns.substring(with: match.range)
                guard let due = Tasks.dueRange(inLine: line) else { return }
                let range = NSRange(location: match.range.location + due.location, length: due.length)
                let word = (line as NSString).substring(with: due).trimmingCharacters(in: .whitespaces)
                let today = Calendar.current.startOfDay(for: Date())
                let day = DateQuery.parse(String(word.dropFirst(4)))?.lowerBound ?? today
                let color: NSColor = day < today ? .systemRed : Calendar.current.isDate(day, inSameDayAs: today) ? .systemOrange : .secondaryLabelColor
                storage.addAttribute(.foregroundColor, value: color, range: range)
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
            // Tables are drawn in a fixed-width font so their columns line up, the header in bold and the
            // pipes and the line under the header faint.
            let lines = text.components(separatedBy: "\n")
            var starts: [Int] = []
            var at = 0
            for line in lines {
                starts.append(at)
                at += (line as NSString).length + 1
            }
            for block in MarkdownTable.blocks(in: lines) {
                for index in block {
                    let range = NSRange(location: starts[index], length: (lines[index] as NSString).length)
                    let isHeader = index == block.lowerBound, isRule = index == block.lowerBound + 1
                    storage.addAttribute(.font, value: isHeader ? tableHeaderFont : tableFont, range: range)
                    if isRule {
                        storage.addAttribute(.foregroundColor, value: faint, range: range)
                        continue
                    }
                    let cells = MarkdownTable.cellRanges(inLine: lines[index])
                    var pipe = 0
                    for cell in cells {
                        if cell.location > pipe {
                            storage.addAttribute(.foregroundColor, value: faint, range: NSRange(location: range.location + pipe, length: cell.location - pipe))
                        }
                        pipe = NSMaxRange(cell)
                    }
                    if pipe < range.length {
                        storage.addAttribute(.foregroundColor, value: faint, range: NSRange(location: range.location + pipe, length: range.length - pipe))
                    }
                }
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
