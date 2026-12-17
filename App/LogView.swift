import AppKit
import SwiftUI

/// Read-only run output on a dark panel. Appends cheaply while a run is live, can keep the end in
/// view, and shows a block cursor after the last line while output is still arriving.
struct LogView: NSViewRepresentable {
    let text: String
    /// True while the run is still producing output.
    let isLive: Bool
    @Binding var follow: Bool
    var inset = NSSize(width: 11, height: 14)
    var fontSize: CGFloat = 12

    private static let cursor = "\u{2588}"

    @MainActor
    final class Coordinator: NSObject {
        /// The text on screen, not counting the cursor.
        var shown = ""
        var hasCursor = false
        var cursorVisible = true
        var blink: Timer?
        var follow: Binding<Bool>
        var lastFollow = true
        var lastY: CGFloat = 0
        var movingItself = false
        var isLive = false
        let pitch = LinePitch(pitch: 19, font: .monospacedSystemFont(ofSize: 12, weight: .regular))
        weak var textView: NSTextView?

        init(follow: Binding<Bool>) {
            self.follow = follow
        }

        @objc func clipMoved(_ note: Notification) {
            guard let clip = note.object as? NSClipView else { return }
            let y = clip.bounds.origin.y
            defer { lastY = y }
            guard isLive, !movingItself, y < lastY - 1, follow.wrappedValue else { return }
            // The text getting shorter also moves the view up, but leaves it at the end.
            let end = clip.documentView?.frame.height ?? 0
            guard clip.bounds.maxY < end - 4 else { return }
            // Scrolling up by hand means "let me read": stop following.
            follow.wrappedValue = false
        }

        func setBlinking(_ on: Bool) {
            if on, blink == nil {
                blink = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.toggleCursor() }
                }
            } else if !on {
                blink?.invalidate()
                blink = nil
            }
        }

        private func toggleCursor() {
            guard hasCursor, let storage = textView?.textStorage, storage.length > 0 else { return }
            cursorVisible.toggle()
            let color: NSColor = cursorVisible ? Theme.nsColor(0xF5F5F7, 0xF5F5F7) : .clear
            storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: storage.length - 1, length: 1))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(follow: $follow) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        // The panel is dark in both appearances: selection and scroller should match it.
        scroll.appearance = NSAppearance(named: .darkAqua)
        scroll.scrollerKnobStyle = .light
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = inset
        textView.layoutManager?.delegate = context.coordinator.pitch
        textView.setAccessibilityLabel("Run output")

        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.clipMoved(_:)),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView
        )
        context.coordinator.textView = textView
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        coordinator.setBlinking(false)
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView, let storage = textView.textStorage else { return }
        let coordinator = context.coordinator
        coordinator.follow = $follow
        coordinator.isLive = isLive

        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        // `pitch` sets each line's exact height (1.6 times the font size) and where its text sits.
        coordinator.pitch.pitch = fontSize * 1.6
        coordinator.pitch.font = font
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = coordinator.pitch.wholeLine
        paragraph.maximumLineHeight = coordinator.pitch.wholeLine
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: Theme.nsColor(0xF5F5F7, 0xF5F5F7),
            .paragraphStyle: paragraph,
        ]

        var replaced = false
        var grew = false
        let changed = text != coordinator.shown
        if coordinator.hasCursor, changed || !isLive {
            coordinator.movingItself = true
            storage.deleteCharacters(in: NSRange(location: storage.length - 1, length: 1))
            coordinator.hasCursor = false
        }
        if changed {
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
        if isLive, !coordinator.hasCursor {
            storage.append(NSAttributedString(string: Self.cursor, attributes: attributes))
            coordinator.hasCursor = true
            coordinator.cursorVisible = true
        }
        coordinator.setBlinking(isLive && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)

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
