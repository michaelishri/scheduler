import Foundation
import Testing
@testable import SchedulerTUI

@Suite struct FieldTests {
    @Test func typingInALine() {
        var field = LineField("backup")
        #expect(field.text == "backup" && field.cursor == 6)
        field.key("s")
        field.key(KeyPress(.home))
        field.insert("Nightly ")
        #expect(field.text == "Nightly backups" && field.cursor == 8)
        field.key(KeyPress(.end))
        field.key(KeyPress(.backspace))
        field.key(KeyPress(.left))
        field.key(KeyPress(.delete))
        #expect(field.text == "Nightly backu" && field.cursor == 13)
        // A line is one line: a paste with line breaks goes in as spaces, and nothing unseen goes in.
        field.key(KeyPress(.end))
        field.insert(" of\tthe\nNAS\u{1B}\u{7}")
        #expect(field.text == "Nightly backu of the NAS")
        // By words, and to either end.
        field.key(KeyPress(.left, .alt))
        #expect(field.cursor == 21)
        field.key(.control("w"))
        #expect(field.text == "Nightly backu of NAS" && field.cursor == 17)
        field.key(.control("a"))
        field.key(KeyPress(.right, .control))
        #expect(field.cursor == 7)
        field.key(.control("k"))
        #expect(field.text == "Nightly")
        field.key(.control("u"))
        #expect(field.text.isEmpty && field.cursor == 0)
        // Nothing to delete is not an error; keys it has no use for are left for others.
        field.key(KeyPress(.backspace))
        field.key(KeyPress(.delete))
        #expect(!field.key(KeyPress(.enter)) && !field.key(KeyPress(.up)) && !field.key(.control("s")))
        // Characters of several code points count as one.
        field.insert("é👨‍👩‍👧日")
        #expect(field.cursor == 3)
        field.key(KeyPress(.backspace))
        field.key(KeyPress(.backspace))
        #expect(field.text == "é")
    }

    @Test func aLongLineShowsThePartAroundTheCursor() {
        var field = LineField("/Users/someone/scripts/renew-certificates.sh")
        // At the end: the tail shows, with a cell left for the cursor.
        var shown = field.window(width: 20)
        #expect(shown.text == "new-certificates.sh" && shown.cursorCell == 19 && shown.first == 25)
        field.key(KeyPress(.home))
        shown = field.window(width: 20)
        #expect(shown.text == "/Users/someone/scrip" && shown.cursorCell == 0)
        // A click puts the cursor on the character under it, counted in cells.
        field.click(cell: 7, width: 20)
        #expect(field.cursor == 7)
        var wide = LineField("日本語 scripts")
        wide.click(cell: 4, width: 20)
        #expect(wide.cursor == 2)
        wide.click(cell: 99, width: 20)
        #expect(wide.cursor == 11)
        #expect(wide.window(width: 5).text == "ipts" && wide.window(width: 5).cursorCell == 4)
        #expect(LineField("abc").window(width: 0).text.isEmpty)
    }

    @Test func pathsAreFinishedAsAShellFinishesThem() throws {
        let folder = URL(fileURLWithPath: "/private/tmp/sched-tui-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("scripts/tools"), withIntermediateDirectories: true)
        for name in ["scripts/renew-certs.sh", "scripts/reload-proxy.sh", "scripts/Backup.sh", "scripts/.hidden.sh", "notes.txt"] {
            try "".write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let base = folder.path
        // As far as the names agree, then no further.
        #expect(PathCompletion.complete("\(base)/scripts/re") == nil)
        #expect(PathCompletion.complete("\(base)/scripts/ren") == "\(base)/scripts/renew-certs.sh")
        #expect(PathCompletion.complete("\(base)/scripts/rel") == "\(base)/scripts/reload-proxy.sh")
        #expect(PathCompletion.complete("\(base)/sc") == "\(base)/scripts/")
        #expect(PathCompletion.complete("\(base)/scripts/t") == "\(base)/scripts/tools/")
        #expect(PathCompletion.complete("\(base)/n") == "\(base)/notes.txt")
        // Capitals are forgiven when nothing matches exactly; hidden files only by name.
        #expect(PathCompletion.complete("\(base)/scripts/b") == "\(base)/scripts/Backup.sh")
        #expect(PathCompletion.complete("\(base)/scripts/.h") == "\(base)/scripts/.hidden.sh")
        // Nothing to add, nothing there, not a path.
        #expect(PathCompletion.complete("\(base)/scripts/renew-certs.sh") == nil)
        #expect(PathCompletion.complete("\(base)/scripts/zzz") == nil)
        #expect(PathCompletion.complete("\(base)/nowhere/x") == nil)
        #expect(PathCompletion.complete("scripts") == nil && PathCompletion.complete("") == nil)
        // The home folder keeps its short name.
        #expect(PathCompletion.complete("~", home: folder) == "~/")
        #expect(PathCompletion.complete("~/sc", home: folder) == "~/scripts/")
        #expect(PathCompletion.complete("~/scripts/ren", home: folder) == "~/scripts/renew-certs.sh")
    }
}
