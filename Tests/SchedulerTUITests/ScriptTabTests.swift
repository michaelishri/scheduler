import Foundation
import SchedulerControl
import SchedulerCore
import Testing
@testable import SchedulerTUI

/// Text on one line with single spaces, as it reads when the screen wrapped it.
func flowed(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

@MainActor
@Suite(.serialized) struct ScriptTabTests {
    static let script = "#!/bin/sh\n# Says hello\nname=\"world\"\nif [ -n \"$name\" ]; then\n\techo \"hello $name\" 42\nfi\n"

    /// The Script tab of the job that is shown, once its script has been read.
    private func opened(_ app: TUIApp, _ width: Int = 100, _ height: Int = 30) async -> Frame {
        app.press("3")
        _ = app.render(width: width, height: height)
        // The script is read just after the first drawing that needs it.
        if app.model.selectedEntry?.job.scriptURL != nil { _ = await eventually { app.model.currentDocument != nil } }
        return app.render(width: width, height: height)
    }

    @Test func readingAndTyping() async throws {
        let folder = Folder()
        folder.job("alpha", Self.script)
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        var copied: [String] = []
        app.copyText = { copied.append($0) }
        var frame = await opened(app)
        save(frame, "30-script-100x30")
        let document = try #require(app.model.currentDocument)
        var pane = mainPane(frame)
        #expect(pane.contains("Shell · 6 lines") && pane.contains("● Saved"))
        #expect(pane.contains(" 1  #!/bin/sh") && pane.contains(" 6  fi") && !pane.contains(" 7  "))
        #expect(flowed(pane).contains("Save writes the script file. Runs always use the saved version, so a half-finished edit never runs."))
        #expect(frame.lines[29].contains("⏎ edit") && !frame.lines[29].contains("Ctrl-S"))
        // The colours of the app's editor.
        let first = try #require(frame.find("#!/bin/sh"))
        let comment = try #require(frame.find("# Says hello"))
        #expect(frame.style(at: comment).foreground == Palette.dark.secondary && frame.style(at: comment).italic)
        #expect(frame.style(at: try #require(frame.find("if ["))).foreground == Color(hex: 0xC9A5F7))
        #expect(frame.style(at: try #require(frame.find("\"world\""))).foreground == Color(hex: 0x8DDB8C))
        #expect(frame.style(at: try #require(frame.find("42"))).foreground == Palette.dark.text)
        #expect(frame.style(at: try #require(frame.find("name="))).foreground == Palette.dark.text)
        // A tab takes the cells up to the next stop.
        #expect(try #require(frame.find("echo \"hello")).x == first.x + 4)
        // With nothing to save or take back, the two buttons are not on offer.
        #expect(frame.style(at: try #require(frame.find(" Revert "))).foreground == Palette.dark.faint)
        #expect(frame.cursor == nil)

        // Return starts typing, at the start. What is typed is text, not commands.
        app.press(KeyPress(.enter))
        frame = app.render(width: 100, height: 30)
        #expect(frame.cursor == first && frame.lines[29].contains("Ctrl-S save") && frame.lines[29].contains("Esc done"))
        app.press(KeyPress(.end, .control))
        app.type("echo rerun")
        frame = app.render(width: 100, height: 30)
        pane = mainPane(frame)
        #expect(document.text == Self.script + "echo rerun" && folder.read("alpha.sh") == Self.script)
        #expect(app.model.session?.isRunning("alpha") == false && app.model.tab == .script)
        #expect(pane.contains("Shell · 7 lines") && pane.contains("● Edited") && pane.contains(" 7  echo rerun"))
        let typed = try #require(frame.find("echo rerun"))
        #expect(frame.cursor == Point(typed.x + 10, typed.y))
        // Undo takes it back, a word or so at a time, and redo brings it again.
        var undone = 0
        while document.isDirty, undone < 12 {
            app.press(.control("z"))
            undone += 1
        }
        #expect(document.text == Self.script && undone <= 3)
        #expect(mainPane(app.render(width: 100, height: 30)).contains("● Saved"))
        for _ in 0..<undone { app.press(.control("y")) }
        #expect(document.text == Self.script + "echo rerun")
        // Saving writes the file and says so.
        app.press(.control("s"))
        frame = app.render(width: 100, height: 30)
        #expect(folder.read("alpha.sh") == Self.script + "echo rerun" && mainPane(frame).contains("● Saved"))
        #expect(frame.lines[29].hasSuffix("Saved alpha.sh"))

        // Shift with the arrows selects; Ctrl-C copies and does not quit.
        var quits = 0
        app.onQuit = { quits += 1 }
        for _ in 0..<5 { app.press(KeyPress(.left, .shift)) }
        frame = app.render(width: 100, height: 30)
        let word = try #require(frame.find("rerun"))
        #expect(frame.style(at: word).background == Palette.dark.selection && frame.style(at: Point(word.x - 2, word.y)).background != Palette.dark.selection)
        app.press(.control("c"))
        #expect(copied == ["rerun"] && quits == 0)
        app.press(.control("x"))
        #expect(copied == ["rerun", "rerun"] && document.text == Self.script + "echo ")
        app.pasteText = { "again" }
        app.press(.control("v"))
        app.handle(.paste(" and\nagain"))
        #expect(document.text == Self.script + "echo again and\nagain")
        // A new line keeps the indentation; Tab goes to the next stop, Shift-Tab takes a step back.
        app.press(KeyPress(.home, .control), KeyPress(.down), KeyPress(.down), KeyPress(.down), KeyPress(.down), KeyPress(.end), KeyPress(.enter))
        app.type("x")
        #expect(document.text.contains("42\n\tx\nfi\n"))
        app.press(KeyPress(.tab))
        #expect(document.text.contains("42\n\tx   \nfi\n"))
        app.press(KeyPress(.tab, .shift))
        #expect(document.text.contains("42\nx   \nfi\n"))
        // By words, to the ends of the line, and deleting.
        app.press(KeyPress(.home), KeyPress(.delete), KeyPress(.backspace))
        #expect(document.text.contains("42   \nfi\n"))
        app.press(.control("k"))
        #expect(document.text.contains("\" 42\nfi\n"))
        app.press(KeyPress(.left, .alt), KeyPress(.backspace, .alt))
        #expect(document.text.components(separatedBy: "\n")[4] == "\techo \"hello $name42")

        // Escape stops typing; the keys are commands again, and X asks before throwing the edits away.
        app.press(KeyPress(.escape))
        frame = app.render(width: 100, height: 30)
        #expect(frame.cursor == nil && frame.lines[29].contains("⏎ edit") && frame.lines[29].contains("Ctrl-S save") && frame.lines[29].contains("X revert"))
        app.press("X")
        frame = app.render(width: 100, height: 30)
        save(frame, "31-revert-100x30")
        #expect(dialog(frame) == "Revert alpha.sh? This throws away the edits and goes back to the saved script. Cancel Revert")
        app.press(KeyPress(.enter))
        #expect(document.isDirty)
        app.press("X", KeyPress(.right), KeyPress(.enter))
        #expect(!document.isDirty && document.text == Self.script + "echo rerun")
        // The buttons do the same with the mouse.
        app.press(KeyPress(.enter), KeyPress(.home, .control))
        app.type("# ")
        frame = app.render(width: 100, height: 30)
        #expect(frame.style(at: try #require(frame.find(" Save "))).background == Palette.dark.accent)
        #expect(app.click(" Save ", in: frame, offset: 1))
        #expect(folder.read("alpha.sh") == "# " + Self.script + "echo rerun")
        // Ctrl-S saves from the other tabs too.
        app.type("!")
        app.press(KeyPress(.escape), "1", .control("s"))
        #expect(folder.read("alpha.sh") == "# !" + Self.script + "echo rerun")
    }

    @Test func whenTheFileChangesUnderIt() async throws {
        let folder = Folder()
        folder.job("alpha", Self.script)
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        var frame = await opened(app)
        let document = try #require(app.model.currentDocument)
        // No edits here: the new version is simply shown.
        folder.write("alpha.sh", "echo one\n")
        app.press(.control("r"))
        frame = app.render(width: 100, height: 30)
        #expect(document.text == "echo one\n" && mainPane(frame).contains(" 1  echo one") && !mainPane(frame).contains("changed on disk"))

        // Edits here and a different version there: both are kept until one is picked.
        app.press(KeyPress(.enter))
        app.type("# mine\n")
        app.press(KeyPress(.escape))
        folder.write("alpha.sh", "echo two\n")
        app.press(.control("r"))
        frame = app.render(width: 100, height: 30)
        save(frame, "32-changed-on-disk-100x30")
        var pane = mainPane(frame)
        #expect(document.conflict == .changedOnDisk && pane.contains("! alpha.sh changed on disk"))
        #expect(flowed(pane).contains("Another app saved this file while you were editing. Your unsaved edits are still here."))
        #expect(pane.contains("Keep my edits (m)") && pane.contains("Use version on disk (v)") && pane.contains(" 1  # mine"))
        #expect(frame.style(at: try #require(frame.find("! alpha.sh"))).foreground == Palette.dark.run)
        // Saving waits for the choice.
        #expect(frame.style(at: try #require(frame.find(" Save "))).foreground == Palette.dark.faint)
        app.press(.control("s"))
        #expect(folder.read("alpha.sh") == "echo two\n")
        app.press("m")
        frame = app.render(width: 100, height: 30)
        #expect(document.conflict == nil && document.isDirty && !mainPane(frame).contains("changed on disk"))
        app.press(.control("s"))
        #expect(folder.read("alpha.sh") == "# mine\necho one\n")
        // The other choice, by the mouse this time.
        app.press(KeyPress(.enter))
        app.type("# more\n")
        folder.write("alpha.sh", "echo three\n")
        app.model.refreshFromDisk()
        frame = app.render(width: 100, height: 30)
        #expect(app.click("Use version on disk", in: frame))
        frame = app.render(width: 100, height: 30)
        #expect(document.text == "echo three\n" && !document.isDirty && mainPane(frame).contains(" 1  echo three"))
        #expect(!mainPane(frame).contains("# more"))

        // The file is gone: it says so, and Save puts it back.
        app.press(KeyPress(.escape))
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("alpha.sh"))
        app.press(.control("r"))
        frame = app.render(width: 100, height: 30)
        save(frame, "33-missing-100x30")
        pane = mainPane(frame)
        #expect(document.conflict == .missing && pane.contains("! alpha.sh is missing") && pane.contains("● Not saved yet"))
        #expect(flowed(pane).contains("The file was moved or deleted. Save puts it back with the text shown here. Until then, runs of this job fail."))
        #expect(!pane.contains("Keep my edits") && frame.lines[29].contains("Ctrl-S save"))
        app.press(.control("s"))
        frame = app.render(width: 100, height: 30)
        #expect(folder.read("alpha.sh") == "echo three\n" && document.conflict == nil && mainPane(frame).contains("● Saved"))
    }

    @Test func aLongScript() async throws {
        let folder = Folder()
        let lines = (1...200).map { $0 % 25 == 0 ? "echo \($0) " + String(repeating: "long ", count: 40) + "end\($0)" : "echo \($0)" }
        folder.job("alpha", lines.joined(separator: "\n") + "\n")
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        app.settings.editorWrapsLines = false
        app.settings.editorShowsLineNumbers = true
        var frame = await opened(app)
        save(frame, "34-long-script-100x30")
        var pane = mainPane(frame)
        // Three digits of line numbers; the mark at the edge says the top is in view.
        #expect(pane.contains("Shell · 200 lines") && pane.contains("   1  echo 1") && pane.contains("  12  echo 12") && pane.contains("▐"))
        #expect(frame.lines.allSatisfy { Cells.width(of: $0) <= 100 })
        // Not typing: the keys scroll, and so does the wheel.
        app.press("j", "j", KeyPress(.down))
        frame = app.render(width: 100, height: 30)
        #expect(!mainPane(frame).contains("   3  echo 3") && mainPane(frame).contains("   4  echo 4"))
        app.press(KeyPress(.pageDown))
        frame = app.render(width: 100, height: 30)
        #expect(!mainPane(frame).contains("  12  echo 12"))
        let middle = try #require(frame.find("echo"))
        app.handle(.mouse(Mouse(.wheelUp, .none, at: middle)))
        app.handle(.mouse(Mouse(.wheelUp, .none, at: middle)))
        app.press("k", KeyPress(.pageUp), KeyPress(.pageUp))
        frame = app.render(width: 100, height: 30)
        #expect(mainPane(frame).contains("   1  echo 1"))

        // Typing: the view follows the cursor, down to the end and back.
        app.press(KeyPress(.enter), KeyPress(.end, .control))
        frame = app.render(width: 100, height: 30)
        pane = mainPane(frame)
        #expect(pane.contains(" 200  echo 200") && pane.contains(" 201") && !pane.contains("   1  echo 1"))
        var cursor = try #require(frame.cursor)
        #expect(frame.lines[cursor.y].contains(" 201") && cursor.y < 29)
        app.press(KeyPress(.pageUp), KeyPress(.pageUp), KeyPress(.pageUp))
        frame = app.render(width: 100, height: 30)
        cursor = try #require(frame.cursor)
        #expect(!mainPane(frame).contains(" 200  echo 200") && frame.lines[cursor.y].contains("echo"))
        app.press(KeyPress(.home, .control))
        frame = app.render(width: 100, height: 30)
        #expect(mainPane(frame).contains("   1  echo 1") && frame.cursor == frame.find("echo 1"))
        // A line longer than the pane, not wrapped: the view moves sideways to the cursor and back.
        for _ in 0..<24 { app.press(KeyPress(.down)) }
        app.press(KeyPress(.end))
        frame = app.render(width: 100, height: 30)
        cursor = try #require(frame.cursor)
        #expect(frame.lines[cursor.y].contains("long end25") && !frame.lines[cursor.y].contains("echo 25"))
        #expect(frame.lines.allSatisfy { Cells.width(of: $0) <= 100 })
        app.press(KeyPress(.home))
        frame = app.render(width: 100, height: 30)
        #expect(mainPane(frame).contains("  25  echo 25 long"))

        // Wrapped: the long line takes several rows, numbered once, and End stays on screen.
        app.settings.editorWrapsLines = true
        app.press(KeyPress(.end))
        frame = app.render(width: 100, height: 30)
        save(frame, "35-long-script-wrapped-100x30")
        pane = mainPane(frame)
        cursor = try #require(frame.cursor)
        #expect(pane.contains("  25  echo 25 long") && frame.lines[cursor.y].contains("end25") && !frame.lines[cursor.y].contains("  25  "))
        #expect(frame.lines.allSatisfy { Cells.width(of: $0) <= 100 })
        let numbered = frame.lines.indices.filter { frame.lines[$0].contains("  25  ") }
        #expect(numbered.count == 1 && numbered[0] < cursor.y)
        // Up and down move by rows of a wrapped line.
        app.press(KeyPress(.up))
        frame = app.render(width: 100, height: 30)
        #expect(try #require(frame.cursor).y == cursor.y - 1 && app.model.currentDocument?.text.hasPrefix("echo 1\n") == true)
        // Without line numbers the text starts at the pane's edge.
        app.settings.editorShowsLineNumbers = false
        app.press(KeyPress(.home, .control))
        frame = app.render(width: 100, height: 30)
        #expect(!mainPane(frame).contains("   1  echo 1") && frame.cursor == frame.find("echo 1"))
        // Small and large: nothing runs over the edge, and the cursor is on screen.
        for (width, height) in [(60, 14), (80, 24), (120, 40)] {
            app.press(KeyPress(.end, .control))
            let sized = app.render(width: width, height: height)
            save(sized, "36-long-script-\(width)x\(height)")
            let at = try #require(sized.cursor)
            #expect(sized.lines.allSatisfy { Cells.width(of: $0) <= width } && at.y < height - 1 && at.x < width)
            #expect(mainPane(sized).contains("end200"))
            // However narrow, the state of the edits and the four tabs stay readable.
            #expect(mainPane(sized).contains("● Saved") && mainPane(sized).contains("Script") && mainPane(sized).contains("Script   Config") && mainPane(sized).contains("Configuration") == (width >= 80))
        }
    }

    @Test func theMouseInTheEditor() async throws {
        let folder = Folder()
        folder.job("alpha", Self.script)
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        var copied: [String] = []
        app.copyText = { copied.append($0) }
        var frame = await opened(app)
        let document = try #require(app.model.currentDocument)
        // A click starts typing where it lands.
        let says = try #require(frame.find("Says"))
        app.handle(.mouse(Mouse(.press, .left, at: says)))
        app.handle(.mouse(Mouse(.release, .left, at: says)))
        frame = app.render(width: 100, height: 30)
        #expect(app.editing && app.focus == .detail && frame.cursor == says)
        app.type("It ")
        #expect(document.text.contains("# It Says hello\n"))
        // Dragging selects, across lines too.
        frame = app.render(width: 100, height: 30)
        let from = try #require(frame.find("hello"))
        let to = try #require(frame.find("\"world\""))
        app.handle(.mouse(Mouse(.press, .left, at: from)))
        app.handle(.mouse(Mouse(.drag, .left, at: Point(to.x + 1, to.y))))
        app.handle(.mouse(Mouse(.release, .left, at: Point(to.x + 1, to.y))))
        app.press(.control("c"))
        #expect(copied == ["hello\nname=\""])
        frame = app.render(width: 100, height: 30)
        #expect(frame.style(at: from).background == Palette.dark.selection && frame.style(at: to).background == Palette.dark.selection)
        #expect(frame.style(at: Point(to.x + 1, to.y)).background != Palette.dark.selection)
        // Two clicks select the word; typing replaces it.
        let world = Point(to.x + 3, to.y)
        for _ in 0..<2 {
            app.handle(.mouse(Mouse(.press, .left, at: world)))
            app.handle(.mouse(Mouse(.release, .left, at: world)))
        }
        app.press(.control("c"))
        #expect(copied.last == "world")
        app.type("you")
        #expect(document.text.contains("name=\"you\"\n"))
        // Shift and a click stretch the selection to there.
        frame = app.render(width: 100, height: 30)
        let sixth = try #require(frame.find(" 6  fi"))
        let fi = Point(sixth.x + 4, sixth.y)
        app.handle(.mouse(Mouse(.press, .left, at: Point(fi.x + 2, fi.y), modifiers: .shift)))
        app.handle(.mouse(Mouse(.release, .left, at: Point(fi.x + 2, fi.y), modifiers: .shift)))
        app.press(.control("c"))
        #expect(copied.last == "\"\nif [ -n \"$name\" ]; then\n\techo \"hello $name\" 42\nfi")
        // A click below the last line goes to the end of the text; one past a line's end, to that end.
        app.handle(.mouse(Mouse(.press, .left, at: Point(fi.x + 30, fi.y + 5))))
        app.handle(.mouse(Mouse(.release, .left, at: Point(fi.x + 30, fi.y + 5))))
        app.type("# end")
        #expect(document.text.hasSuffix("fi\n# end"))
        app.handle(.mouse(Mouse(.press, .left, at: Point(fi.x + 30, fi.y))))
        app.handle(.mouse(Mouse(.release, .left, at: Point(fi.x + 30, fi.y))))
        app.type(" # done")
        #expect(document.text.hasSuffix("fi # done\n# end"))
        // A click in the sidebar leaves the editor: the keys are commands again.
        frame = app.render(width: 100, height: 30)
        #expect(app.click("● alpha", in: frame, offset: 2))
        app.press("4")
        #expect(app.model.tab == .configuration && document.text.hasSuffix("fi # done\n# end"))
    }

    @Test func scriptsThatAreNotThereOrNotText() async throws {
        let folder = Folder()
        folder.write("jobs/none.yaml", "name: A none\nrun: \"\"\n")
        folder.write("jobs/later.yaml", "name: B later\nrun: \(folder.url.path)/later.py\n")
        folder.write("jobs/binary.yaml", "name: C binary\nrun: \(folder.url.path)/binary.bin\n")
        folder.write("jobs/folder.yaml", "name: D folder\nrun: \(folder.url.path)/jobs\n")
        try Data([0xFF, 0xFE, 0x00, 0xD8, 0x00]).write(to: folder.url.appendingPathComponent("binary.bin"))
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        let model = app.model

        // No script chosen: the way to choose one.
        model.show(.job("none"))
        var frame = await opened(app)
        save(frame, "37-no-script-100x30")
        var pane = mainPane(frame)
        #expect(pane.contains("No script chosen") && flowed(pane).contains("Choose the script this job runs on the Configuration tab."))
        #expect(app.click("Open Configuration", in: frame) && model.tab == .configuration)

        // A path with no file yet: write it here, and Save creates it.
        model.show(.job("later"))
        frame = await opened(app)
        pane = mainPane(frame)
        #expect(pane.contains("Empty script") && pane.contains("● Not saved yet") && !folder.exists("later.py"))
        app.press(KeyPress(.enter))
        app.type("import os")
        frame = app.render(width: 100, height: 30)
        #expect(mainPane(frame).contains("Python · 1 line ") && mainPane(frame).contains("● Edited"))
        #expect(frame.style(at: try #require(frame.find("import os"))).foreground == Color(hex: 0xC9A5F7))
        app.press(.control("s"), KeyPress(.escape))
        #expect(folder.read("later.py") == "import os")
        #expect(mainPane(app.render(width: 100, height: 30)).contains("● Saved"))

        // Not text, and not a file: said plainly, with the way out.
        var opened: [URL] = []
        app.openInEditor = { opened.append($0) }
        model.show(.job("binary"))
        frame = await self.opened(app)
        save(frame, "38-not-text-100x30")
        pane = mainPane(frame)
        #expect(pane.contains("This file cannot be edited here") && pane.contains("The file is not plain text.") && !pane.contains("● "))
        #expect(app.click("Open in editor", in: frame) && opened.map(\.lastPathComponent) == ["binary.bin"])
        // Return does not start typing into something that cannot be typed in.
        app.focus = .detail
        app.press(KeyPress(.enter))
        app.type("q")
        #expect(!app.editing)
        model.show(.job("folder"))
        frame = await self.opened(app)
        #expect(mainPane(frame).contains("This path is a folder, not a script."))
    }

    @Test func quittingWithUnsavedEdits() async throws {
        let folder = Folder()
        folder.job("alpha", Self.script)
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        var quits = 0
        app.onQuit = { quits += 1 }
        var frame = await opened(app)
        let document = try #require(app.model.currentDocument)
        app.press(KeyPress(.enter))
        app.type("q# mine\n")
        // q was text. Ctrl-Q asks to quit even while typing, and the edits come first.
        #expect(quits == 0 && document.text.hasPrefix("q# mine\n"))
        app.press(.control("q"))
        frame = app.render(width: 100, height: 30)
        save(frame, "39-quit-unsaved-100x30")
        #expect(quits == 0 && dialog(frame) == "Save the edits to alpha.sh? The edits are lost if you do not save them. Discard Edits Cancel Save")
        // Escape goes back to the script, with the edits.
        app.press(KeyPress(.escape))
        frame = app.render(width: 100, height: 30)
        #expect(quits == 0 && document.isDirty && dialog(frame).isEmpty)
        // Save: written, then it quits.
        app.press(KeyPress(.escape), "q")
        #expect(app.click("Cancel   Save", in: app.render(width: 100, height: 30), offset: 10))
        #expect(quits == 1 && folder.read("alpha.sh") == "q# mine\n" + Self.script)
        // Discard: the file stays as it was.
        app.press(KeyPress(.enter))
        app.type("more")
        app.press(KeyPress(.escape), "q")
        #expect(app.click("Discard Edits", in: app.render(width: 100, height: 30)))
        #expect(quits == 2 && folder.read("alpha.sh") == "q# mine\n" + Self.script && !document.isDirty)
    }
}
