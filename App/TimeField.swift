import AppKit
import SchedulerCore
import SwiftUI

/// A time of day, edited the way the system's own time fields are: one part at a time, by typing
/// or with the arrow keys. It follows the 12 or 24-hour clock chosen in System Settings.
struct TimeField: NSViewRepresentable {
    let time: TimeOfDay
    let label: String
    @Binding var focused: Bool
    let commit: (TimeOfDay) -> Void

    /// A fixed day in a zone with no clock changes, so every time of day exists exactly once.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private static func date(_ time: TimeOfDay) -> Date {
        calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: time.hour, minute: time.minute)) ?? Date(timeIntervalSinceReferenceDate: 0)
    }

    final class Picker: NSDatePicker {
        var focusChanged: ((Bool) -> Void)?

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { focusChanged?(true) }
            return became
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { focusChanged?(false) }
            return resigned
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var commit: (TimeOfDay) -> Void
        /// The time the control shows, which runs ahead of the saved one while it is being edited.
        var shown: TimeOfDay?
        var saved: TimeOfDay?
        private var pending: DispatchWorkItem?

        init(commit: @escaping (TimeOfDay) -> Void) {
            self.commit = commit
        }

        @objc func changed(_ sender: NSDatePicker) {
            let parts = TimeField.calendar.dateComponents([.hour, .minute], from: sender.dateValue)
            guard let time = TimeOfDay(hour: parts.hour ?? 0, minute: parts.minute ?? 0) else { return }
            shown = time
            // Typing "14" passes through "1": wait for a pause before writing the file.
            pending?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.flush() }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
        }

        func flush() {
            pending?.cancel()
            pending = nil
            guard let shown, shown != saved else { return }
            saved = shown
            commit(shown)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(commit: commit) }

    func makeNSView(context: Context) -> Picker {
        let picker = Picker()
        picker.datePickerStyle = .textField
        picker.datePickerElements = .hourMinute
        picker.isBordered = false
        picker.isBezeled = false
        picker.drawsBackground = false
        picker.focusRingType = .none
        picker.font = .systemFont(ofSize: 13)
        picker.textColor = Theme.nsColor(0x1D1D1F, 0xF5F5F7)
        picker.calendar = Self.calendar
        picker.timeZone = Self.calendar.timeZone
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.changed(_:))
        picker.setAccessibilityLabel(label)
        picker.setContentHuggingPriority(.required, for: .horizontal)
        picker.setContentCompressionResistancePriority(.required, for: .horizontal)
        return picker
    }

    func updateNSView(_ picker: Picker, context: Context) {
        let coordinator = context.coordinator
        coordinator.commit = commit
        let focused = $focused
        picker.focusChanged = { [weak coordinator] isFocused in
            // Leaving the field saves at once.
            if !isFocused { coordinator?.flush() }
            DispatchQueue.main.async { focused.wrappedValue = isFocused }
        }
        if coordinator.saved != time {
            // A new time from outside: the file was edited, or another job is shown.
            coordinator.saved = time
            coordinator.shown = time
            picker.dateValue = Self.date(time)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Picker, context: Context) -> CGSize? {
        nsView.fittingSize
    }

    static func dismantleNSView(_ picker: Picker, coordinator: Coordinator) {
        coordinator.flush()
    }
}

/// The time field in its frame, with the design's small clock.
struct TimeBox: View {
    let time: TimeOfDay
    let commit: (TimeOfDay) -> Void

    @State private var focused = false

    var body: some View {
        HStack(spacing: 8) {
            TimeField(time: time, label: "Time", focused: $focused, commit: commit)
            Glyph(.clock, scale: 0.875)
                .foregroundStyle(Theme.text)
        }
        .modifier(FieldBox(focused: focused, horizontal: 8))
        .fixedSize()
    }
}
