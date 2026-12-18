import Foundation
import SchedulerControl
import SchedulerCore
import SchedulerMCP
import Testing
@testable import SchedulerTUI

@MainActor
@Suite(.serialized) struct SettingsTests {
    /// A port nothing is listening on, for a test that switches MCP on.
    private func freePort() -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) }
        }
        _ = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    @Test func thePagesAndTheEditorSettings() async throws {
        let folder = Folder()
        folder.job("alpha", "#!/bin/sh\nif true; then\n\techo \(String(repeating: "long ", count: 30))\nfi\n")
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        var revealed: [URL] = []
        app.reveal = { revealed.append($0) }
        app.externalEditor = "zed --wait"
        app.settings.editorWrapsLines = false
        app.press(",")
        var frame = app.render(width: 100, height: 30)
        save(frame, "40-settings-general-100x30")
        // The page takes the whole window; the jobs are not behind it to be acted on.
        #expect(app.showsSettings && frame.find("JOBS") == nil && frame.lines[1].contains("Settings    General   Editor   MCP"))
        #expect(frame.style(at: try #require(frame.find("General"))).background == Palette.dark.accent)
        #expect(frame.text.contains("Jobs are run by   This terminal version"))
        #expect(flowed(frame.text).contains("Jobs run only while Scheduler is open: the app, or a terminal version."))
        #expect(frame.text.contains("Job files") && frame.text.contains("/jobs") && frame.text.contains("Run history"))
        #expect(frame.lines[29].contains("↑↓ move") && frame.lines[29].contains("⏎ show in Finder") && frame.lines[29].contains("Esc close"))
        app.press(KeyPress(.enter), KeyPress(.down), KeyPress(.enter), "r", "d", "n")
        #expect(revealed.map(\.lastPathComponent) == ["jobs", "runs"])
        #expect(app.model.session?.entries.count == 1 && app.model.session?.isRunning("alpha") == false && app.model.deleteCandidate == nil)

        // The editor's page: what is changed here is how the Script tab then shows.
        app.press(KeyPress(.tab))
        frame = app.render(width: 100, height: 30)
        save(frame, "41-settings-editor-100x30")
        #expect(app.settingsTab == .editor && frame.text.contains("Tab width") && frame.text.contains("‹ 4 spaces ›"))
        #expect(frame.text.contains("Wrap long lines   [ ] Off") && frame.text.contains("Line numbers      [x] On"))
        #expect(frame.text.contains("External editor   zed --wait") && flowed(frame.text).contains("$VISUAL, or else $EDITOR"))
        #expect(frame.lines[29].contains("←→ change"))
        app.press(KeyPress(.right))
        #expect(app.settings.editorTabWidth == 8)
        app.press(KeyPress(.right), KeyPress(.left), KeyPress(.left), KeyPress(.left))
        #expect(app.settings.editorTabWidth == 2)
        app.press(KeyPress(.down), " ", KeyPress(.down), KeyPress(.enter))
        frame = app.render(width: 100, height: 30)
        #expect(app.settings.editorWrapsLines && !app.settings.editorShowsLineNumbers)
        #expect(frame.text.contains("Wrap long lines   [x] On") && frame.text.contains("Line numbers      [ ] Off") && frame.lines[29].contains("⏎ switch"))
        // The mouse: a click on a line switches it, a click on a page's name shows it.
        #expect(app.click("Line numbers", in: frame) && app.settings.editorShowsLineNumbers)
        #expect(app.click("‹ 2 spaces ›", in: frame, offset: 10) && app.settings.editorTabWidth == 4)
        #expect(app.click("MCP", in: frame) && app.settingsTab == .mcp)
        #expect(app.click("Editor", in: app.render(width: 100, height: 30)) && app.settingsTab == .editor)
        // Escape closes; the script is drawn as just set: wrapped, numbered, tabs of four.
        app.settings.editorTabWidth = 8
        app.press(KeyPress(.escape))
        #expect(!app.showsSettings)
        app.press("3")
        _ = app.render(width: 100, height: 30)
        _ = await eventually { app.model.currentDocument != nil }
        frame = app.render(width: 100, height: 30)
        let first = try #require(frame.find("#!/bin/sh"))
        let echo = try #require(frame.find("echo long"))
        #expect(mainPane(frame).contains(" 3          echo long") && echo.x == first.x + 8)
        #expect(mainPane(frame).split(separator: "\n").filter { $0.contains("long long") }.count > 1)
        // The comma opens it again where it was left; q closes it without quitting.
        var quits = 0
        app.onQuit = { quits += 1 }
        app.press(",")
        #expect(app.showsSettings && app.settingsTab == .editor)
        app.press("1", "3", "2", "q")
        #expect(!app.showsSettings && quits == 0)
        // Small and large.
        app.press(",")
        for (width, height) in [(60, 14), (80, 24), (120, 40)] {
            for tab in SettingsTab.allCases {
                app.settingsTab = tab
                let sized = app.render(width: width, height: height)
                save(sized, "42-settings-\(tab.rawValue.lowercased())-\(width)x\(height)")
                #expect(sized.lines.allSatisfy { Cells.width(of: $0) <= width } && sized.lines[1].contains("Settings"))
            }
        }
    }

    @Test func agentsConnectToTheCopyThatRunsTheJobs() async throws {
        let folder = Folder()
        folder.job("alpha")
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        let model = app.model
        var copied: [String] = []
        app.copyText = { copied.append($0) }
        app.mcpCommandPath = "/Applications/Scheduler.app/Contents/MacOS/scheduler-mcp"
        let port = freePort()
        app.press(",", "3")
        var frame = app.render(width: 100, height: 40)
        save(frame, "43-settings-mcp-off-100x40")
        #expect(frame.text.contains("Allow agents to connect (MCP)   [ ] Off") && frame.text.contains("Status"))
        #expect(flowed(frame.text).contains("A connected agent can see, run, create, change and delete your jobs. A job runs a script, so that lets it run any command as you. Connect only agents you trust."))
        #expect(frame.text.contains("Over HTTP, on this Mac only") && frame.text.contains("Made when MCP is first switched on"))
        #expect(frame.text.contains("Connect a client") && frame.text.contains("‹ Command ›") && frame.text.contains("Claude Code"))
        #expect(frame.text.contains("claude mcp add scheduler -- /Applications/Scheduler.app/Contents/MacOS/scheduler-mcp"))
        #expect(flowed(frame.text).contains("The command needs no token: only programs running as you can reach it."))
        #expect(model.mcp?.state == .off && model.mcpToken.isEmpty)

        // The port: only one a program may listen on is kept.
        app.press(KeyPress(.down), KeyPress(.enter))
        frame = app.render(width: 100, height: 40)
        #expect(frame.cursor != nil && frame.lines[39].contains("⏎ keep"))
        app.press(.control("u"))
        app.type("80x")
        app.press(KeyPress(.enter))
        frame = app.render(width: 100, height: 40)
        #expect(frame.cursor != nil && frame.lines[39].hasSuffix("A port is a number from 1024 to 65535.") && app.settings.mcpPort == AppSettings.defaultMCPPort)
        app.press(.control("u"))
        app.handle(.paste("port \(port)\n"))
        app.press(KeyPress(.enter))
        frame = app.render(width: 100, height: 40)
        #expect(frame.cursor == nil && app.settings.mcpPort == port && frame.text.contains("http://127.0.0.1:\(port)/mcp"))
        // Escape while typing drops what was typed and leaves the page open.
        app.press(KeyPress(.enter))
        app.type("9")
        app.press(KeyPress(.escape))
        #expect(app.showsSettings && app.settings.mcpPort == port)

        // Switched on: it listens, and there is a token.
        app.press(KeyPress(.up), " ")
        #expect(app.settings.mcpEnabled)
        await model.mcp?.settled()
        frame = app.render(width: 100, height: 40)
        save(frame, "44-settings-mcp-on-100x40")
        let token = model.mcpToken
        #expect(model.mcp?.state == .listening(port: port) && token.count >= 32)
        #expect(frame.text.contains("Allow agents to connect (MCP)   [x] On") && frame.text.contains("Listening on 127.0.0.1:\(port)"))
        #expect(frame.text.contains("••••••••\(token.suffix(4))") && !frame.text.contains(token) && frame.text.contains("New token…"))
        // An agent that asks, with the token, is answered by this copy.
        var request = URLRequest(url: URL(string: MCPService.endpoint(port: port))!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200 && String(decoding: data, as: UTF8.self).contains("Scheduler"))
        request.setValue("Bearer wrong", forHTTPHeaderField: "Authorization")
        let (_, refused) = try await URLSession.shared.data(for: request)
        #expect((refused as? HTTPURLResponse)?.statusCode == 401)

        // Copying: the address, the token, and the lines for a client, whole and unmasked.
        app.press(KeyPress(.down), KeyPress(.down), KeyPress(.enter))
        #expect(copied == ["http://127.0.0.1:\(port)/mcp"] && app.render(width: 100, height: 40).lines[39].hasSuffix("Copied the address"))
        app.press(KeyPress(.down), KeyPress(.enter))
        #expect(copied.last == token)
        app.press(KeyPress(.down), KeyPress(.down), KeyPress(.right))
        frame = app.render(width: 100, height: 40)
        save(frame, "45-settings-mcp-http-100x40")
        #expect(frame.text.contains("‹ HTTP ›") && frame.text.contains("Codex: add to ~/.codex/config.toml") && frame.text.contains("[mcp_servers.scheduler]"))
        #expect(frame.text.contains("Bearer ••••••••\(token.suffix(4))") && !frame.text.contains(token))
        #expect(flowed(frame.text).contains("Each of these holds the token, which a client sends with every request."))
        app.press(KeyPress(.down), KeyPress(.enter))
        #expect(copied.last == "claude mcp add --transport http scheduler http://127.0.0.1:\(port)/mcp --header \"Authorization: Bearer \(token)\"")
        app.press(KeyPress(.down), KeyPress(.enter))
        #expect(copied.last?.hasPrefix("[mcp_servers.scheduler]\nurl = ") == true)
        #expect(app.click("Any other client", in: frame) && copied.last == "Authorization: Bearer \(token)")

        // A new token is asked about first; the old one then stops working.
        for _ in 0..<6 { app.press(KeyPress(.up)) }
        #expect(app.render(width: 100, height: 40).lines[39].contains("⏎ make one"))
        app.press(KeyPress(.enter))
        frame = app.render(width: 100, height: 40)
        #expect(dialog(frame) == "Make a new token? Clients set up with the old token stop working until they are given the new one. Cancel Make New Token")
        app.press(KeyPress(.enter))
        #expect(model.mcpToken == token && app.showsSettings)
        app.press(KeyPress(.enter), KeyPress(.right), KeyPress(.enter))
        await model.settled()
        await model.mcp?.settled()
        let newToken = model.mcpToken
        #expect(newToken != token && newToken.count >= 32 && model.mcp?.state == .listening(port: port))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, old) = try await URLSession.shared.data(for: request)
        #expect((old as? HTTPURLResponse)?.statusCode == 401)
        frame = app.render(width: 100, height: 40)
        #expect(frame.text.contains("••••••••\(newToken.suffix(4))"))

        // Switched off: nothing listens.
        app.press(KeyPress(.home), KeyPress(.enter))
        await model.mcp?.settled()
        frame = app.render(width: 100, height: 40)
        #expect(model.mcp?.state == .off && !app.settings.mcpEnabled && frame.text.contains("[ ] Off"))
        await #expect(throws: (any Error).self) { _ = try await URLSession.shared.data(for: request) }
    }

    @Test func aCopyThatFollowsAnotherChangesItsSettingsThroughIt() async throws {
        let folder = Folder()
        folder.job("alpha")
        let owner = await folder.makeApp()
        defer { owner.model.keeper.stop() }
        let client = await folder.makeApp()
        defer { client.model.keeper.stop() }
        #expect(owner.model.keeper.phase == .owner && client.model.mcp == nil && owner.model.mcp != nil)
        let port = freePort()
        client.press(",")
        var frame = client.render(width: 100, height: 40)
        #expect(frame.text.contains("Jobs are run by   Another terminal version"))
        client.press("3")
        frame = client.render(width: 100, height: 40)
        #expect(frame.text.contains("[ ] Off") && frame.text.contains("Status"))
        // The port and the switch, set in the copy that follows: the copy that runs the jobs listens.
        client.press(KeyPress(.down), KeyPress(.enter), .control("u"))
        client.type(String(port))
        client.press(KeyPress(.enter), KeyPress(.up), KeyPress(.enter))
        #expect(await eventually { owner.model.mcp?.state == .listening(port: port) })
        #expect(owner.settings.mcpEnabled && owner.settings.mcpPort == port)
        #expect(await eventually { client.model.mcpStatus.state == .listening(port: port) })
        frame = client.render(width: 100, height: 40)
        let token = client.model.mcpToken
        #expect(frame.text.contains("Listening on 127.0.0.1:\(port)") && token.count >= 32 && token == owner.model.mcpToken)
        #expect(frame.text.contains("••••••••\(token.suffix(4))"))
        // The owner's own page says the same.
        owner.press(",", "3")
        #expect(owner.render(width: 100, height: 40).text.contains("Listening on 127.0.0.1:\(port)"))
        // A new token asked for there is made here, and both show it.
        client.press(KeyPress(.down), KeyPress(.down), KeyPress(.down), KeyPress(.down), KeyPress(.enter), KeyPress(.right), KeyPress(.enter))
        #expect(await eventually { owner.model.mcpToken != token })
        #expect(client.model.mcpToken == owner.model.mcpToken)
        // An editor setting changed in one copy shows in the other.
        owner.press("2", KeyPress(.down), KeyPress(.enter))
        let wraps = owner.settings.editorWrapsLines
        #expect(await eventually { client.settings.editorWrapsLines == wraps })

        // The copy that runs the jobs quits: the other takes them over, and agents with them.
        owner.model.keeper.stop()
        #expect(await eventually { client.model.keeper.phase == .owner && client.model.mcp != nil })
        await client.model.mcp?.settled()
        #expect(await eventually { client.model.mcp?.state == .listening(port: port) })
        client.press("1")
        #expect(client.render(width: 100, height: 40).text.contains("Jobs are run by   This terminal version"))
        client.press("3", KeyPress(.home), KeyPress(.enter))
        await client.model.mcp?.settled()
        #expect(client.model.mcp?.state == .off)
    }
}
