import Darwin
import Foundation
import MCP
import SchedulerCore
import System
import Testing
@testable import SchedulerMCP

/// The server as it runs in the app: switched on and off, reached over HTTP with the token, and
/// through the `scheduler-mcp` command.
@MainActor
@Suite(.serialized) struct ServiceTests {
    let folder = Folder()

    struct NotListening: Error { let state: MCPService.State }

    /// A service switched on, on a port of the system's choosing.
    func start(_ folder: Folder? = nil) async throws -> (engine: Engine, service: MCPService, port: Int) {
        let folder = folder ?? self.folder
        let engine = folder.makeEngine()
        let service = MCPService(engine: engine, access: MCPAccess(support: folder.support), version: "test")
        service.update(enabled: true, port: 0)
        await service.settled()
        guard case .listening(let port) = service.state else { throw NotListening(state: service.state) }
        return (engine, service, port)
    }

    static let discover = """
        {"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
        """

    /// One request as a new (2026-07-28) client sends it.
    func post(
        port: Int, token: String?, path: String = "/mcp", method: String = "POST", body: String = discover, mcpMethod: String = "server/discover",
        extra: [String: String] = [:]
    ) async throws -> (status: Int, headers: [String: String], body: String) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.httpMethod = method
        if method == "POST" { request.httpBody = Data(body.utf8) }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("2026-07-28", forHTTPHeaderField: "MCP-Protocol-Version")
        request.setValue(mcpMethod, forHTTPHeaderField: "Mcp-Method")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        for (name, value) in extra { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let http = response as! HTTPURLResponse
        var headers: [String: String] = [:]
        for (name, value) in http.allHeaderFields { headers["\(name)".lowercased()] = "\(value)" }
        return (http.statusCode, headers, String(decoding: data, as: UTF8.self))
    }

    func mode(_ path: String) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    @Test func listensOnlyWhileSwitchedOn() async throws {
        let engine = folder.makeEngine()
        let access = MCPAccess(support: folder.support)
        let service = MCPService(engine: engine, access: access, version: "test")
        #expect(service.state == .off && service.token.isEmpty)
        #expect(!folder.exists("support/mcp-token") && !folder.exists("support/mcp.sock"))

        service.update(enabled: true, port: 0)
        await service.settled()
        guard case .listening(let port) = service.state else {
            Issue.record("not listening: \(service.state)")
            return
        }
        // The token: long, random, and readable by this user only. So is the socket.
        #expect(service.token.count == 64 && service.token.allSatisfy(\.isHexDigit))
        #expect(folder.read("support/mcp-token") == service.token + "\n" && mode(access.tokenURL.path) == 0o600)
        #expect(access.socketPath == folder.support.appendingPathComponent("mcp.sock").path && mode(access.socketPath) == 0o600)
        #expect(try await post(port: port, token: service.token).status == 200)
        // Asking for the same again changes nothing.
        service.update(enabled: true, port: 0)
        await service.settled()
        #expect(service.state == .listening(port: port))

        service.update(enabled: false, port: 0)
        await service.settled()
        #expect(service.state == .off && !folder.exists("support/mcp.sock"))
        // Nobody answers on the port any more, and nothing is at the socket.
        await #expect(throws: (any Error).self) { try await post(port: port, token: service.token) }
        #expect(MCPAccess.connect(to: access.socketPath) == nil)

        // Switched on again, the token is the same: clients set up earlier still work.
        let before = service.token
        service.update(enabled: true, port: 0)
        await service.settled()
        #expect(service.token == before)
        await service.shutdown()
        #expect(service.state == .off)
    }

    @Test func overHTTPEveryRequestNeedsTheTokenAndALocalOrigin() async throws {
        let (_, service, port) = try await start()
        let good = try await post(port: port, token: service.token)
        #expect(good.status == 200 && good.body.contains("\"supportedVersions\"") && good.body.contains("2026-07-28"))
        #expect(good.body.contains("\"name\":\"scheduler\""))

        let none = try await post(port: port, token: nil)
        #expect(none.status == 401 && none.headers["www-authenticate"]?.hasPrefix("Bearer") == true)
        #expect(none.body.contains("Authorization: Bearer"))
        #expect(try await post(port: port, token: String(repeating: "0", count: 64)).status == 401)
        #expect(try await post(port: port, token: service.token + "0").status == 401)
        #expect(try await post(port: port, token: "").status == 401)

        // A web page elsewhere cannot use it, even with the token.
        #expect(try await post(port: port, token: service.token, extra: ["Origin": "https://example.test"]).status == 403)
        #expect(try await post(port: port, token: service.token, extra: ["Origin": "http://localhost:\(port)"]).status == 200)

        // Only POST to /mcp is served.
        #expect(try await post(port: port, token: service.token, path: "/").status == 404)
        #expect(try await post(port: port, token: service.token, path: "/mcp/other").status == 404)
        #expect(try await post(port: port, token: service.token, method: "GET").status == 405)
        // The headers must agree with the body, and the version must be one that is served.
        let mismatch = try await post(port: port, token: service.token, mcpMethod: "tools/list")
        #expect(mismatch.status == 400 && mismatch.body.contains("-32020"))
        let future = try await post(port: port, token: service.token, extra: ["MCP-Protocol-Version": "2099-01-01"])
        #expect(future.status == 400 && future.body.contains("-32022"))
        #expect(try await post(port: port, token: service.token, body: "{not json").status == 400)
        await service.shutdown()
    }

    /// A client from the SDK, connected over HTTP with the token.
    func httpClient(port: Int, token: String, mode: Client.ProtocolMode) async throws -> (Client, Client.ConnectionInfo) {
        let transport = HTTPClientTransport(
            endpoint: URL(string: MCPService.endpoint(port: port))!,
            requestModifier: { request in request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        )
        let client = Client(name: "test-agent", version: "1.0", configuration: Client.Configuration(protocolMode: mode))
        let info = try await client.connect(transport: transport)
        return (client, info)
    }

    @Test func newAndOlderClientsBothWorkOverHTTP() async throws {
        let ok = folder.script("ok.sh", "#!/bin/sh\necho over http\n")
        folder.write("jobs/hello.yaml", "name: Hello\nrun: \(ok)\n")
        let (engine, service, port) = try await start()

        let (client, info) = try await httpClient(port: port, token: service.token, mode: .automatic)
        #expect(info.isStateless && info.protocolVersion == "2026-07-28" && info.serverInfo?.name == "scheduler")
        #expect(try await client.listTools().tools.count == 18)
        let ran = try await client.callTool(name: "run_job", arguments: ["id": "hello", "wait_seconds": 20])
        #expect(!ran.isError && ran.at("run.status") == "succeeded" && ran.at("output") == "over http")
        await client.disconnect()

        // An older client, which opens with the initialize handshake.
        let (older, olderInfo) = try await httpClient(port: port, token: service.token, mode: .handshake)
        #expect(!olderInfo.isStateless && olderInfo.protocolVersion == "2025-11-25")
        #expect(try await older.listTools().tools.count == 18)
        let made = try await older.callTool(name: "create_job", arguments: ["name": "From an older client"])
        #expect(!made.isError && engine.jobs.entry("SCH-1")?.job.name == "From an older client")
        await older.disconnect()

        // Without the token no client gets anywhere.
        await #expect(throws: (any Error).self) { _ = try await httpClient(port: port, token: "wrong", mode: .automatic) }
        await service.shutdown()
    }

    @Test func aNewTokenShutsOutTheOldOne() async throws {
        let (_, service, port) = try await start()
        let old = service.token
        service.newToken()
        await service.settled()
        guard case .listening(let again) = service.state else {
            Issue.record("not listening: \(service.state)")
            return
        }
        #expect(service.token != old && service.token.count == 64 && folder.read("support/mcp-token") == service.token + "\n")
        #expect(try await post(port: again, token: old).status == 401)
        #expect(try await post(port: again, token: service.token).status == 200)
        _ = port
        // The socket for the command is there again after the restart.
        let joined = MCPAccess.connect(to: service.access.socketPath)
        #expect(joined != nil)
        joined.map { _ = close($0) }
        await service.shutdown()
    }

    @Test func aPortThatIsTakenIsSaidSoAndTheCommandStillConnects() async throws {
        let (_, first, port) = try await start()
        let other = Folder()
        let second = MCPService(engine: other.makeEngine(), access: MCPAccess(support: other.support), version: "test")
        second.retryInterval = .milliseconds(200)
        second.update(enabled: true, port: port)
        await second.settled()
        #expect(second.state == .commandOnly(port: port, problem: "Port \(port) is in use by another app. Choose another port."))
        // The one that had the port is untouched.
        #expect(try await post(port: port, token: first.token).status == 200)
        // The command's socket does not wait for the port: an agent launching scheduler-mcp gets in.
        let joined = MCPAccess.connect(to: second.access.socketPath)
        #expect(joined != nil)
        joined.map { _ = close($0) }

        // Once the port is free it is taken without anyone switching MCP off and on.
        await first.shutdown()
        let deadline = Date().addingTimeInterval(10)
        while second.state != .listening(port: port), Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(second.state == .listening(port: port))
        #expect(try await post(port: port, token: second.token).status == 200)
        await second.shutdown()
        #expect(!other.exists("support/mcp.sock"))
    }

    // MARK: The command

    /// Where the build put `scheduler-mcp`: in the same products folder as these tests.
    func command() throws -> URL {
        // The tests are loaded into a runner from elsewhere, so ask where this code itself was loaded from.
        var starts: [URL] = []
        var image = Dl_info()
        if dladdr(#dsohandle, &image) != 0, let name = image.dli_fname {
            starts.append(URL(fileURLWithPath: String(cString: name)))
        }
        starts += Bundle.allBundles.map(\.bundleURL)
        for start in starts {
            var folder = start
            for _ in 0..<5 {
                folder = folder.deletingLastPathComponent()
                let candidate = folder.appendingPathComponent("scheduler-mcp")
                var isFolder: ObjCBool = false
                if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isFolder), !isFolder.boolValue,
                   FileManager.default.isExecutableFile(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        Issue.record("scheduler-mcp was not found near \(starts.map(\.path))")
        throw CocoaError(.fileNoSuchFile)
    }

    /// Runs the command the way an MCP client does, with its input and output on pipes.
    func launch(home: Folder, defaults: String) throws -> (process: Process, input: Pipe, output: Pipe, errors: Pipe) {
        let process = Process()
        process.executableURL = try command()
        var environment = ProcessInfo.processInfo.environment
        environment["SCHEDULER_HOME"] = home.url.path
        environment["SCHEDULER_DEFAULTS"] = defaults
        process.environment = environment
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        return (process, input, output, errors)
    }

    func ended(_ process: Process) async -> Bool {
        await eventually(timeout: 15) { !process.isRunning }
    }

    @Test func theCommandJoinsAClientToTheRunningApp() async throws {
        let ok = folder.script("ok.sh", "#!/bin/sh\necho through the command\n")
        folder.write("jobs/hello.yaml", "name: Hello\nrun: \(ok)\n")
        let (engine, service, _) = try await start()
        let (process, input, output, _) = try launch(home: folder, defaults: "scheduler-tests-unused")

        for mode in [Client.ProtocolMode.automatic] {
            let transport = StdioTransport(
                input: FileDescriptor(rawValue: output.fileHandleForReading.fileDescriptor),
                output: FileDescriptor(rawValue: input.fileHandleForWriting.fileDescriptor)
            )
            let client = Client(name: "test-agent", version: "1.0", configuration: Client.Configuration(protocolMode: mode))
            let info = try await client.connect(transport: transport)
            #expect(info.isStateless && info.serverInfo?.name == "scheduler")
            #expect(await eventually { service.helperConnections == 1 })
            #expect(try await client.listTools().tools.count == 18)
            let ran = try await client.callTool(name: "run_job", arguments: ["id": "hello", "wait_seconds": 20])
            #expect(!ran.isError && ran.at("output") == "through the command")
            let made = try await client.callTool(name: "create_group", arguments: ["name": "Made through the command"])
            #expect(!made.isError && engine.jobs.group("made-through-the-command") != nil)
            await client.disconnect()
        }
        // The client goes away: the command ends, and the app lets go of the connection.
        try input.fileHandleForWriting.close()
        #expect(await ended(process))
        #expect(process.terminationStatus == 0)
        #expect(await eventually { service.helperConnections == 0 })
        await service.shutdown()
    }

    @Test func anOlderClientWorksThroughTheCommandToo() async throws {
        let (_, service, _) = try await start()
        let (process, input, output, _) = try launch(home: folder, defaults: "scheduler-tests-unused")
        let transport = StdioTransport(
            input: FileDescriptor(rawValue: output.fileHandleForReading.fileDescriptor),
            output: FileDescriptor(rawValue: input.fileHandleForWriting.fileDescriptor)
        )
        let client = Client(name: "older-agent", version: "1.0", configuration: .handshake)
        let info = try await client.connect(transport: transport)
        #expect(!info.isStateless && info.protocolVersion == "2025-11-25")
        #expect(try await client.callTool(name: "list_jobs").at("jobs") == [])
        await client.disconnect()
        try input.fileHandleForWriting.close()
        #expect(await ended(process))
        await service.shutdown()
    }

    @Test func switchingOffEndsTheCommandsConnections() async throws {
        let (_, service, _) = try await start()
        let (process, input, _, _) = try launch(home: folder, defaults: "scheduler-tests-unused")
        #expect(await eventually { service.helperConnections == 1 })
        service.update(enabled: false, port: 0)
        await service.settled()
        #expect(service.helperConnections == 0)
        #expect(await ended(process))
        #expect(process.terminationStatus == 0)
        _ = input
    }

    @Test func theCommandSaysWhenMCPIsSwitchedOff() async throws {
        // Preferences of its own, so nothing here reads or changes the app's.
        let domain = "scheduler-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(false, forKey: MCPAccess.enabledKey)
        defaults.synchronize()

        let (process, _, output, errors) = try launch(home: folder, defaults: domain)
        #expect(await ended(process))
        #expect(process.terminationStatus == 1)
        let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(said.contains("MCP is switched off in Scheduler"))
        // Nothing but MCP ever goes to its standard output.
        #expect(output.fileHandleForReading.readDataToEndOfFile().isEmpty)
    }

    @Test func theCommandTakesNoArguments() async throws {
        let process = Process()
        process.executableURL = try command()
        process.arguments = ["--verbose"]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        #expect(await ended(process))
        #expect(process.terminationStatus == 64)
        #expect(String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("unknown argument"))
    }
}

@Suite struct HTTPRequestParserTests {
    func parse(_ text: String) -> HTTPRequestParser.Step {
        var parser = HTTPRequestParser()
        parser.feed(Data(text.utf8))
        return parser.next()
    }

    @Test func readsARequestWithALength() throws {
        var parser = HTTPRequestParser()
        parser.feed(Data("POST /mcp?x=1 HTTP/1.1\r\nHost: 127.0.0.1:1\r\nContent-Type:application/json\r\nContent-Length: 7\r\n\r\n{\"a\"".utf8))
        #expect(parser.next() == .needMore)
        // The rest, and the start of the next request on the same connection.
        parser.feed(Data(":1}GET /mcp HTTP/1.1\r\nConnection: close\r\n\r\n".utf8))
        guard case .request(let first) = parser.next() else {
            Issue.record("no request")
            return
        }
        #expect(first.method == "POST" && first.path == "/mcp" && first.keepAlive)
        #expect(first.body == Data("{\"a\":1}".utf8) && first.header("content-type") == "application/json")
        guard case .request(let second) = parser.next() else {
            Issue.record("no second request")
            return
        }
        #expect(second.method == "GET" && !second.keepAlive && second.body.isEmpty)
        #expect(parser.next() == .needMore)
    }

    @Test func readsAChunkedBody() {
        let step = parse("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n4;note=1\r\n{\"a\"\r\n3\r\n:1}\r\n0\r\nTrailer: x\r\n\r\n")
        guard case .request(let request) = step else {
            Issue.record("\(step)")
            return
        }
        #expect(request.body == Data("{\"a\":1}".utf8))
        #expect(parse("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n4\r\n{\"a\"\r\n") == .needMore)
        #expect(parse("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n") == .failed(status: 400, reason: "Bad chunk"))
    }

    @Test func asksAWaitingClientToGoOnOnce() {
        var parser = HTTPRequestParser()
        parser.feed(Data("POST /mcp HTTP/1.1\r\nExpect: 100-continue\r\nContent-Length: 2\r\n\r\n".utf8))
        #expect(parser.next() == .sendContinue)
        #expect(parser.next() == .needMore)
        parser.feed(Data("{}".utf8))
        guard case .request(let request) = parser.next() else {
            Issue.record("no request")
            return
        }
        #expect(request.body == Data("{}".utf8))
    }

    @Test func refusesWhatItCannotRead() {
        #expect(parse("hello\r\n\r\n") == .failed(status: 400, reason: "Not an HTTP/1.1 request"))
        #expect(parse("POST /mcp HTTP/1.1\r\nBad header\r\n\r\n") == .failed(status: 400, reason: "Malformed header"))
        #expect(parse("POST /mcp HTTP/1.1\r\nContent-Length: -1\r\n\r\n") == .failed(status: 400, reason: "Bad Content-Length"))
        #expect(parse("POST /mcp HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n") == .failed(status: 400, reason: "Bad Content-Length"))
        #expect(parse("POST /mcp HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n") == .failed(status: 413, reason: "Request body too large"))
        #expect(parse("POST /mcp HTTP/1.1\r\nTransfer-Encoding: gzip\r\n\r\n") == .failed(status: 501, reason: "Transfer-Encoding not supported"))
        #expect(parse("POST /mcp HTTP/1.1\r\n" + String(repeating: "X: y\r\n", count: 20_000)) == .failed(status: 431, reason: "Request head too large"))
        #expect(parse("POST /mcp HTTP/1.1\r\nHost: x") == .needMore)
        #expect(parse("GET /mcp HTTP/1.0\r\n\r\n") == .request(RawRequest(method: "GET", path: "/mcp", headers: [], body: Data(), keepAlive: false)))
    }
}

@Suite struct MCPAccessTests {
    @Test func aSocketPathThatIsTooLongMovesSomewhereShort() {
        let short = MCPAccess(support: URL(fileURLWithPath: "/Users/someone/Library/Application Support/Scheduler"))
        #expect(short.socketPath == "/Users/someone/Library/Application Support/Scheduler/mcp.sock")
        let long = MCPAccess(support: URL(fileURLWithPath: "/Users/someone/" + String(repeating: "deep/", count: 30) + "Scheduler"))
        #expect(long.socketPath.hasPrefix("/tmp/scheduler-mcp-\(getuid())/") && long.socketPath.hasSuffix(".sock"))
        #expect(long.socketPath.utf8.count < 104 && long.socketPath == long.socketPath)
        #expect(MCPAccess.socketAddress(long.socketPath) != nil)
        #expect(MCPAccess.socketAddress(String(repeating: "x", count: 104)) == nil)
    }
}
