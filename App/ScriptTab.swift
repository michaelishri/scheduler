import SchedulerCore
import SwiftUI

struct ScriptTab: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    var body: some View {
        if entry.job.scriptURL == nil {
            VStack(spacing: 12) {
                Text("No script chosen")
                    .font(.system(size: 20, weight: .bold))
                    .tracking(-0.2)
                Text("Choose the script this job runs on the Configuration tab. A path with no file yet is fine: write the script here and Save creates it.")
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                Button("Open Configuration") { model.tab = .configuration }
                    .buttonStyle(OutlineButtonStyle())
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let document = model.document(for: entry) {
            ScriptEditor(document: document)
        } else {
            Color.clear
                .task(id: entry.job.run) { model.openDocument(for: entry) }
        }
    }
}

struct ScriptEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var document: ScriptDocument

    private var fileName: String { document.url.lastPathComponent }

    private var info: String {
        if document.text.isEmpty { return "Empty script" }
        var lines = document.text.split(separator: "\n", omittingEmptySubsequences: false).count
        if document.text.hasSuffix("\n") { lines -= 1 }
        let language = ScriptLanguage.displayName(text: document.text, fileName: fileName)
        return "\(language) · \(lines) \(lines == 1 ? "line" : "lines")"
    }

    private var status: (text: String, color: Color) {
        if document.isDirty { return ("Edited", Theme.run) }
        if !document.exists { return ("Not saved yet", Theme.run) }
        return ("Saved", Theme.ok)
    }

    /// The editor can be dark while the window is light, and the other way round.
    private var editorIsDark: Bool {
        switch model.settings.editorAppearance {
        case .system: colorScheme == .dark
        case .light: false
        case .dark: true
        }
    }

    var body: some View {
        let settings = model.settings
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(fileName)
                        .font(Theme.mono(13, weight: .bold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .line()
                    Text(document.isEditable ? info : "Not shown")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                        .line(12)
                }
                Spacer(minLength: 8)
                if document.isEditable {
                    Text(status.text)
                        .font(Theme.label)
                        .foregroundStyle(status.color)
                        .lineLimit(1)
                        .padding(.trailing, 4)
                }
                Button("Revert") { document.revert() }
                    .buttonStyle(OutlineButtonStyle())
                    .disabled(!document.canRevert)
                    .help("Throw away the edits and go back to the saved script")
                Button("Save") { model.save(document) }
                    .buttonStyle(FilledButtonStyle())
                    .disabled(!document.canSave)
                    .help("Write the script file (⌘S)")
                Button(model.externalEditorLabel) { model.openInEditor(document.url) }
                    .buttonStyle(OutlineButtonStyle())
                    .disabled(!document.exists)
                Button { model.showEditorSettings.toggle() } label: { Glyph(.sliders) }
                    .buttonStyle(IconButtonStyle(size: 30))
                    .accessibilityLabel("Editor settings")
                    .help("Editor settings")
            }

            if let conflict = document.conflict {
                ScriptConflictBanner(document: document, conflict: conflict)
            }

            if let why = document.unreadable {
                VStack(spacing: 12) {
                    Text("This file cannot be edited here")
                        .font(Theme.heading)
                    Text(why)
                        .foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                    Button(model.externalEditorLabel) { model.openInEditor(document.url) }
                        .buttonStyle(OutlineButtonStyle())
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.cardHeader, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardBorder))
            } else {
                CodeEditor(
                    text: $document.text,
                    language: ScriptLanguage.detect(text: document.text, fileName: fileName),
                    fontSize: settings.editorFontSize,
                    tabWidth: settings.editorTabWidth,
                    wrapsLines: settings.editorWrapsLines,
                    showsLineNumbers: settings.editorShowsLineNumbers,
                    appearance: settings.editorAppearance
                )
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color(nsColor: editorIsDark ? Theme.nsColor(0x3A3A3C, 0x3A3A3C) : Theme.nsColor(0xE5E5EA, 0xE5E5EA)))
                )
                Text("Save writes the script file. Runs always use the saved version, so a half-finished edit never runs.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
                    .paragraph(12)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 24)
        .overlay(alignment: .topTrailing) {
            if model.showEditorSettings {
                ZStack(alignment: .topTrailing) {
                    // A click anywhere else on the tab closes the card.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { model.showEditorSettings = false }
                    EditorSettingsPanel()
                        .padding(.top, 66)
                        .padding(.trailing, 24)
                }
            }
        }
        .onAppear { document.diskChanged() }
        .onDisappear { model.showEditorSettings = false }
    }
}

/// Shown when the script on disk and the script in the editor have parted ways.
struct ScriptConflictBanner: View {
    let document: ScriptDocument
    let conflict: ScriptDocument.Conflict

    var body: some View {
        let name = document.url.lastPathComponent
        switch conflict {
        case .changedOnDisk:
            Banner(
                kind: .warning, title: "\(name) changed on disk",
                detail: "Another app saved this file while you were editing. Your unsaved edits are still here."
            ) {
                Button("Keep my edits") { document.keepMine() }
                    .buttonStyle(OutlineButtonStyle(border: Theme.fieldBorder))
                    .help("Carry on editing. The next Save replaces the version on disk.")
                Button("Use version on disk") { document.useDiskVersion() }
                    .buttonStyle(OutlineButtonStyle(border: Theme.fieldBorder))
                    .help("Drop the edits here and load the file as it is now")
            }
        case .missing:
            Banner(
                kind: .warning, title: "\(name) is missing",
                detail: "The file was moved or deleted. Save puts it back with the text shown here. Until then, runs of this job fail."
            ) {}
        }
    }
}

/// The card behind the settings button on the Script tab.
struct EditorSettingsPanel: View {
    @Environment(AppModel.self) private var model
    @State private var apps: [URL] = []

    var body: some View {
        @Bindable var settings = model.settings
        VStack(alignment: .leading, spacing: 10) {
            Text("Editor settings")
                .font(.system(size: 13, weight: .bold))
                .line()
                .accessibilityAddTraits(.isHeader)
            row("Font size") {
                SelectMenu(
                    label: "Font size",
                    options: ExternalEditorChoice.sizes(settings).map { .init(value: $0, label: "\(Int($0)) pt") },
                    selection: $settings.editorFontSize
                )
            }
            row("Tab width") {
                SelectMenu(
                    label: "Tab width",
                    options: AppSettings.tabWidths.map { .init(value: $0, label: "\($0) spaces") },
                    selection: $settings.editorTabWidth
                )
            }
            row("Appearance") {
                SelectMenu(
                    label: "Appearance",
                    options: AppSettings.Appearance.allCases.map { .init(value: $0, label: $0.label) },
                    selection: $settings.editorAppearance
                )
            }
            row("Wrap long lines") { Switch(label: "Wrap long lines", isOn: $settings.editorWrapsLines) }
            row("Line numbers") { Switch(label: "Line numbers", isOn: $settings.editorShowsLineNumbers) }

            VStack(alignment: .leading, spacing: 6) {
                Rectangle().fill(Theme.cardBorder).frame(height: 1)
                    .padding(.bottom, 6)
                Text("External editor")
                    .fontWeight(.semibold)
                    .line()
                SelectMenu(
                    label: "External editor",
                    options: [.init(value: ExternalEditorChoice.systemDefault, label: "System default")]
                        + ExternalEditorChoice.choices(installed: apps, settings: settings).map { .init(value: $0.path, label: ExternalEditor.name(of: $0)) }
                        + [.init(value: ExternalEditorChoice.other, label: "Other…", separated: true)],
                    selection: ExternalEditorChoice.binding(settings),
                    fill: true
                )
                Text("The app that opens scripts and job files when you choose to edit them outside Scheduler.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondary)
                    .paragraph(12)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 12) {
                Text("Applies to every job.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondary)
                Spacer()
                Button("Done") { model.showEditorSettings = false }
                    .buttonStyle(OutlineButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.text)
        .padding(16)
        .frame(width: 300)
        // The shadow belongs to the card alone, not to each thing on it.
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Theme.raised)
                .shadow(color: .black.opacity(0.28), radius: 24, y: 18)
        )
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.cardBorder))
        .onAppear { apps = ExternalEditor.candidates() }
        .accessibilityElement(children: .contain)
    }

    private func row(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer()
            control()
        }
        .frame(minHeight: 30)
    }
}
