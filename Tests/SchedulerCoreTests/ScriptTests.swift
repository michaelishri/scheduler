import Foundation
import Testing
@testable import SchedulerCore

@MainActor
@Suite struct ScriptDocumentTests {
    let folder = TempFolder()

    func open(_ name: String = "job.sh") -> ScriptDocument {
        ScriptDocument(url: folder.url.appendingPathComponent(name))
    }

    func mode(_ name: String) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: folder.url.appendingPathComponent(name).path)
        return (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    @Test func opensAndSavesKeepingPermissions() throws {
        folder.script("job.sh", "#!/bin/sh\necho one\n")
        chmod(folder.url.appendingPathComponent("job.sh").path, 0o750)
        let document = open()
        #expect(document.text == "#!/bin/sh\necho one\n")
        #expect(!document.isDirty && !document.canSave && !document.canRevert)

        document.text += "echo two\n"
        #expect(document.isDirty && document.canSave && document.canRevert)
        try document.save()
        #expect(!document.isDirty)
        #expect(folder.read("job.sh") == "#!/bin/sh\necho one\necho two\n")
        #expect(mode("job.sh") == 0o750)
        // No temporary files are left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["job.sh"])
    }

    @Test func revertGoesBackToTheSavedText() {
        folder.script("job.sh", "echo one\n")
        let document = open()
        document.text = "echo changed\n"
        document.revert()
        #expect(document.text == "echo one\n")
        #expect(!document.isDirty)
    }

    @Test func anOutsideChangeLoadsQuietlyWhenThereAreNoEdits() {
        folder.script("job.sh", "echo one\n")
        let document = open()
        folder.write("job.sh", "echo from another editor\n")
        document.diskChanged()
        #expect(document.text == "echo from another editor\n")
        #expect(document.conflict == nil)
        #expect(!document.isDirty)
    }

    @Test func anOutsideChangeWithUnsavedEditsAsksAndKeepsTheEdits() throws {
        folder.script("job.sh", "echo one\n")
        let document = open()
        document.text = "echo mine\n"
        folder.write("job.sh", "echo theirs\n")
        document.diskChanged()
        #expect(document.conflict == .changedOnDisk)
        #expect(document.text == "echo mine\n")
        // Save and Revert wait for a decision.
        #expect(!document.canSave && !document.canRevert)
        try document.save()
        #expect(folder.read("job.sh") == "echo theirs\n")

        document.keepMine()
        #expect(document.conflict == nil)
        #expect(document.text == "echo mine\n")
        #expect(document.isDirty && document.canSave)
        // Revert now means "back to what is on disk".
        #expect(document.savedText == "echo theirs\n")
        try document.save()
        #expect(folder.read("job.sh") == "echo mine\n")
        #expect(!document.isDirty)
    }

    @Test func choosingTheDiskVersionDropsTheEdits() {
        folder.script("job.sh", "echo one\n")
        let document = open()
        document.text = "echo mine\n"
        folder.write("job.sh", "echo theirs\n")
        document.diskChanged()
        document.useDiskVersion()
        #expect(document.conflict == nil)
        #expect(document.text == "echo theirs\n")
        #expect(!document.isDirty)
    }

    @Test func aConflictGoesAwayIfTheOtherVersionIsWithdrawnOrMatches() {
        folder.script("job.sh", "echo one\n")
        let document = open()
        document.text = "echo mine\n"
        folder.write("job.sh", "echo theirs\n")
        document.diskChanged()
        #expect(document.conflict == .changedOnDisk)
        // The other app puts the old version back.
        folder.write("job.sh", "echo one\n")
        document.diskChanged()
        #expect(document.conflict == nil && document.isDirty)
        // The other app saves exactly what is in the editor.
        folder.write("job.sh", "echo mine\n")
        document.diskChanged()
        #expect(document.conflict == nil && !document.isDirty)
    }

    @Test func aDeletedFileCanBeSavedBack() throws {
        folder.script("job.sh", "echo one\n")
        let document = open()
        try FileManager.default.removeItem(at: document.url)
        document.diskChanged()
        #expect(document.conflict == .missing)
        #expect(document.text == "echo one\n")
        #expect(document.canSave)
        try document.save()
        #expect(document.conflict == nil)
        #expect(folder.read("job.sh") == "echo one\n")
        #expect(mode("job.sh") == 0o755)
    }

    @Test func aPathWithNoFileYetStartsEmptyAndSavingCreatesAnExecutableFile() throws {
        let document = open("new/fresh.sh")
        #expect(!document.exists && document.conflict == nil)
        #expect(document.text.isEmpty && document.canSave)
        document.diskChanged()
        #expect(document.conflict == nil)
        document.text = "#!/bin/sh\necho hello\n"
        try document.save()
        #expect(folder.read("new/fresh.sh") == "#!/bin/sh\necho hello\n")
        #expect(mode("new/fresh.sh") == 0o755)
        #expect(document.exists)
    }

    @Test func aFileThatIsNotTextIsNotEditable() throws {
        try Data([0xFF, 0xFE, 0x00, 0xD8]).write(to: folder.url.appendingPathComponent("tool"))
        let document = open("tool")
        #expect(!document.isEditable)
        #expect(document.unreadable == "The file is not plain text.")
        #expect(!document.canSave)
    }

    @Test func savingThroughASymlinkKeepsTheLink() throws {
        folder.script("real.sh", "echo one\n")
        try FileManager.default.createSymbolicLink(at: folder.url.appendingPathComponent("link.sh"), withDestinationURL: folder.url.appendingPathComponent("real.sh"))
        let document = open("link.sh")
        document.text = "echo two\n"
        try document.save()
        #expect(folder.read("real.sh") == "echo two\n")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: folder.url.appendingPathComponent("link.sh").path)) != nil)
    }

    @Test func watchingNoticesOutsideChanges() async {
        folder.script("job.sh", "echo one\n")
        let document = open()
        document.startWatching()
        defer { document.stopWatching() }
        try? await Task.sleep(for: .milliseconds(300))
        folder.write("job.sh", "echo outside\n")
        #expect(await eventually { document.text == "echo outside\n" })
        document.text = "echo mine\n"
        folder.write("job.sh", "echo outside again\n")
        #expect(await eventually { document.conflict == .changedOnDisk })
        #expect(document.text == "echo mine\n")
    }
}

@Suite struct HighlighterTests {
    func kinds(_ text: String, _ language: ScriptLanguage) -> [String] {
        let source = text as NSString
        return Highlighter.tokens(in: text, language: language).map { "\($0.kind):\(source.substring(with: $0.range))" }
    }

    @Test func shell() {
        #expect(kinds("# note\nif [ \"$used\" -ge 90 ]; then\n  echo 'done $x' # tail\nfi\n", .shell) == [
            "comment:# note", "keyword:if", "string:\"", "variable:$used", "string:\"", "number:90", "keyword:then",
            "keyword:echo", "string:'done $x'", "comment:# tail", "keyword:fi",
        ])
        // "#" inside a word or after "$" is not a comment.
        #expect(kinds("echo $# ${#list[@]} a#b\n", .shell) == ["keyword:echo", "variable:$#", "variable:${#list[@]}"])
        // Keywords only count as whole words in command position.
        #expect(kinds("x=$(date) for=1 ./do --done\n", .shell) == ["number:1"])
        #expect(kinds("echo \"cost: 5$ ok\"\n", .shell) == ["keyword:echo", "string:\"cost: 5", "string:$ ok\""])
        #expect(kinds("echo \"${HOME}/bin\" $1 $?\n", .shell) == ["keyword:echo", "string:\"", "variable:${HOME}", "string:/bin\"", "variable:$1", "variable:$?"])
    }

    @Test func python() {
        #expect(kinds("def main():\n    \"\"\"Doc\n    string\"\"\"\n    return 42  # answer\n", .python) == [
            "keyword:def", "string:\"\"\"Doc\n    string\"\"\"", "keyword:return", "number:42", "comment:# answer",
        ])
        // An unterminated string stops at the end of its line.
        #expect(kinds("x = 'oops\nimport os\n", .python) == ["string:'oops", "keyword:import"])
    }

    @Test func rubyAndJavaScript() {
        #expect(kinds("def hi\n  puts @name if $debug # x\nend\n", .ruby) == ["keyword:def", "variable:@name", "keyword:if", "variable:$debug", "comment:# x", "keyword:end"])
        #expect(kinds("// c\nconst a = `x ${y} z`; /* b\n */ return 1.5\n", .javascript) == [
            "comment:// c", "keyword:const", "string:`x ", "variable:${y}", "string: z`", "comment:/* b\n */", "keyword:return", "number:1.5",
        ])
        // "#" is not a comment in JavaScript.
        #expect(kinds("a #b\n", .javascript) == [])
    }

    @Test func rangesCountUTF16UnitsSoTheyLineUpAfterEmoji() {
        let text = "echo '😀' # ✓\n"
        let tokens = Highlighter.tokens(in: text, language: .shell)
        #expect(tokens.map { (text as NSString).substring(with: $0.range) } == ["echo", "'😀'", "# ✓"])
    }

    @Test func plainTextHasNoTokens() {
        #expect(Highlighter.tokens(in: "if then # x", language: .plain).isEmpty)
    }

    @Test func detection() {
        #expect(ScriptLanguage.detect(text: "#!/bin/bash\n", fileName: "job") == .shell)
        #expect(ScriptLanguage.detect(text: "#!/usr/bin/env python3\n", fileName: "job.sh") == .python)
        #expect(ScriptLanguage.detect(text: "#!/usr/bin/env -S node --no-warnings\n", fileName: "x") == .javascript)
        #expect(ScriptLanguage.detect(text: "puts 1\n", fileName: "tool.rb") == .ruby)
        #expect(ScriptLanguage.detect(text: "hello\n", fileName: "notes.txt") == .plain)
        #expect(ScriptLanguage.detect(text: "", fileName: "new.sh") == .shell)
        #expect(ScriptLanguage.displayName(text: "#!/bin/bash\n", fileName: "a.sh") == "Bash")
        #expect(ScriptLanguage.displayName(text: "#!/bin/zsh\n", fileName: "a") == "Zsh")
        #expect(ScriptLanguage.displayName(text: "echo\n", fileName: "a.sh") == "Shell")
        #expect(ScriptLanguage.displayName(text: "#!/usr/bin/env python3\n", fileName: "a") == "Python")
        #expect(ScriptLanguage.displayName(text: "x", fileName: "a") == "Plain text")
    }
}

@MainActor
@Suite struct AppSettingsTests {
    @Test func valuesAreStoredAndReadBack() {
        // Named by a path, the store's file is kept there and goes with the folder.
        let folder = TempFolder()
        let name = folder.url.appendingPathComponent("prefs").path
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.showMenuBarIcon && settings.editorFontSize == 12 && settings.editorTabWidth == 4)
        #expect(!settings.editorWrapsLines && settings.editorShowsLineNumbers && settings.editorAppearance == .system)
        #expect(settings.externalEditorURL == nil)

        settings.showMenuBarIcon = false
        settings.editorFontSize = 14
        settings.editorTabWidth = 2
        settings.editorWrapsLines = true
        settings.editorShowsLineNumbers = false
        settings.editorAppearance = .dark
        settings.externalEditorPath = "/Applications/Xcode.app"

        let again = AppSettings(defaults: defaults)
        #expect(!again.showMenuBarIcon && again.editorFontSize == 14 && again.editorTabWidth == 2)
        #expect(again.editorWrapsLines && !again.editorShowsLineNumbers && again.editorAppearance == .dark)
        #expect(again.externalEditorURL?.path == "/Applications/Xcode.app")
    }

    /// Another copy of Scheduler changed the preferences: this one reads them again.
    @Test func reloadPicksUpWhatAnotherCopyStored() {
        // Named by a path, the store's file is kept there and goes with the folder.
        let folder = TempFolder()
        let name = folder.url.appendingPathComponent("prefs").path
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let mine = AppSettings(defaults: defaults), theirs = AppSettings(defaults: UserDefaults(suiteName: name)!)

        theirs.editorTabWidth = 8
        theirs.editorWrapsLines = true
        theirs.mcpEnabled = true
        theirs.mcpPort = 4567
        theirs.collapsedGroups = ["nightly"]
        theirs.externalEditorPath = "/Applications/Xcode.app"
        #expect(mine.editorTabWidth == 4 && !mine.mcpEnabled)

        // Only what differs is touched, so only that is redrawn.
        nonisolated(unsafe) var touched: [String] = []
        withObservationTracking { _ = mine.editorFontSize } onChange: { touched.append("font size") }
        withObservationTracking { _ = mine.editorTabWidth } onChange: { touched.append("tab width") }
        mine.reload()
        #expect(mine.editorTabWidth == 8 && mine.editorWrapsLines && mine.mcpEnabled && mine.mcpPort == 4567)
        #expect(mine.collapsedGroups == ["nightly"] && mine.externalEditorPath == "/Applications/Xcode.app")
        #expect(mine.editorFontSize == 12 && mine.editorShowsLineNumbers)
        #expect(touched == ["tab width"])

        // Reading again changes nothing, and nothing read is lost by it.
        mine.reload()
        #expect(AppSettings(defaults: defaults).editorTabWidth == 8)
    }
}
