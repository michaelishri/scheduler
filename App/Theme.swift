import AppKit
import SwiftUI

/// The app's colours and control styles. The light values are the design's; the dark ones are their counterparts.
enum Theme {
    static func nsColor(_ light: UInt32, _ dark: UInt32) -> NSColor {
        func make(_ hex: UInt32) -> NSColor {
            NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1
            )
        }
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? make(dark) : make(light)
        }
    }

    static func color(_ light: UInt32, _ dark: UInt32) -> Color { Color(nsColor: nsColor(light, dark)) }

    // Text
    static let text = color(0x1D1D1F, 0xF5F5F7)
    static let secondary = color(0x5A5A60, 0xA1A1A6)

    // Meaning
    /// Filled controls and the picked run. White text sits on it in both appearances.
    static let accent = color(0x0B5FCC, 0x0B5FCC)
    /// Accent-coloured text.
    static let accentText = color(0x0B5FCC, 0x6CA8FF)
    static let ok = color(0x1A7F37, 0x4CC36A)
    static let fail = color(0xB3261E, 0xFF7B6E)
    static let failFill = color(0xB3261E, 0xB3261E)
    static let run = color(0x8A5A00, 0xE9B44C)

    // Surfaces
    static let surface = color(0xFFFFFF, 0x1E1E20)
    /// A card that floats over the window: a dialog, the editor settings.
    static let raised = color(0xFFFFFF, 0x2A2A2D)
    /// The edge of such a card. Only needed in the dark, where a shadow alone does not set it apart.
    static let raisedBorder = darkOnly(NSColor(white: 1, alpha: 0.14))
    /// The edge of the output panel, which in the dark is close in tone to the window behind it.
    static let terminalBorder = darkOnly(NSColor(white: 1, alpha: 0.06))

    /// A colour that is there in the dark appearance and absent in the light one.
    private static func darkOnly(_ color: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color : .clear
        })
    }
    static let sidebar = color(0xF5F5F7, 0x262629)
    static let band = color(0xF5F5F7, 0x29292C)
    static let track = color(0xE1E1E6, 0x3A3A3D)
    static let segment = color(0xFFFFFF, 0x5E5E63)
    static let selection = color(0xE1E1E6, 0x3A3A3D)
    static let popSelection = color(0xEFEFF2, 0x2E2E31)
    static let control = color(0xFFFFFF, 0x2C2C2F)
    static let pressed = color(0xF0F0F3, 0x38383C)
    static let hover = color(0xF5F5F7, 0x2A2A2D)
    static let cardHeader = color(0xFAFAFB, 0x242427)
    static let errorBackground = color(0xFBE9E7, 0x3D211E)
    static let warningBackground = color(0xFFF1CC, 0x3D3115)
    static let warningText = color(0x7A5200, 0xF0C674)
    static let terminal = color(0x1D1D1F, 0x111113)
    static let terminalText = color(0xF5F5F7, 0xF5F5F7)
    static let scrim = Color(red: 29 / 255, green: 29 / 255, blue: 31 / 255).opacity(0.45)

    // Lines
    static let buttonBorder = color(0xD2D2D7, 0x4A4A4E)
    static let fieldBorder = color(0xC7C7CC, 0x545458)
    static let cardBorder = color(0xE5E5EA, 0x3A3A3C)
    static let divider = color(0xE1E1E6, 0x38383A)
    static let rowLine = color(0xEDEDF0, 0x303033)

    static let switchOn = color(0x1A7F37, 0x2E9E4B)
    static let switchOff = color(0x8E8E93, 0x636366)

    static func mono(_ size: CGFloat = 12, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    /// Small grey text: captions and hints.
    static let caption = Font.system(size: 12)
    /// The label above a form field.
    static let label = Font.system(size: 12, weight: .semibold)
    /// A section heading.
    static let heading = Font.system(size: 13, weight: .semibold)
}

// MARK: Text

extension View {
    /// One line of text in a box as tall as the design's lines: 1.4 times the font size.
    func line(_ size: CGFloat = 13) -> some View {
        frame(height: size * 1.4)
    }

    /// Text that may wrap, with the design's line height.
    func paragraph(_ size: CGFloat = 13) -> some View {
        modifier(Paragraph(size: size))
    }
}

private struct Paragraph: ViewModifier {
    let size: CGFloat

    func body(content: Content) -> some View {
        let font = NSFont.systemFont(ofSize: size)
        // A line of text is laid out a whole number of points tall.
        let extra = max(0, size * 1.4 - (font.ascender - font.descender + font.leading).rounded(.up))
        return content
            .lineSpacing(extra)
            .padding(.vertical, extra / 2)
    }
}

// MARK: Buttons

/// A white button with a thin border: "Reveal script", "Cancel".
struct OutlineButtonStyle: ButtonStyle {
    var tint: Color = Theme.text
    var weight: Font.Weight = .regular
    var border: Color = Theme.buttonBorder
    var horizontal: CGFloat = 12
    var fill = false

    func makeBody(configuration: Configuration) -> some View {
        Face(style: self, configuration: configuration)
    }

    private struct Face: View {
        @Environment(\.isEnabled) private var enabled
        let style: OutlineButtonStyle
        let configuration: Configuration

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: style.weight))
                .foregroundStyle(style.tint)
                .lineLimit(1)
                .padding(.horizontal, style.horizontal)
                .frame(maxWidth: style.fill ? .infinity : nil)
                .frame(height: 30)
                .background(configuration.isPressed ? Theme.pressed : Theme.control, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(style.border))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
    }
}

/// A solid button for the main action: "Run now", "Save", "Delete job".
struct FilledButtonStyle: ButtonStyle {
    var color: Color = Theme.accent
    var minWidth: CGFloat?
    /// Less on the left when the label starts with an icon.
    var leading: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        Face(style: self, configuration: configuration)
    }

    private struct Face: View {
        @Environment(\.isEnabled) private var enabled
        let style: FilledButtonStyle
        let configuration: Configuration

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.leading, style.leading)
                .padding(.trailing, 14)
                .frame(minWidth: style.minWidth)
                .frame(height: 30)
                .background(style.color, in: RoundedRectangle(cornerRadius: 7))
                .brightness(configuration.isPressed ? -0.08 : 0)
                .opacity(enabled ? 1 : 0.45)
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
    }
}

/// A solid button in two parts: the main action, and an arrow that opens a menu of other ways to do it.
struct SplitButton<Label: View>: View {
    var color: Color = Theme.accent
    /// Names the button, so its place in the window can be found again.
    var name = ""
    /// What the arrow is called for VoiceOver and in its tooltip.
    var menuHelp = "More options"
    let action: () -> Void
    /// What the arrow offers.
    let menu: () -> [Popup.Item]
    @ViewBuilder let label: () -> Label

    @Environment(\.isEnabled) private var enabled
    @State private var anchor = Popup.Anchor()

    /// The width of the arrow's part.
    static var arrowWidth: CGFloat { 28 }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                label()
                    .padding(.leading, 11)
                    .padding(.trailing, 12)
            }
            .buttonStyle(Part(color: color))
            // A hairline between the two parts, a shade darker than the button.
            Rectangle()
                .fill(Color.black.opacity(0.22))
                .frame(width: 1, height: 30)
                .background(color)
            Button {
                Popup.show(menu(), below: anchor)
            } label: {
                Glyph(.chevronDown)
                    .frame(width: Self.arrowWidth)
            }
            .buttonStyle(Part(color: color))
            .accessibilityLabel(menuHelp)
            .help(menuHelp)
        }
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .opacity(enabled ? 1 : 0.45)
        .background(PopupAnchor(anchor: anchor, name: name))
    }

    private struct Part: ButtonStyle {
        let color: Color

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(height: 30)
                .background(color)
                .brightness(configuration.isPressed ? -0.08 : 0)
                .contentShape(Rectangle())
        }
    }
}

/// A small square button holding one symbol.
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 26

    func makeBody(configuration: Configuration) -> some View {
        Face(style: self, configuration: configuration)
    }

    private struct Face: View {
        @Environment(\.isEnabled) private var enabled
        let style: IconButtonStyle
        let configuration: Configuration

        var body: some View {
            configuration.label
                .foregroundStyle(Theme.text)
                .frame(width: style.size, height: style.size)
                .background(configuration.isPressed ? Theme.pressed : Theme.control, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.buttonBorder))
                .opacity(enabled ? 1 : 0.35)
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

// MARK: Controls

/// A row of choices on a grey track, one of them raised: the tabs, and "At a time / Every…".
struct SegmentedTrack<Value: Hashable, Label: View>: View {
    let items: [Value]
    @Binding var selection: Value
    @ViewBuilder let label: (Value) -> Label

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.self) { item in
                Button {
                    selection = item
                } label: {
                    label(item)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .background(selection == item ? Theme.segment : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == item ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.track, in: RoundedRectangle(cornerRadius: 8))
        .fixedSize()
    }
}

/// The green on/off switch. The visible wording sits beside it; `label` is what VoiceOver reads.
struct Switch: View {
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Capsule()
                .fill(isOn ? Theme.switchOn : Theme.switchOff)
                .frame(width: 38, height: 22)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(.white)
                        .frame(width: 18, height: 18)
                        .shadow(color: .black.opacity(0.3), radius: 1, y: 1)
                        .padding(2)
                }
                .animation(.easeOut(duration: 0.14), value: isOn)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// A small checkbox with its label, drawn the same whether or not the window is in front.
struct Checkbox: View {
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3.5)
                    .fill(isOn ? Theme.accent : Theme.control)
                    .overlay(RoundedRectangle(cornerRadius: 3.5).strokeBorder(isOn ? Color.clear : Theme.fieldBorder))
                    .overlay {
                        if isOn {
                            Glyph(.check)
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 14, height: 14)
                Text(label)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// The frame around a text field.
struct FieldBox: ViewModifier {
    var focused: Bool
    var horizontal: CGFloat = 10

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, horizontal)
            .frame(height: 30)
            .background(Theme.control, in: RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(focused ? Theme.accent : Theme.fieldBorder, lineWidth: focused ? 2 : 1)
            )
    }
}

/// A pop-up choice drawn like the design's select boxes. Opens a standard menu.
struct SelectMenu<Value: Hashable>: View {
    struct Option {
        let value: Value
        let label: String
        /// A line above this option.
        var separated = false
    }

    let label: String
    let options: [Option]
    @Binding var selection: Value
    var fill = false

    var body: some View {
        Button {
            Popup.show(options.map { option in
                Popup.Item(title: option.label, selected: option.value == selection, separated: option.separated) {
                    selection = option.value
                }
            })
        } label: {
            HStack(spacing: 8) {
                Text(options.first { $0.value == selection }?.label ?? "")
                    .lineLimit(1)
                if fill { Spacer(minLength: 0) }
                Glyph(.chevronDown, scale: 0.9)
            }
            .font(.system(size: 13))
            .foregroundStyle(Theme.text)
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(maxWidth: fill ? .infinity : nil)
            .frame(height: 30)
            .background(Theme.control, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.fieldBorder))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(options.first { $0.value == selection }?.label ?? "")
    }
}

/// Shows a standard menu under the pointer and runs the picked item's action.
@MainActor
enum Popup {
    struct Item {
        let title: String
        var selected = false
        var separated = false
        let action: () -> Void
    }

    private final class Target: NSObject {
        var actions: [() -> Void] = []

        @MainActor @objc func pick(_ sender: NSMenuItem) {
            guard actions.indices.contains(sender.tag) else { return }
            actions[sender.tag]()
        }
    }

    /// Remembers the AppKit view behind a control, so a menu can open under it.
    final class Anchor {
        fileprivate(set) weak var view: NSView?
    }

    /// Opens the menu under the pointer, or just below `anchor` when that is given and on screen.
    static func show(_ items: [Item], below anchor: Anchor? = nil) {
        let target = Target()
        let menu = NSMenu()
        var selected: NSMenuItem?
        for item in items {
            if item.separated { menu.addItem(.separator()) }
            let entry = NSMenuItem(title: item.title, action: #selector(Target.pick(_:)), keyEquivalent: "")
            entry.target = target
            entry.tag = target.actions.count
            entry.state = item.selected ? .on : .off
            target.actions.append(item.action)
            menu.addItem(entry)
            if item.selected { selected = entry }
        }
        // Runs until the menu closes, so `target` stays alive for the pick.
        if let view = anchor?.view, view.window != nil {
            let below = view.isFlipped ? view.bounds.maxY + 4 : view.bounds.minY - 4
            menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.minX, y: below), in: view)
        } else {
            menu.popUp(positioning: selected, at: NSEvent.mouseLocation, in: nil)
        }
    }
}

/// Sits behind a control and tells `Popup` where it is. `name` lets the view be found again.
struct PopupAnchor: NSViewRepresentable {
    let anchor: Popup.Anchor
    var name = ""

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        update(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { update(view) }

    private func update(_ view: NSView) {
        anchor.view = view
        view.identifier = NSUserInterfaceItemIdentifier(name)
    }
}

// MARK: Small pieces

/// The amber "Live" pill beside output that is still arriving.
struct LivePill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Theme.run)
                .frame(width: 7, height: 7)
                .opacity(dim ? 0.35 : 1)
            Text("Live")
                .font(.system(size: 11, weight: .bold))
        }
        .foregroundStyle(Theme.warningText)
        .padding(.leading, 8)
        .padding(.trailing, 9)
        .padding(.vertical, 2)
        .background(Theme.warningBackground, in: Capsule())
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { dim = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live")
    }
}

/// A coloured banner with a title, a line of detail and its buttons.
struct Banner<Actions: View>: View {
    enum Kind { case error, warning }

    let kind: Kind
    let title: String
    let detail: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Glyph(.warning)
                .foregroundStyle(kind == .error ? Theme.fail : Theme.warningText)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .line()
                // No fixed vertical size here: it would make the window's minimum height enormous.
                Text(detail)
                    .font(.system(size: 13))
                    .lineLimit(3)
                    .paragraph()
            }
            .foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) { actions }
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(kind == .error ? Theme.errorBackground : Theme.warningBackground, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// A card over a dimmed window, for a question that needs an answer first.
struct DialogCard<Actions: View>: View {
    let title: String
    let message: String
    let cancel: () -> Void
    @ViewBuilder let actions: Actions

    var body: some View {
        ZStack {
            Theme.scrim
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: cancel)
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                    .line(15)
                Text(message)
                    .font(.system(size: 13))
                    .paragraph()
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    actions
                }
                .padding(.top, 8)
            }
            .foregroundStyle(Theme.text)
            .padding(22)
            .frame(width: 380, alignment: .leading)
            // The shadow belongs to the card alone, not to each thing on it.
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Theme.raised)
                    .shadow(color: .black.opacity(0.35), radius: 30, y: 24)
            )
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.raisedBorder))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .onExitCommand(perform: cancel)
    }
}

/// A card over a dimmed window that asks for a name: a new group, or a new name for a job or group.
struct NameCard: View {
    let title: String
    let confirm: String
    @Binding var text: String
    let cancel: () -> Void
    let commit: () -> Void

    @FocusState private var focused: Bool

    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        ZStack {
            Theme.scrim
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: cancel)
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                    .line(15)
                TextField("Name", text: $text)
                    .font(.system(size: 13))
                    .focused($focused)
                    .modifier(FieldBox(focused: focused))
                    .accessibilityLabel("Name")
                    .onSubmit(commit)
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button("Cancel", action: cancel)
                        .buttonStyle(OutlineButtonStyle(horizontal: 14))
                        .keyboardShortcut(.cancelAction)
                    Button(confirm, action: commit)
                        .buttonStyle(FilledButtonStyle())
                        .keyboardShortcut(.defaultAction)
                        .disabled(empty)
                }
                .padding(.top, 6)
            }
            .foregroundStyle(Theme.text)
            .padding(22)
            .frame(width: 380, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Theme.raised)
                    .shadow(color: .black.opacity(0.35), radius: 30, y: 24)
            )
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.raisedBorder))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .onExitCommand(perform: cancel)
        .onAppear { focused = true }
    }
}

/// Lays its children out in columns that each take a fixed share of the width.
struct Columns: Layout {
    var shares: [CGFloat]

    private func share(_ index: Int) -> CGFloat { shares[min(index, shares.count - 1)] }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 480
        var height: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(ProposedViewSize(width: width * share(index), height: nil))
            height = max(height, size.height)
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (index, subview) in subviews.enumerated() {
            let width = bounds.width * share(index)
            subview.place(
                at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: width, height: bounds.height)
            )
            x += width
        }
    }
}

/// Puts the window's close, minimise and zoom buttons where the design has them, and lets the
/// window be dragged by its empty areas (it has no title bar to grab).
struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> ChromeView { ChromeView() }
    func updateNSView(_ view: ChromeView, context: Context) {}

    final class ChromeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            window.isMovableByWindowBackground = true
            window.titlebarAppearsTransparent = true
            for name in [
                NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                NSWindow.didExitFullScreenNotification, NSWindow.didEndLiveResizeNotification,
            ] {
                NotificationCenter.default.addObserver(self, selector: #selector(windowChanged(_:)), name: name, object: window)
            }
            place()
            DispatchQueue.main.async { [weak self] in self?.place() }
        }

        @objc private func windowChanged(_ note: Notification) { place() }

        /// Centres the three buttons 22 pt below the top edge, starting 22 pt in from the left.
        private func place() {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            for (index, kind) in kinds.enumerated() {
                guard let button = window.standardWindowButton(kind), let bar = button.superview else { continue }
                let size = button.frame.size
                let origin = NSPoint(x: 22 + CGFloat(index) * 20 - size.width / 2, y: bar.bounds.height - 22 - size.height / 2)
                if button.frame.origin != origin { button.setFrameOrigin(origin) }
            }
        }
    }
}
