import AppKit
import SchedulerCore
import SwiftUI

/// Colours for the editor, from the design: a light and a dark palette. Each adapts by itself.
enum EditorTheme {
    static let background = Theme.nsColor(0xFAFAFB, 0x1D1D1F)
    static let text = Theme.nsColor(0x1D1D1F, 0xF5F5F7)
    static let gutterText = Theme.nsColor(0x5A5A60, 0xA1A1A6)
    private static let comment = Theme.nsColor(0x5A5A60, 0xA1A1A6)
    private static let string = Theme.nsColor(0x1A7F37, 0x8DDB8C)
    private static let keyword = Theme.nsColor(0x7B2FA6, 0xC9A5F7)
    private static let variable = Theme.nsColor(0x9A5200, 0xF0B866)

    /// The space each line takes, as a multiple of the font size.
    static let lineSpacing: CGFloat = 1.7

    static func color(_ kind: Highlighter.Kind) -> NSColor {
        switch kind {
        case .comment: comment
        case .string: string
        case .keyword: keyword
        case .variable: variable
        // The design leaves numbers in the text colour.
        case .number: text
        }
    }
}

/// A plain-text code editor: syntax colours, line numbers, optional wrapping.
struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    var language: ScriptLanguage
    var fontSize: Double
    var tabWidth: Int
    var wrapsLines: Bool
    var showsLineNumbers: Bool
    var appearance: AppSettings.Appearance
    var isEditable = true

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> EditorView {
        let view = EditorView()
        view.textView.delegate = context.coordinator
        context.coordinator.view = view
        return view
    }

    func updateNSView(_ view: EditorView, context: Context) {
        let coordinator = context.coordinator
        coordinator.text = $text
        coordinator.language = language

        switch appearance {
        case .system: view.appearance = nil
        case .light: view.appearance = NSAppearance(named: .aqua)
        case .dark: view.appearance = NSAppearance(named: .darkAqua)
        }
        view.textView.isEditable = isEditable
        view.textView.tabWidth = tabWidth
        let restyled = view.setStyle(fontSize: fontSize, tabWidth: tabWidth)
        view.setWrapsLines(wrapsLines)
        view.setShowsLineNumbers(showsLineNumbers)

        if view.textView.string != text {
            // The text was replaced from outside the editor (reverted, reloaded from disk, another job).
            coordinator.isReplacing = true
            view.replaceText(text)
            coordinator.isReplacing = false
            coordinator.highlight()
        } else if restyled || coordinator.highlightedLanguage != language {
            coordinator.highlight()
        }
        view.gutter.needsDisplay = true
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var language: ScriptLanguage = .plain
        var highlightedLanguage: ScriptLanguage?
        var isReplacing = false
        weak var view: EditorView?

        init(text: Binding<String>) {
            self.text = text
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            // The empty last line gets its number while the insertion point is on it.
            view?.gutter.needsDisplay = true
        }

        func textDidChange(_ notification: Notification) {
            guard !isReplacing, let view else { return }
            text.wrappedValue = view.textView.string
            highlight()
            view.refreshGutter()
        }

        /// Colours the text. Uses temporary attributes, which never touch the text or its undo history.
        func highlight() {
            guard let view, let layoutManager = view.textView.layoutManager else { return }
            let string = view.textView.string
            let whole = NSRange(location: 0, length: (string as NSString).length)
            layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
            highlightedLanguage = language
            // Very large files stay uncoloured rather than slow down typing.
            guard whole.length <= 400_000 else { return }
            for token in Highlighter.tokens(in: string, language: language) where NSMaxRange(token.range) <= whole.length {
                layoutManager.addTemporaryAttribute(.foregroundColor, value: EditorTheme.color(token.kind), forCharacterRange: token.range)
            }
        }
    }
}

/// The text view with code-editing behaviour: spaces for Tab, and new lines that keep the indent.
final class EditorTextView: NSTextView {
    var tabWidth = 4

    override func insertTab(_ sender: Any?) {
        let source = string as NSString
        let location = selectedRange().location
        let lineStart = source.lineRange(for: NSRange(location: location, length: 0)).location
        let column = location - lineStart
        let spaces = tabWidth - (column % max(tabWidth, 1))
        insertText(String(repeating: " ", count: spaces), replacementRange: selectedRange())
    }

    override func insertNewline(_ sender: Any?) {
        let source = string as NSString
        let location = selectedRange().location
        let lineStart = source.lineRange(for: NSRange(location: location, length: 0)).location
        let before = source.substring(with: NSRange(location: lineStart, length: location - lineStart))
        let indent = before.prefix { $0 == " " || $0 == "\t" }
        insertText("\n" + indent, replacementRange: selectedRange())
    }
}

/// The editor's AppKit view: a line-number gutter beside a scrolling text view.
final class EditorView: NSView {
    let scrollView = NSScrollView()
    let textView: EditorTextView
    let gutter = LineNumberGutter()
    private let pitch = LinePitch(pitch: 20, font: .monospacedSystemFont(ofSize: 12, weight: .regular))

    private var fontSize: Double = 0
    private var tabWidth = 0
    private var wrapsLines: Bool?
    private var showsLineNumbers = true

    override init(frame: NSRect) {
        // TextKit 1, built by hand: its layout manager is what the line-number gutter reads.
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        layoutManager.delegate = pitch
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        layoutManager.addTextContainer(container)
        textView = EditorTextView(frame: .zero, textContainer: container)
        super.init(frame: frame)

        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.usesFontPanel = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        // 14 pt of padding inside the card's 1 pt border.
        textView.textContainerInset = NSSize(width: 11, height: 15)
        textView.backgroundColor = EditorTheme.background
        textView.insertionPointColor = EditorTheme.text
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.setAccessibilityLabel("Script")

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = EditorTheme.background
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)

        gutter.textView = textView
        addSubview(scrollView)
        addSubview(gutter)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func scrolled() { gutter.needsDisplay = true }

    override func layout() {
        super.layout()
        // Without numbers the gutter stays as a thin margin, so the text keeps a little air on its left.
        let width = showsLineNumbers ? gutter.width(forLineCount: lineCount) : 2
        gutter.showsNumbers = showsLineNumbers
        gutter.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        scrollView.frame = NSRect(x: width, y: 0, width: max(0, bounds.width - width), height: bounds.height)
    }

    private var lineCount: Int {
        var count = 1
        for unit in textView.string.utf16 where unit == 10 { count += 1 }
        return count
    }

    /// The gutter grows when the line count gains a digit.
    func refreshGutter() {
        if showsLineNumbers, abs(gutter.frame.width - gutter.width(forLineCount: lineCount)) > 0.5 { needsLayout = true }
        gutter.needsDisplay = true
    }

    private var attributes: [NSAttributedString.Key: Any] {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        // `pitch` sets each line's exact height and where its text sits.
        pitch.pitch = CGFloat(fontSize) * EditorTheme.lineSpacing
        pitch.font = font
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = []
        paragraph.defaultTabInterval = (" " as NSString).size(withAttributes: [.font: font]).width * CGFloat(max(tabWidth, 1))
        paragraph.minimumLineHeight = pitch.wholeLine
        paragraph.maximumLineHeight = pitch.wholeLine
        return [.font: font, .foregroundColor: EditorTheme.text, .paragraphStyle: paragraph]
    }

    /// Applies the font and tab width. Returns true when something changed.
    func setStyle(fontSize: Double, tabWidth: Int) -> Bool {
        guard fontSize != self.fontSize || tabWidth != self.tabWidth else { return false }
        self.fontSize = fontSize
        self.tabWidth = tabWidth
        let attributes = attributes
        textView.font = attributes[.font] as? NSFont
        textView.defaultParagraphStyle = attributes[.paragraphStyle] as? NSParagraphStyle
        textView.typingAttributes = attributes
        if let storage = textView.textStorage {
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
        gutter.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        needsLayout = true
        return true
    }

    func setWrapsLines(_ wraps: Bool) {
        guard wraps != wrapsLines, let container = textView.textContainer else { return }
        wrapsLines = wraps
        if wraps {
            container.widthTracksTextView = true
            container.size = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.setFrameSize(NSSize(width: scrollView.contentSize.width, height: textView.frame.height))
            scrollView.hasHorizontalScroller = false
        } else {
            container.widthTracksTextView = false
            container.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
            scrollView.hasHorizontalScroller = true
        }
        textView.layoutManager?.ensureLayout(for: container)
        textView.sizeToFit()
    }

    func setShowsLineNumbers(_ shows: Bool) {
        guard shows != showsLineNumbers else { return }
        showsLineNumbers = shows
        needsLayout = true
    }

    /// Replaces all the text, as when another version is loaded. Undo history starts over.
    func replaceText(_ text: String) {
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attributes))
        textView.typingAttributes = attributes
        textView.undoManager?.removeAllActions()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scroll(.zero)
        refreshGutter()
    }
}

/// Line numbers, drawn to match the lines the text view is showing.
final class LineNumberGutter: NSView {
    weak var textView: NSTextView?
    var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) { didSet { needsDisplay = true } }
    var showsNumbers = true { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    func width(forLineCount count: Int) -> CGFloat {
        // Numbers end 36 pt inside the card's border, as in the design; longer files widen the column.
        let digit = ("8" as NSString).size(withAttributes: [.font: font]).width
        return max(37, ceil(digit * CGFloat(String(count).count)) + 13)
    }

    override func draw(_ dirtyRect: NSRect) {
        EditorTheme.background.setFill()
        bounds.fill()

        guard showsNumbers, let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer,
              let clip = textView.enclosingScrollView?.contentView else { return }
        let source = textView.string as NSString
        let visible = clip.bounds
        let top = textView.textContainerOrigin.y
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: EditorTheme.gutterText]

        func drawNumber(_ number: Int, lineRect: NSRect) {
            let label = String(number) as NSString
            let size = label.size(withAttributes: attributes)
            let y = lineRect.minY + top - visible.minY + (lineRect.height - size.height) / 2
            label.draw(at: NSPoint(x: bounds.maxX - size.width, y: y), withAttributes: attributes)
        }

        if source.length > 0 {
            let glyphs = layoutManager.glyphRange(forBoundingRect: visible.offsetBy(dx: 0, dy: -top), in: container)
            let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            var index = source.lineRange(for: NSRange(location: characters.location, length: 0)).location
            // The number of the first visible line: one more than the line breaks before it.
            var number = 1
            source.enumerateSubstrings(in: NSRange(location: 0, length: index), options: [.byLines, .substringNotRequired]) { _, _, _, _ in number += 1 }
            while index < source.length, index <= NSMaxRange(characters) {
                let line = source.lineRange(for: NSRange(location: index, length: 0))
                let rect = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: index), effectiveRange: nil)
                drawNumber(number, lineRect: rect)
                index = NSMaxRange(line)
                number += 1
            }
        }
        // The empty line after a final line break (or an empty file) has no characters of its own.
        // It is numbered only while the insertion point is on it, so a finished file shows its own lines.
        let extra = layoutManager.extraLineFragmentRect
        let caretOnIt = textView.window?.firstResponder === textView && textView.selectedRange().location == source.length
        if extra.height > 0, source.length == 0 || caretOnIt, extra.minY + top <= visible.maxY, extra.maxY + top >= visible.minY {
            var number = 1
            source.enumerateSubstrings(in: NSRange(location: 0, length: source.length), options: [.byLines, .substringNotRequired]) { _, _, _, _ in number += 1 }
            drawNumber(number, lineRect: extra)
        }
    }
}
