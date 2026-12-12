import AppKit
import MyNotesCore
import SwiftUI

/// Source view for the file reader: monospaced text, line numbers, syntax colours and the system find bar.
struct CodeEditorView: NSViewRepresentable {
    @Binding var text: String
    var language: LanguageDefinition?
    var isEditable: Bool
    var wrapLines: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> CodeEditorContainer {
        let container = CodeEditorContainer()
        // The keyboard goes straight into the file, ready to type or to find with ⌘F.
        DispatchQueue.main.async { [weak container] in
            guard let container, let window = container.window, !(window.firstResponder is NSTextView) else { return }
            window.makeFirstResponder(container.textView)
        }
        container.textView.delegate = context.coordinator
        container.textView.string = text
        container.textView.isEditable = isEditable
        container.setWrapping(wrapLines)
        container.language = language
        container.textChanged()
        context.coordinator.container = container
        return container
    }

    func updateNSView(_ container: CodeEditorContainer, context: Context) {
        context.coordinator.parent = self
        if container.textView.string != text {
            container.textView.string = text
            container.textChanged()
        }
        if container.textView.isEditable != isEditable { container.textView.isEditable = isEditable }
        container.setWrapping(wrapLines)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeEditorView
        weak var container: CodeEditorContainer?

        init(_ parent: CodeEditorView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let container else { return }
            parent.text = container.textView.string
            container.textChanged(debounced: true)
        }
    }
}

final class CodeEditorContainer: NSView {
    let scrollView = NSScrollView()
    let textView: NSTextView
    private let gutter: GutterView
    var language: LanguageDefinition?
    private var wrapping: Bool?
    private var highlightWork: DispatchWorkItem?

    static let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    /// Above this size the text is shown without colours, to keep scrolling smooth.
    static let highlightLimit = 1_500_000

    init() {
        // TextKit 1, so the gutter can ask where each line sits.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let textContainer = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        layout.addTextContainer(textContainer)
        textView = NSTextView(frame: .zero, textContainer: textContainer)
        gutter = GutterView(textView: textView)
        super.init(frame: .zero)

        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = Self.font
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.contentView.postsBoundsChangedNotifications = true
        textView.postsFrameChangedNotifications = true

        gutter.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(gutter)
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            gutter.leadingAnchor.constraint(equalTo: leadingAnchor),
            gutter.topAnchor.constraint(equalTo: topAnchor),
            gutter.bottomAnchor.constraint(equalTo: bottomAnchor),
            gutter.widthAnchor.constraint(equalToConstant: 48),
            scrollView.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(redrawGutter), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(redrawGutter), name: NSView.frameDidChangeNotification, object: textView)
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    @objc private func redrawGutter() {
        gutter.needsDisplay = true
    }

    func setWrapping(_ wrap: Bool) {
        guard wrapping != wrap, let container = textView.textContainer else { return }
        wrapping = wrap
        if wrap {
            container.widthTracksTextView = true
            container.size = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.frame.size.width = scrollView.contentSize.width
            scrollView.hasHorizontalScroller = false
        } else {
            container.widthTracksTextView = false
            container.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
            scrollView.hasHorizontalScroller = true
        }
        textView.layoutManager?.ensureLayout(for: container)
        gutter.needsDisplay = true
    }

    /// Call after the text changes. Colours are refreshed at once, or shortly after the last keystroke.
    func textChanged(debounced: Bool = false) {
        gutter.invalidateLines()
        highlightWork?.cancel()
        if debounced {
            let work = DispatchWorkItem { [weak self] in self?.highlight() }
            highlightWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        } else {
            highlight()
        }
    }

    private func highlight() {
        guard let storage = textView.textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes([.font: Self.font, .foregroundColor: NSColor.labelColor], range: full)
        if let language, storage.length <= Self.highlightLimit {
            let bold = NSFont.monospacedSystemFont(ofSize: Self.font.pointSize, weight: .bold)
            for token in SyntaxHighlighter.tokens(in: storage.string, language: language) {
                guard NSMaxRange(token.range) <= storage.length else { continue }
                switch token.kind {
                case .comment:
                    storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: token.range)
                case .string:
                    storage.addAttribute(.foregroundColor, value: NSColor.systemRed, range: token.range)
                case .keyword:
                    storage.addAttribute(.foregroundColor, value: NSColor.systemPurple, range: token.range)
                case .number:
                    storage.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: token.range)
                case .type:
                    storage.addAttribute(.foregroundColor, value: NSColor.systemTeal, range: token.range)
                case .heading:
                    storage.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: token.range)
                    storage.addAttribute(.font, value: bold, range: token.range)
                case .link:
                    storage.addAttribute(.foregroundColor, value: NSColor.linkColor, range: token.range)
                case .emphasis:
                    storage.addAttribute(.font, value: bold, range: token.range)
                }
            }
        }
        storage.endEditing()
        textView.typingAttributes = [.font: Self.font, .foregroundColor: NSColor.labelColor]
    }
}

/// The strip of line numbers beside the text.
final class GutterView: NSView {
    private weak var textView: NSTextView?
    /// Where each line starts, counted in UTF-16 units. Rebuilt when the text changes.
    private var lineStarts: [Int]?

    init(textView: NSTextView) {
        self.textView = textView
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override var isFlipped: Bool { true }

    func invalidateLines() {
        lineStarts = nil
        needsDisplay = true
    }

    private func starts(for text: NSString) -> [Int] {
        if let lineStarts { return lineStarts }
        var result = [0]
        var index = 0
        let length = text.length
        while index < length {
            let range = text.lineRange(for: NSRange(location: index, length: 0))
            index = NSMaxRange(range)
            if index < length || (length > 0 && text.character(at: length - 1) == 10) {
                result.append(index)
            }
            if range.length == 0 { break }
        }
        lineStarts = result
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()

        guard let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let text = textView.string as NSString
        let starts = starts(for: text)
        let visible = textView.visibleRect
        let inset = textView.textContainerInset.height
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]

        func drawNumber(_ number: Int, lineRect: NSRect) {
            let label = "\(number)" as NSString
            let size = label.size(withAttributes: attributes)
            let y = lineRect.minY + inset - visible.minY + (lineRect.height - size.height) / 2
            label.draw(at: NSPoint(x: bounds.maxX - 8 - size.width, y: y), withAttributes: attributes)
        }

        if text.length > 0 {
            let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
            let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            // Find the first line that reaches into the visible area.
            var low = 0, high = starts.count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if starts[mid] <= characters.location { low = mid } else { high = mid - 1 }
            }
            var line = low
            while line < starts.count, starts[line] <= NSMaxRange(characters), starts[line] < text.length {
                let glyph = layout.glyphIndexForCharacter(at: starts[line])
                drawNumber(line + 1, lineRect: layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil))
                line += 1
            }
        }
        // The empty last line after a final line break, or the single line of an empty file.
        let extra = layout.extraLineFragmentRect
        if extra.height > 0 {
            drawNumber(starts.count, lineRect: extra)
        }
    }
}
