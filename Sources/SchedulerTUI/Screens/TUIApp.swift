import Foundation
import SchedulerControl
import SchedulerCore
import SchedulerMCP

/// The terminal version's screens. It draws them into a frame of cells and acts on keys, clicks
/// and pastes; it knows nothing of a real terminal, so tests drive it and read the frames as text.
@MainActor
public final class TUIApp {
    public enum Pane: Sendable { case sidebar, detail }
    public enum ButtonKind: Sendable { case primary, danger, plain }

    /// Smaller than this, the screens are not drawn: there is no room for them.
    public static let minWidth = 60
    public static let minHeight = 14

    public let model: TUIModel
    public var settings: AppSettings { model.settings }
    public var palette: Palette
    /// True when the terminal shows no colours: what is selected is then shown inverted.
    public var colorless = false
    public var calendar = Calendar.current

    // What the screens ask of the world outside them.
    public var onQuit: (() -> Void)?
    public var copyText: (String) -> Void = { _ in }
    public var reveal: (URL) -> Void = { _ in }
    public var openInEditor: (URL) -> Void = { _ in }

    /// Which pane the keys go to.
    public var focus = Pane.sidebar
    public var showsHelp = false

    // The sidebar's list: its first visible line, and whether to bring the selection into view.
    var sidebarTop = 0
    var sidebarFollowsSelection = true
    private var lastShown: Shown?

    // The main pane: the row picked on a group's page, and the output being read.
    var groupRow = 0
    var groupTop = 0
    var runsTop = 0
    var output = OutputReader()
    /// Where the output is scrolled to. Nil while the newest output is kept in view.
    var outputTop: LogLines.Place?
    /// The size of the output's text area when it was last drawn: scrolling goes by it.
    var outputSize = (width: 80, height: 10)
    /// A few words shown on the bottom line for a moment: "Output copied".
    var notice: (text: String, until: Date)?
    /// Asks for the screen to be drawn again: something changed that nothing was watching.
    public var onNeedsDisplay: (() -> Void)?
    /// Asks for everything to be drawn afresh, as after something else wrote on the terminal.
    public var onRedrawAll: (() -> Void)?

    // The Configuration tab: where the keys are, what is being typed, and what was chosen before.
    var formItem = FormItem.name
    var formEdit: LineField?
    var formDay = 0
    var formTop = 0
    /// True once "Chosen days…" was picked, so the day buttons stay up while days are being chosen.
    var pickingDays = false
    var rememberedSchedules: [ScheduleKind: Schedule] = [:]

    // The Script tab: an editor for each script that is open, and whether the keys type into it.
    var editors: [String: EditorState] = [:]
    public var editing = false
    var editorSize = (width: 80, height: 10)
    /// What is on the clipboard, for Ctrl-V in the editor.
    public var pasteText: () -> String? = { nil }

    // The Settings page: which of its pages, the line the keys are on, and the port being typed.
    public var showsSettings = false
    public var settingsTab = SettingsTab.general
    var settingsItem = ""
    var settingsTop = 0
    var settingsEdit: LineField?
    var settingsRoute = ClientSetup.Route.command
    /// Where the `scheduler-mcp` command is, for the lines clients are set up with.
    public var mcpCommandPath = "/Applications/Scheduler.app/Contents/MacOS/scheduler-mcp"
    /// The program that opens files for editing outside Scheduler, as the shell names it. Nil for the system's choice.
    public var externalEditor: String?

    // The question on screen, if any: which answer is highlighted and what has been typed.
    var localDialog: LocalDialog?
    var dialogID: String?
    var dialogChoice = 0
    var dialogField = LineField()

    // One drawing pass.
    var frame = Frame(width: 0, height: 0)
    var now = Date()
    private var clicks: [String: (Mouse) -> Void] = [:]
    private var wheels: [(rect: Rect, action: (Int) -> Void)] = []
    private var drags: [String: (Point) -> Void] = [:]
    private var dragging: String?
    /// How many presses in a row landed on the same cell: 2 for a double click.
    var clickCount = 1
    private var lastPress: (at: Point, time: Date)?

    public init(model: TUIModel, palette: Palette = .dark) {
        self.model = model
        self.palette = palette
    }

    // MARK: Drawing

    /// Draws everything as it is now.
    public func render(width: Int, height: Int, now: Date = .now) -> Frame {
        frame = Frame(width: width, height: height)
        self.now = now
        clicks = [:]
        wheels = []
        drags = [:]
        guard width >= Self.minWidth, height >= Self.minHeight else {
            let message = "Make the window larger to use Scheduler."
            frame.put(Cells.fit(message, width), x: max((width - Cells.width(of: message)) / 2, 0), y: height / 2, style: palette.plain)
            return frame
        }
        if model.shown != lastShown {
            lastShown = model.shown
            selectionChanged()
        }
        let side = sidebarWidth(in: width)
        let body = Rect(x: 0, y: 0, width: width, height: height - 1)
        drawSidebar(Rect(x: 0, y: 0, width: side, height: body.height))
        let edge = Rect(x: side, y: 0, width: 1, height: body.height)
        frame.fill(edge, "│", style: Style(palette.line))
        on(edge, "edge") { _ in }
        onDrag("edge") { [weak self] point in self?.resizeSidebar(to: point.x) }
        drawDetail(Rect(x: side + 1, y: 0, width: width - side - 1, height: body.height).inset(left: 1, right: 1))
        drawKeyBar(Rect(x: 0, y: height - 1, width: width, height: 1))
        if showsSettings { drawSettings() }
        // Drawn again over the page, which covered it.
        if showsSettings { drawKeyBar(Rect(x: 0, y: height - 1, width: width, height: 1)) }
        if showsHelp { drawHelp() }
        drawDialog()
        return frame
    }

    /// The sidebar's width in a window this wide: what was asked for, leaving the main pane room.
    func sidebarWidth(in width: Int) -> Int {
        min(max(settings.terminalSidebarWidth, AppSettings.minTerminalSidebarWidth), max(width * 2 / 5, AppSettings.minTerminalSidebarWidth))
    }

    func resizeSidebar(to cells: Int) {
        let most = max(frame.width * 2 / 5, AppSettings.minTerminalSidebarWidth)
        let width = min(max(cells, AppSettings.minTerminalSidebarWidth), most)
        if width != settings.terminalSidebarWidth { settings.terminalSidebarWidth = width }
    }

    /// Called when another job or group is shown: what belonged to the old one is let go.
    func selectionChanged() {
        sidebarFollowsSelection = true
        detailSelectionChanged()
    }

    // MARK: Drawing helpers

    @discardableResult
    func put(_ text: some StringProtocol, _ x: Int, _ y: Int, _ style: Style, in clip: Rect) -> Int {
        frame.put(text, x: x, y: y, style: style, clip: clip)
    }

    /// Text cut to a width, with "…" when it does not fit.
    @discardableResult
    func fitted(_ text: String, _ x: Int, _ y: Int, width: Int, _ style: Style, in clip: Rect) -> Int {
        guard width > 0 else { return x }
        return put(Cells.fit(text, width), x, y, style, in: clip)
    }

    /// Text that ends at `right`, cut at its start side of the available room.
    func putTrailing(_ text: String, right: Int, _ y: Int, width: Int, _ style: Style, in clip: Rect) {
        guard width > 0 else { return }
        let shown = Cells.fit(text, width)
        put(shown, right - Cells.width(of: shown), y, style, in: clip)
    }

    /// How a row that is selected is drawn, in the pane with the keys and in the other one.
    func select(_ rect: Rect, focused: Bool) {
        let palette = palette, colorless = colorless
        frame.restyle(rect) { style in
            if colorless {
                if focused { style.inverse = true } else { style.bold = true }
            } else {
                style.background = focused ? palette.selection : palette.selectionIdle
            }
        }
    }

    func buttonWidth(_ title: String) -> Int { Cells.width(of: title) + 2 }

    /// A button: a word on a filled strip. Returns the cell after it.
    @discardableResult
    func button(
        _ title: String, id: String, x: Int, y: Int, kind: ButtonKind = .plain, chosen: Bool = false,
        in clip: Rect, action: @escaping () -> Void
    ) -> Int {
        var style: Style = switch kind {
        case .primary: Style(palette.onAccent, on: palette.accent, bold: true)
        case .danger: Style(palette.onAccent, on: palette.failFill, bold: true)
        case .plain: Style(palette.text, on: palette.band)
        }
        if colorless {
            // No colours: a filled button is inverted, a plain one underlined.
            style = kind == .plain ? Style(underline: true) : Style(bold: true, inverse: true)
        }
        if chosen { style.underline = true }
        let end = put(" \(title) ", x, y, style, in: clip)
        on(Rect(x: x, y: y, width: end - x, height: 1).intersection(clip), id) { _ in action() }
        return end
    }

    /// Words wrapped to a width.
    func wrap(_ text: String, width: Int) -> [String] {
        guard width > 0 else { return [] }
        var lines: [String] = []
        for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = ""
            for word in paragraph.split(separator: " ") {
                var word = String(word)
                // A word longer than the line is cut into pieces.
                while Cells.width(of: word) > width {
                    if !line.isEmpty {
                        lines.append(line)
                        line = ""
                    }
                    let piece = Cells.fit(word, width, ellipsis: false)
                    lines.append(piece)
                    word = String(word.dropFirst(piece.count))
                }
                if line.isEmpty {
                    line = word
                } else if Cells.width(of: line) + 1 + Cells.width(of: word) <= width {
                    line += " " + word
                } else {
                    lines.append(line)
                    line = word
                }
            }
            lines.append(line)
        }
        return lines
    }

    // MARK: The mouse

    /// Makes an area react to a press of the mouse button.
    func on(_ rect: Rect, _ id: String, _ action: @escaping (Mouse) -> Void) {
        guard !rect.isEmpty else { return }
        frame.region(rect, id)
        clicks[id] = action
    }

    /// Makes a pressed area follow the pointer until the button is let go.
    func onDrag(_ id: String, _ action: @escaping (Point) -> Void) {
        drags[id] = action
    }

    /// Makes an area react to the wheel: -1 for up, 1 for down.
    func onWheel(_ rect: Rect, _ action: @escaping (Int) -> Void) {
        guard !rect.isEmpty else { return }
        wheels.append((rect, action))
    }

    /// Forgets every area made so far: what is drawn next covers them.
    func coverEverything() {
        clicks = [:]
        wheels = []
        drags = [:]
        frame.region(frame.bounds, "cover")
    }

    private func mouse(_ mouse: Mouse) {
        switch mouse.kind {
        case .press:
            guard mouse.button == .left else { return }
            if let lastPress, lastPress.at == mouse.at, now.timeIntervalSince(lastPress.time) < 0.4 || Date().timeIntervalSince(lastPress.time) < 0.4 {
                clickCount += 1
            } else {
                clickCount = 1
            }
            lastPress = (mouse.at, Date())
            guard let hit = frame.hit(mouse.at) else { return }
            dragging = drags[hit.id] != nil ? hit.id : nil
            clicks[hit.id]?(mouse)
        case .drag:
            if let dragging { drags[dragging]?(mouse.at) }
        case .release:
            dragging = nil
        case .wheelUp, .wheelDown:
            wheels.last { $0.rect.contains(mouse.at) }?.action(mouse.kind == .wheelUp ? -1 : 1)
        case .move:
            break
        }
    }

    // MARK: Events

    public func handle(_ event: Event) {
        switch event {
        case .key(let press): key(press)
        case .mouse(let mouse): self.mouse(mouse)
        case .paste(let text): paste(text)
        case .background(let red, let green, let blue):
            palette = Palette.forBackground(red: red, green: green, blue: blue)
        case .focus:
            break
        }
    }

    private func key(_ press: KeyPress) {
        if dialogKey(press) { return }
        if showsHelp {
            showsHelp = false
            return
        }
        if showsSettings {
            settingsKey(press)
            return
        }
        if textKey(press) { return }
        if focus == .sidebar ? sidebarKey(press) : detailKey(press) { return }
        globalKey(press)
    }

    private func paste(_ text: String) {
        if dialogPaste(text) { return }
        if showsSettings {
            settingsPaste(text)
            return
        }
        _ = textPaste(text)
    }

    /// The keys that mean the same wherever the keys are, unless text is being typed.
    private func globalKey(_ press: KeyPress) {
        switch (press.key, press.modifiers) {
        case (.tab, _):
            focus = focus == .sidebar ? .detail : .sidebar
        case (.character("q"), []), (.character("c"), .control), (.character("q"), .control):
            askToQuit()
        case (.character("?"), _), (.function(1), _):
            showsHelp = true
        case (.character("g"), []):
            model.sidebar = .groups
            sidebarFollowsSelection = true
        case (.character("a"), []):
            model.sidebar = .activity
            sidebarFollowsSelection = true
        case (.character("<"), _):
            resizeSidebar(to: sidebarWidth(in: frame.width) - 2)
        case (.character(">"), _):
            resizeSidebar(to: sidebarWidth(in: frame.width) + 2)
        case (.character("1"), []), (.character("2"), []), (.character("3"), []), (.character("4"), []):
            guard model.selectedEntry != nil, case .character(let digit) = press.key, let number = digit.wholeNumberValue else { return }
            show(tab: DetailTab.allCases[number - 1])
        default:
            jobKey(press)
        }
    }

    /// Says a few words on the bottom line for a moment.
    func flash(_ text: String) {
        notice = (text, Date().addingTimeInterval(2.5))
    }

    /// Ends the program, asking first when that would stop a job or lose edits.
    public func askToQuit() {
        if !requestQuit() { onQuit?() }
    }
}
