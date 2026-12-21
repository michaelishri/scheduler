import AppKit
import SwiftUI

// Wide tables may scroll horizontally. Other paragraphs still wrap at the viewport.
private final class OutputContainer: NSTextContainer {
    var visibleWidth: CGFloat = .greatestFiniteMagnitude
    override var isSimpleRectangularTextContainer: Bool { false }

    override func lineFragmentRect(forProposedRect proposed: NSRect, at index: Int,
                                   writingDirection direction: NSWritingDirection,
                                   remaining remainingRect: UnsafeMutablePointer<NSRect>?) -> NSRect {
        var rect = proposed
        if let storage = layoutManager?.textStorage, index < storage.length,
           storage.attribute(.tableLine, at: index, effectiveRange: nil) == nil {
            rect.size.width = min(rect.width, visibleWidth)
        }
        return super.lineFragmentRect(forProposedRect: rect, at: index, writingDirection: direction, remaining: remainingRect)
    }
}

/// Read-only run output on a dark panel. Appends cheaply while a run is live, can keep the end in
/// view, and shows a block cursor after the last line while output is still arriving.
struct LogView: NSViewRepresentable {
    let identity: String
    let command: String
    let text: String
    let footer: String?
    let searchable: Bool
    /// True while the run is still producing output.
    let isLive: Bool
    @Binding var follow: Bool
    var inset = NSSize(width: 11, height: 14)
    var fontSize: CGFloat = 12

    private static let cursor = "\u{2588}"

    @MainActor
    final class Coordinator: NSObject {
        /// The text on screen, not counting the cursor.
        var identity: String?
        var count = 0
        var renderer = TerminalRenderer()
        var stable = 0
        var finished = false
        var viewport: CGFloat = 0
        var hasCursor = false
        var cursorVisible = true
        var blink: Timer?
        var follow: Binding<Bool>
        var lastFollow = true
        var lastY: CGFloat = 0
        var movingItself = false
        var clipSize = NSSize.zero
        var pending = false

        func pinToBottom() {
            guard !pending, isLive, follow.wrappedValue else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                pending = false
                guard isLive, follow.wrappedValue, let view = textView,
                      let scroll = view.enclosingScrollView else { return }
                movingItself = true
                scroll.layoutSubtreeIfNeeded()
                if let container = view.textContainer {
                    view.layoutManager?.ensureLayout(for: container)
                }
                let clip = scroll.contentView
                let bottom = max(0, view.frame.height - clip.bounds.height)
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: bottom))
                scroll.reflectScrolledClipView(clip)
                lastY = clip.bounds.minY
                movingItself = false
            }
        }

        @objc func documentChanged(_ note: Notification) { pinToBottom() }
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
            if clipSize != clip.bounds.size {
                clipSize = clip.bounds.size
                pinToBottom()
                return
            }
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
        textView.isRichText = true
        textView.drawsBackground = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = inset
        let container = OutputContainer(size: NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude))
        textView.replaceTextContainer(container)
        textView.layoutManager?.delegate = context.coordinator.pitch
        textView.setAccessibilityLabel("Run output")

        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.clipMoved(_:)),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView
        )
        textView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.documentChanged(_:)),
                                               name: NSView.frameDidChangeNotification, object: textView)
        context.coordinator.textView = textView
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        if active === coordinator { active = nil }
        NotificationCenter.default.removeObserver(coordinator)
        coordinator.isLive = false
        coordinator.setBlinking(false)
    }

    @MainActor static weak var active: Coordinator?

    @MainActor static func find(_ action: NSTextFinder.Action) {
        guard let active, let view = active.textView, view.window?.isKeyWindow == true else { return }
        if active.isLive { active.follow.wrappedValue = false }
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        view.performTextFinderAction(sender)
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

        if searchable { Self.active = coordinator }
        let count = text.utf8.count
        let replaced = coordinator.identity != identity || count < coordinator.count
        let grew = count > coordinator.count
        if replaced || grew || coordinator.finished == isLive {
            coordinator.movingItself = true
            storage.beginEditing()
            if replaced {
                coordinator.identity = identity
                coordinator.renderer = TerminalRenderer()
                coordinator.count = 0
                storage.setAttributedString(NSAttributedString(string: command, attributes: attributes))
                coordinator.stable = storage.length
            }
            storage.deleteCharacters(in: NSRange(location: coordinator.stable, length: storage.length - coordinator.stable))
            coordinator.hasCursor = false
            let bytes = text.utf8.dropFirst(coordinator.count)
            coordinator.renderer.append(String(decoding: bytes, as: UTF8.self), finished: !isLive, to: storage)
            coordinator.stable = coordinator.renderer.stable
            coordinator.count = count
            coordinator.finished = !isLive
            if let footer { storage.append(NSAttributedString(string: footer, attributes: attributes)) }
            storage.endEditing()
        }
        let available = max(1, scroll.contentSize.width - 2 * inset.width)
        let width = max(available, coordinator.renderer.width)
        if let container = textView.textContainer as? OutputContainer,
           width != coordinator.viewport || container.visibleWidth != available {
            container.visibleWidth = available
            container.layoutManager?.textContainerChangedGeometry(container)
            coordinator.viewport = width
            scroll.hasHorizontalScroller = width > available
            textView.textContainer?.widthTracksTextView = width <= available
            textView.isHorizontallyResizable = width > available
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.setFrameSize(NSSize(width: width + 2 * inset.width, height: textView.frame.height))
            textView.textContainer?.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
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
            coordinator.pinToBottom()
        } else if replaced {
            // A different run: start reading from the top.
            textView.scroll(.zero)
        }
        if coordinator.movingItself {
            DispatchQueue.main.async { coordinator.movingItself = false }
        }
    }
}
