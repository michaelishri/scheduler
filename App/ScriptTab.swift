import SchedulerCore
import SwiftUI

struct ScriptTab: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    var body: some View {
        if entry.job.scriptURL == nil {
            ContentUnavailableView {
                Label("No script chosen", systemImage: "doc.text")
            } description: {
                Text("Choose the script this job runs on the Configuration tab. A path with no file yet is fine: write the script here and Save creates it.")
            } actions: {
                Button("Open Configuration") { model.tab = .configuration }
            }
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
        if document.isDirty { return ("Edited", .orange) }
        if !document.exists { return ("Not saved yet", .orange) }
        return ("Saved", .green)
    }

    var body: some View {
        @Bindable var model = model
        let settings = model.settings
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Label(fileName, systemImage: "doc.text")
                    .font(.headline)
                    .lineLimit(1)
                if document.isEditable {
                    Text(info)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(status.text)
                        .font(.callout)
                        .foregroundStyle(status.color)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button("Revert") { document.revert() }
                    .disabled(!document.canRevert)
                    .help("Throw away the edits and go back to the saved script")
                Button("Save") { model.save(document) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!document.canSave)
                    .help("Write the script file (⌘S)")
                Button(model.externalEditorLabel) { model.openInEditor(document.url) }
                    .disabled(!document.exists)
                Button("Editor settings", systemImage: "gearshape") { model.showEditorSettings = true }
                    .labelStyle(.iconOnly)
                    .help("Editor settings")
                    .popover(isPresented: $model.showEditorSettings, arrowEdge: .bottom) {
                        EditorSettingsPanel()
                    }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            if let conflict = document.conflict {
                ScriptConflictBanner(document: document, conflict: conflict)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
            }
            Divider()

            if let why = document.unreadable {
                ContentUnavailableView {
                    Label("This file cannot be edited here", systemImage: "doc.questionmark")
                } description: {
                    Text(why)
                } actions: {
                    Button(model.externalEditorLabel) { model.openInEditor(document.url) }
                }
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
                Divider()
                Text("Save writes the script file. Runs always use the saved version, so a half-finished edit never runs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
            }
        }
        .onAppear { document.diskChanged() }
    }
}

/// Shown when the script on disk and the script in the editor have parted ways.
struct ScriptConflictBanner: View {
    let document: ScriptDocument
    let conflict: ScriptDocument.Conflict

    var body: some View {
        let name = document.url.lastPathComponent
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                switch conflict {
                case .changedOnDisk:
                    Text("\(name) changed on disk").font(.headline)
                    Text("Another app saved this file while you were editing. Your unsaved edits are still here.")
                        .font(.callout)
                        .lineLimit(3)
                case .missing:
                    Text("\(name) is missing").font(.headline)
                    Text("The file was moved or deleted. Save puts it back with the text shown here. Until then, runs of this job fail.")
                        .font(.callout)
                        .lineLimit(3)
                }
            }
            Spacer(minLength: 12)
            if conflict == .changedOnDisk {
                Button("Keep my edits") { document.keepMine() }
                    .fixedSize()
                    .help("Carry on editing. The next Save replaces the version on disk.")
                Button("Use version on disk") { document.useDiskVersion() }
                    .fixedSize()
                    .help("Drop the edits here and load the file as it is now")
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.35)))
    }
}
