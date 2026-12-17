import AppKit
import SwiftUI

/// An invisible layer over a row, its grip or the sidebar's edge that tells a click from a drag.
///
/// It is an AppKit view on purpose. The window can be dragged by its background, and a view only
/// keeps a press for itself by saying so through `mouseDownCanMoveWindow`: this one does, so dragging
/// a job or the sidebar's edge moves that and never the window.
struct RowHandle: NSViewRepresentable {
    /// Names the handle, so it can be found again: "row:<job id>", "grip:<job id>" or "divider".
    var name: String
    /// Shows the open hand, for a grip.
    var grabCursor = false
    /// Follows the pointer left and right, not up and down, and shows the resize cursor. For the sidebar's edge.
    var sideways = false
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    /// Called as the pointer moves, with how far it has gone since the press: down, or to the right when `sideways`.
    let onChanged: (CGFloat) -> Void
    /// Called on release after a drag, with the final distance.
    let onEnded: (CGFloat) -> Void

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        update(view)
        return view
    }

    func updateNSView(_ view: HandleView, context: Context) {
        update(view)
    }

    private func update(_ view: HandleView) {
        view.identifier = NSUserInterfaceItemIdentifier(name)
        view.onClick = onClick
        view.onDoubleClick = onDoubleClick
        view.onChanged = onChanged
        view.onEnded = onEnded
        if view.grabCursor != grabCursor || view.sideways != sideways {
            view.grabCursor = grabCursor
            view.sideways = sideways
            view.window?.invalidateCursorRects(for: view)
        }
    }

    final class HandleView: NSView {
        var onClick: (() -> Void)?
        var onDoubleClick: (() -> Void)?
        var onChanged: ((CGFloat) -> Void)?
        var onEnded: ((CGFloat) -> Void)?
        var grabCursor = false
        var sideways = false

        /// How far the pointer must travel before a press counts as a drag.
        private static let slop: CGFloat = 4
        private var pressed: NSPoint?
        private var dragging = false

        override var mouseDownCanMoveWindow: Bool { false }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            if sideways {
                addCursorRect(bounds, cursor: .resizeLeftRight)
            } else if grabCursor {
                addCursorRect(bounds, cursor: .openHand)
            }
        }

        /// How far the pointer is from where it was pressed, along the way this handle moves.
        private func travel(from pressed: NSPoint, to here: NSPoint) -> CGFloat {
            // Window coordinates grow upwards; rows are counted downwards.
            sideways ? here.x - pressed.x : pressed.y - here.y
        }

        override func mouseDown(with event: NSEvent) {
            pressed = event.locationInWindow
            dragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let pressed else { return }
            let here = event.locationInWindow
            if !dragging, abs(here.y - pressed.y) < Self.slop, abs(here.x - pressed.x) < Self.slop { return }
            dragging = true
            onChanged?(travel(from: pressed, to: here))
        }

        override func mouseUp(with event: NSEvent) {
            defer {
                pressed = nil
                dragging = false
            }
            guard let pressed else { return }
            if dragging {
                onEnded?(travel(from: pressed, to: event.locationInWindow))
            } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
                if event.clickCount == 2, let onDoubleClick { onDoubleClick() } else { onClick?() }
            }
        }
    }
}
