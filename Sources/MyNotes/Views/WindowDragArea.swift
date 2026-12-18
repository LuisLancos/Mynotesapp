import AppKit
import SwiftUI

/// Put behind a bar of the panel: pressing on its empty parts and dragging moves the panel.
/// Buttons and fields in the bar keep their clicks.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class DragView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            // macOS moves the window itself, smoothly, as it does for any title bar.
            window?.performDrag(with: event)
        }
    }
}

extension View {
    /// Lets the panel be dragged by the empty parts of this bar.
    func windowDragArea() -> some View {
        background(WindowDragArea())
    }
}
