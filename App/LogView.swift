import AppKit
import SwiftUI

/// Read-only run output. Appends cheaply while a run is live and can keep the end in view.
struct LogView: NSViewRepresentable {
    let text: String
    /// True while the run is still producing output.
    let isLive: Bool
    @Binding var follow: Bool
    var fontSize: CGFloat = 12

    final class Coordinator: NSObject {
        var shown = ""
        var follow: Binding<Bool>
        var lastFollow = true
        var lastY: CGFloat = 0
        var movingItself = false
        weak var scrollView: NSScrollView?

        init(follow: Binding<Bool>) {
            self.follow = follow
        }

        @MainActor @objc func clipMoved(_ note: Notification) {
            guard let clip = note.object as? NSClipView else { return }
            let y = clip.bounds.origin.y
            defer { lastY = y }
            // Scrolling up by hand means "let me read": stop following.
            if !movingItself, y < lastY - 1, follow.wrappedValue {
                follow.wrappedValue = false
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(follow: $follow) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = NSSize(width: 8, height: 10)
        textView.setAccessibilityLabel("Run output")

        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.clipMoved(_:)),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView
        )
        context.coordinator.scrollView = scroll
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView, let storage = textView.textStorage else { return }
        let coordinator = context.coordinator
        coordinator.follow = $follow
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: NSColor.textColor,
        ]

        var replaced = false
        var grew = false
        if text != coordinator.shown {
            coordinator.movingItself = true
            if !coordinator.shown.isEmpty, text.hasPrefix(coordinator.shown) {
                let start = text.utf8.index(text.utf8.startIndex, offsetBy: coordinator.shown.utf8.count)
                storage.append(NSAttributedString(string: String(text[start...]), attributes: attributes))
                grew = true
            } else {
                storage.setAttributedString(NSAttributedString(string: text, attributes: attributes))
                replaced = true
            }
            coordinator.shown = text
        }

        let followTurnedOn = follow && !coordinator.lastFollow
        coordinator.lastFollow = follow
        if isLive, follow, grew || replaced || followTurnedOn {
            coordinator.movingItself = true
            textView.scrollToEndOfDocument(nil)
        } else if replaced {
            // A different run: start reading from the top.
            textView.scroll(.zero)
        }
        if coordinator.movingItself {
            DispatchQueue.main.async { coordinator.movingItself = false }
        }
    }
}
