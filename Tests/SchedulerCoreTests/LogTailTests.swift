import Foundation
import Testing
@testable import SchedulerCore

@MainActor
@Suite struct LogTailTests {
    let folder = TempFolder()

    private func writer(_ name: String) throws -> FileHandle {
        let url = folder.url.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return try FileHandle(forWritingTo: url)
    }

    @Test func aFinishedLogIsReadWhole() {
        folder.write("run.log", "one\ntwo\nthree\n")
        let tail = LogTail(url: folder.url.appendingPathComponent("run.log"))
        #expect(tail.text.isEmpty && !tail.isOpen)
        tail.start()
        // What is there is read at once, without waiting for anything.
        #expect(tail.text == "one\ntwo\nthree\n" && tail.isOpen)
        tail.finish()
        #expect(tail.text == "one\ntwo\nthree\n")
    }

    @Test func aGrowingLogIsFollowed() async throws {
        let handle = try writer("run.log")
        let tail = LogTail(url: folder.url.appendingPathComponent("run.log"))
        var pieces: [String] = []
        tail.onAppend = { pieces.append($0) }
        tail.start()
        #expect(tail.text.isEmpty && tail.isOpen)

        try handle.write(contentsOf: Data("first\n".utf8))
        #expect(await eventually { tail.text == "first\n" })
        try handle.write(contentsOf: Data("second\n".utf8))
        #expect(await eventually { tail.text == "first\nsecond\n" })
        // Told of the change, not found by the slow look: well within its half second.
        let began = Date()
        try handle.write(contentsOf: Data("third\n".utf8))
        #expect(await eventually { tail.text.hasSuffix("third\n") })
        #expect(Date().timeIntervalSince(began) < 0.3)
        #expect(pieces.joined() == tail.text && pieces.count == 3)
    }

    @Test func aCharacterSplitAcrossTwoWritesIsNotBroken() async throws {
        let handle = try writer("run.log")
        let tail = LogTail(url: folder.url.appendingPathComponent("run.log"))
        tail.start()
        let bytes = Array("café ✓ done".utf8)
        // Cut inside the three bytes of the tick.
        let cut = bytes.firstIndex(of: 0xE2)! + 1
        try handle.write(contentsOf: Data(bytes[..<cut]))
        #expect(await eventually { tail.text == "café " })
        try handle.write(contentsOf: Data(bytes[cut...]))
        #expect(await eventually { tail.text == "café ✓ done" })

        // A log that ends in half a character still ends.
        try handle.write(contentsOf: Data([0xE2, 0x9C]))
        tail.finish()
        #expect(tail.text == "café ✓ done\u{FFFD}")
    }

    @Test func aLogThatAppearsLaterIsPickedUp() async throws {
        let tail = LogTail(url: folder.url.appendingPathComponent("late.log"))
        tail.start()
        #expect(!tail.isOpen && tail.text.isEmpty)
        folder.write("late.log", "here now\n")
        #expect(await eventually { tail.text == "here now\n" })
        #expect(tail.isOpen)
        tail.stop()
    }

    @Test func aLogThatNeverExistsIsEmpty() {
        let tail = LogTail(url: folder.url.appendingPathComponent("missing.log"))
        tail.start()
        tail.readNow()
        tail.finish()
        #expect(tail.text.isEmpty && !tail.isOpen)
    }

    @Test func outputWrittenByAnotherProgramIsFollowed() async throws {
        let url = folder.url.appendingPathComponent("run.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let tail = LogTail(url: url)
        tail.start()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf 'one\\n' >> \"$0\"; sleep 0.3; printf 'two\\n' >> \"$0\"", url.path]
        try process.run()
        #expect(await eventually { tail.text == "one\n" })
        #expect(await eventually { tail.text == "one\ntwo\n" })
        process.waitUntilExit()
    }

    @Test func afterStopNothingMoreIsRead() async throws {
        let handle = try writer("run.log")
        let tail = LogTail(url: folder.url.appendingPathComponent("run.log"))
        tail.start()
        try handle.write(contentsOf: Data("kept\n".utf8))
        #expect(await eventually { tail.text == "kept\n" })
        tail.stop()
        try handle.write(contentsOf: Data("not read\n".utf8))
        try await Task.sleep(for: .milliseconds(700))
        #expect(tail.text == "kept\n")
        // Unless asked.
        tail.readNow()
        #expect(tail.text == "kept\nnot read\n")
        tail.stop()
    }

    @Test func aLargeLogIsReadInFull() {
        let line = String(repeating: "x", count: 99) + "\n"
        let text = String(repeating: line, count: 20_000)
        folder.write("big.log", text)
        let tail = LogTail(url: folder.url.appendingPathComponent("big.log"))
        tail.start()
        #expect(tail.text.utf8.count == 2_000_000 && tail.text == text)
        tail.stop()
    }
}
