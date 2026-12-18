import AppKit
import SwiftUI

/// Put behind a bar of the panel: pressing on its empty parts and dragging moves the panel.
/// Buttons and fields in the bar keep their clicks. The panel itself does the moving (`NotesPanel.sendEvent`).
struct WindowDragArea: NSViewRepresentable {
    var tip: String?

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ view: NSView, context: Context) { view.toolTip = tip }

    final class DragView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }
    }
}

/// The strip along the top of the panel, with a handle in the middle: hold it and drag to move the panel.
struct GrabStrip: View {
    var body: some View {
        // The handle only shows; the press goes through it to the drag area behind.
        WindowDragArea(tip: "Drag to move the panel")
            .frame(maxWidth: .infinity)
            .frame(height: 13)
            .overlay {
                Capsule()
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 38, height: 5)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    /// Lets the panel be dragged by the empty parts of this bar.
    func windowDragArea() -> some View {
        background(WindowDragArea())
    }
}
