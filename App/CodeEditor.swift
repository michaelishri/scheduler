import AppKit
import SchedulerCore
import SwiftUI

/// Colours for the editor. Each adapts to light and dark by itself.
enum EditorTheme {
    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        func color(_ hex: UInt32) -> NSColor {
            NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1
            )
        }
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light)
        }
    }

    static let background = dynamic(light: 0xFFFFFF, dark: 0x1E1F22)
    static let text = dynamic(light: 0x1F2328, dark: 0xE6E8EB)
    static let gutterText = dynamic(light: 0x8C959F, dark: 0x6E7681)
    static let gutterLine = dynamic(light: 0xE4E6E9, dark: 0x303236)

    static func color(_ kind: Highlighter.Kind) -> NSColor {
        switch kind {
        case .comment: dynamic(light: 0x6E7781, dark: 0x8B949E)
        case .string: dynamic(light: 0x0A3069, dark: 0xA5D6FF)
        case .keyword: dynamic(light: 0xCF222E, dark: 0xFF7B72)
        case .number: dynamic(light: 0x0550AE, dark: 0x79C0FF)
        case .variable: dynamic(light: 0x953800, dark: 0xFFA657)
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

    private var fontSize: Double = 0
    private var tabWidth = 0
    private var wrapsLines: Bool?
    private var showsLineNumbers = true

    override init(frame: NSRect) {
        // TextKit 1, built by hand: its layout manager is what the line-number gutter reads.
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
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
        textView.textContainerInset = NSSize(width: 6, height: 8)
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
        let width = showsLineNumbers ? gutter.width(forLineCount: lineCount) : 0
        gutter.isHidden = !showsLineNumbers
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
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = []
        paragraph.defaultTabInterval = (" " as NSString).size(withAttributes: [.font: font]).width * CGFloat(max(tabWidth, 1))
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
        gutter.font = NSFont.monospacedDigitSystemFont(ofSize: max(9, fontSize - 1), weight: .regular)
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
    var font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular) { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    func width(forLineCount count: Int) -> CGFloat {
        let digits = max(2, String(count).count)
        let digit = ("8" as NSString).size(withAttributes: [.font: font]).width
        return ceil(digit * CGFloat(digits)) + 18
    }

    override func draw(_ dirtyRect: NSRect) {
        EditorTheme.background.setFill()
        bounds.fill()
        EditorTheme.gutterLine.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()

        guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer,
              let clip = textView.enclosingScrollView?.contentView else { return }
        let source = textView.string as NSString
        let visible = clip.bounds
        let top = textView.textContainerOrigin.y
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: EditorTheme.gutterText]

        func drawNumber(_ number: Int, lineRect: NSRect) {
            let label = String(number) as NSString
            let size = label.size(withAttributes: attributes)
            let y = lineRect.minY + top - visible.minY + (lineRect.height - size.height) / 2
            label.draw(at: NSPoint(x: bounds.maxX - 9 - size.width, y: y), withAttributes: attributes)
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
        let extra = layoutManager.extraLineFragmentRect
        if extra.height > 0, extra.minY + top <= visible.maxY, extra.maxY + top >= visible.minY {
            var number = 1
            source.enumerateSubstrings(in: NSRange(location: 0, length: source.length), options: [.byLines, .substringNotRequired]) { _, _, _, _ in number += 1 }
            drawNumber(number, lineRect: extra)
        }
    }
}
