import Foundation
import Testing
@testable import SchedulerMCP

/// The lines Settings offers to copy, one per client, for each way of connecting.
@Suite struct ClientSetupTests {
    static let path = "/Applications/Scheduler.app/Contents/MacOS/scheduler-mcp"

    @Test func throughTheCommandEachClientLaunchesIt() {
        let all = ClientSetup.all(route: .command, commandPath: Self.path, port: 47821, token: "abc123")
        #expect(all.map(\.client) == [.claudeCode, .codex, .openCode, .pi, .other])
        #expect(all.map(\.title) == ["Claude Code", "Codex", "OpenCode", "Pi", "Any other client: launch this command"])
        #expect(all.map(\.text) == [
            "claude mcp add scheduler -- \(Self.path)",
            "codex mcp add scheduler -- \(Self.path)",
            "opencode mcp add --global scheduler -- \(Self.path)",
            "pi mcp add scheduler -- \(Self.path)",
            Self.path,
        ])
        // The command needs no token, so none of these carries it.
        #expect(all.allSatisfy { !$0.text.contains("abc123") })
    }

    @Test func overHTTPEachClientGetsTheAddressAndTheToken() {
        let all = ClientSetup.all(route: .http, commandPath: Self.path, port: 47999, token: "abc123")
        #expect(all.map(\.client) == [.claudeCode, .codex, .openCode, .pi, .other])
        #expect(all.map(\.title) == ["Claude Code", "Codex: add to ~/.codex/config.toml", "OpenCode", "Pi", "Any other client: send this header"])
        #expect(all.map(\.text) == [
            #"claude mcp add --transport http scheduler http://127.0.0.1:47999/mcp --header "Authorization: Bearer abc123""#,
            """
            [mcp_servers.scheduler]
            url = "http://127.0.0.1:47999/mcp"
            http_headers = { Authorization = "Bearer abc123" }
            """,
            #"opencode mcp add --global scheduler --url http://127.0.0.1:47999/mcp --header "Authorization=Bearer abc123""#,
            #"pi mcp add scheduler --url http://127.0.0.1:47999/mcp --header "Authorization=Bearer abc123""#,
            "Authorization: Bearer abc123",
        ])
        #expect(all.allSatisfy { !$0.text.contains("scheduler-mcp") })
    }

    @Test func beforeThereIsATokenItsPlaceIsMarked() {
        let all = ClientSetup.all(route: .http, commandPath: Self.path, port: 47821, token: "")
        #expect(all.allSatisfy { $0.text.contains("Bearer <token>") })
    }

    @Test func aPathWithSpacesOrQuotesIsQuotedForTheShell() {
        let path = "/Users/someone/My Apps/It's here/Scheduler.app/Contents/MacOS/scheduler-mcp"
        let all = ClientSetup.all(route: .command, commandPath: path, port: 47821, token: "")
        #expect(all[0].text == #"claude mcp add scheduler -- '/Users/someone/My Apps/It'\''s here/Scheduler.app/Contents/MacOS/scheduler-mcp'"#)
        // A client that is given the path itself gets it as it is.
        #expect(all[4].text == path)
    }

    /// The quoting is checked by a real shell: it must hand back exactly the text that went in.
    @Test(arguments: [
        "/Applications/Scheduler.app/Contents/MacOS/scheduler-mcp",
        "/Users/someone/My Apps/Scheduler.app/Contents/MacOS/scheduler-mcp",
        "it's",
        #"a "quoted" $HOME `date` \ back"#,
        "semi;colon&and|pipe>out*star?(paren)#hash!bang~tilde",
        "",
        "ünïcödé ✓",
    ])
    func aShellReadsTheWordBackUnchanged(text: String) throws {
        let word = ClientSetup.shellWord(text)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf '%s' \(word)"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(String(decoding: data, as: UTF8.self) == text)
    }

    @Test func aPlainPathIsLeftBare() {
        #expect(ClientSetup.shellWord(Self.path) == Self.path)
        #expect(ClientSetup.shellWord("") == "''")
    }
}
