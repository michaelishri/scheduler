import Foundation
import MCP
import Network

/// One HTTP request as it came off a connection.
struct RawRequest: Equatable {
    var method: String
    /// The path, without any query.
    var path: String
    var headers: [Header]
    var body: Data
    /// Whether the connection stays open for another request afterwards.
    var keepAlive: Bool

    struct Header: Equatable {
        var name: String
        var value: String
    }

    func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// Reads HTTP/1.1 requests out of bytes as they arrive. Small on purpose: it serves MCP clients on
/// this Mac, which send a JSON body with a length, or in chunks.
struct HTTPRequestParser {
    enum Step: Equatable {
        /// The request is not all here yet.
        case needMore
        /// The client is waiting to be told to send its body ("Expect: 100-continue"). Said once per request.
        case sendContinue
        case request(RawRequest)
        /// The bytes are not a request this reads; answer with this status and close.
        case failed(status: Int, reason: String)
    }

    static let longestHead = 64 * 1024
    static let largestBody = 4 * 1024 * 1024

    private var buffer = Data()
    private var saidContinue = false

    mutating func feed(_ data: Data) { buffer.append(data) }

    private static let headEnd = Data("\r\n\r\n".utf8)
    private static let lineEnd = Data("\r\n".utf8)

    mutating func next() -> Step {
        guard let end = buffer.range(of: Self.headEnd) else {
            return buffer.count > Self.longestHead ? .failed(status: 431, reason: "Request head too large") : .needMore
        }
        guard end.lowerBound - buffer.startIndex <= Self.longestHead else { return .failed(status: 431, reason: "Request head too large") }
        guard let head = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .utf8) else {
            return .failed(status: 400, reason: "Request head is not text")
        }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else { return .failed(status: 400, reason: "Not an HTTP/1.1 request") }
        var headers: [RawRequest.Header] = []
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { return .failed(status: 400, reason: "Malformed header") }
            let name = String(line[..<colon])
            guard !name.contains(" "), !name.contains("\t") else { return .failed(status: 400, reason: "Malformed header") }
            headers.append(.init(name: name, value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
        }
        let target = String(start[1])
        let connection = headers.first { $0.name.caseInsensitiveCompare("Connection") == .orderedSame }?.value.lowercased() ?? ""
        var request = RawRequest(
            method: String(start[0]), path: String(target.prefix { $0 != "?" }), headers: headers, body: Data(),
            keepAlive: start[2] == "HTTP/1.0" ? connection.contains("keep-alive") : !connection.contains("close")
        )

        let bodyStart = end.upperBound
        let consumed: Data.Index
        if let encoding = request.header("Transfer-Encoding") {
            guard encoding.lowercased() == "chunked" else { return .failed(status: 501, reason: "Transfer-Encoding not supported") }
            switch Self.dechunk(buffer, from: bodyStart) {
            case .failure(let failure): return .failed(status: failure.status, reason: failure.reason)
            case .success(nil): return awaitingBody(request)
            case .success(let done?):
                request.body = done.body
                consumed = done.end
            }
        } else if let text = request.header("Content-Length") {
            guard let length = Int(text), length >= 0, request.headers.filter({ $0.name.caseInsensitiveCompare("Content-Length") == .orderedSame }).count == 1 else {
                return .failed(status: 400, reason: "Bad Content-Length")
            }
            guard length <= Self.largestBody else { return .failed(status: 413, reason: "Request body too large") }
            guard buffer.endIndex - bodyStart >= length else { return awaitingBody(request) }
            request.body = Data(buffer[bodyStart..<(bodyStart + length)])
            consumed = bodyStart + length
        } else {
            consumed = bodyStart
        }
        buffer = Data(buffer[consumed...])
        saidContinue = false
        return .request(request)
    }

    private mutating func awaitingBody(_ request: RawRequest) -> Step {
        if !saidContinue, request.header("Expect")?.lowercased() == "100-continue" {
            saidContinue = true
            return .sendContinue
        }
        return .needMore
    }

    private struct Failure: Error {
        let status: Int
        let reason: String
    }

    /// Puts a chunked body back together. Nil when it is not all here yet.
    private static func dechunk(_ buffer: Data, from start: Data.Index) -> Result<(body: Data, end: Data.Index)?, Failure> {
        var body = Data()
        var position = start
        while true {
            guard let line = buffer.range(of: lineEnd, in: position..<buffer.endIndex) else {
                return buffer.endIndex - position > 1024 ? .failure(Failure(status: 400, reason: "Bad chunk")) : .success(nil)
            }
            // The size in hexadecimal; anything after ";" is an extension, and ignored.
            let text = String(decoding: buffer[position..<line.lowerBound], as: UTF8.self).prefix { $0 != ";" }
            guard let size = Int(text.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0 else {
                return .failure(Failure(status: 400, reason: "Bad chunk"))
            }
            position = line.upperBound
            if size == 0 {
                // Trailers, if any, then an empty line.
                while true {
                    guard let trailer = buffer.range(of: lineEnd, in: position..<buffer.endIndex) else { return .success(nil) }
                    let empty = trailer.lowerBound == position
                    position = trailer.upperBound
                    if empty { return .success((body, position)) }
                }
            }
            guard body.count + size <= largestBody else { return .failure(Failure(status: 413, reason: "Request body too large")) }
            guard buffer.endIndex - position >= size + 2 else { return .success(nil) }
            body.append(buffer[position..<(position + size)])
            position += size
            guard buffer[position..<(position + 2)] == lineEnd else { return .failure(Failure(status: 400, reason: "Bad chunk")) }
            position += 2
        }
    }
}

/// Listens for MCP clients on this Mac only (127.0.0.1) and hands each request to `handle`.
final class HTTPListener: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    /// The one path that is served.
    static let path = "/mcp"
    /// Open connections beyond this are refused, so a runaway client cannot use the app up.
    static let mostConnections = 64
    /// A connection that sends nothing for this long is closed.
    static let idleSeconds: Double = 120

    private let wanted: Int
    private let handle: Handler
    private let queue = DispatchQueue(label: "cc.mishri.scheduler.mcp.http")
    private var listener: NWListener?
    /// Touched only on `queue`.
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    /// `port` 0 asks the system for any free port.
    init(port: Int, handle: @escaping Handler) {
        wanted = port
        self.handle = handle
    }

    struct StartError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Starts listening and returns the port. Throws when the port cannot be had.
    func start() async throws -> Int {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: wanted)) else { throw StartError(message: "\(wanted) is not a port.") }
        let parameters = NWParameters.tcp
        // This Mac only: never reachable from the network.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }

        let wanted = wanted
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
            // Said once: the first of ready, failed or cancelled.
            nonisolated(unsafe) var waiting: CheckedContinuation<Int, Error>? = continuation
            listener.stateUpdateHandler = { [weak listener] state in
                func finish(_ result: Result<Int, Error>) {
                    guard let pending = waiting else { return }
                    waiting = nil
                    pending.resume(with: result)
                }
                switch state {
                case .ready:
                    finish(.success(Int(listener?.port?.rawValue ?? UInt16(clamping: wanted))))
                case .failed(let error), .waiting(let error):
                    listener?.cancel()
                    if case .posix(.EADDRINUSE) = error {
                        finish(.failure(StartError(message: "Port \(wanted) is in use by another app. Choose another port.")))
                    } else {
                        finish(.failure(StartError(message: "Could not listen on port \(wanted). \(error.localizedDescription)")))
                    }
                case .cancelled:
                    finish(.failure(StartError(message: "Listening was cancelled.")))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        queue.async { [self] in
            for connection in connections.values { connection.cancel() }
            connections.removeAll()
        }
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < Self.mostConnections else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.connections[id] = nil
            default: break
            }
        }
        connection.start(queue: queue)
        let exchange = HTTPExchange(connection: connection, queue: queue, handle: handle)
        Task { await exchange.run() }
    }
}

/// The requests and answers on one connection, one after another.
private final class HTTPExchange: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let handle: HTTPListener.Handler
    /// Counts reads, so a timer can tell whether its read is still the one waiting. Touched only on `queue`.
    private var reads = 0

    init(connection: NWConnection, queue: DispatchQueue, handle: @escaping HTTPListener.Handler) {
        self.connection = connection
        self.queue = queue
        self.handle = handle
    }

    func run() async {
        defer { connection.cancel() }
        var parser = HTTPRequestParser()
        while true {
            switch parser.next() {
            case .needMore:
                guard let data = await receive(), !data.isEmpty else { return }
                parser.feed(data)
            case .sendContinue:
                guard await send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)) else { return }
            case .failed(let status, let reason):
                _ = await write(plain(status, reason), keepAlive: false, withBody: true)
                return
            case .request(let request):
                let response = await answer(request)
                guard await write(response, keepAlive: request.keepAlive, withBody: request.method != "HEAD"), request.keepAlive else { return }
            }
        }
    }

    private func answer(_ request: RawRequest) async -> HTTPResponse {
        guard request.path == HTTPListener.path || request.path == HTTPListener.path + "/" else {
            return plain(404, "Scheduler serves MCP at \(HTTPListener.path).")
        }
        return await handle(
            HTTPRequest(
                method: request.method, headerFields: request.headers.map { (name: $0.name, value: $0.value) },
                body: request.body.isEmpty ? nil : request.body, path: HTTPListener.path
            ))
    }

    private func plain(_ status: Int, _ message: String) -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: ["Content-Type": "text/plain; charset=utf-8"], body: .data(Data((message + "\n").utf8)))
    }

    // MARK: Bytes in and out

    /// The next bytes, or nil when the client has gone, or has been silent too long.
    private func receive() async -> Data? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            queue.async { [self] in
                reads += 1
                let read = reads
                queue.asyncAfter(deadline: .now() + HTTPListener.idleSeconds) { [weak self] in
                    guard let self, self.reads == read else { return }
                    // Ends the read below, which then reports that the client has gone.
                    self.connection.cancel()
                }
                connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [self] data, _, isComplete, error in
                    reads += 1
                    if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else {
                        _ = (isComplete, error)
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }

    private func send(_ data: Data) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            connection.send(content: data, completion: .contentProcessed { error in
                continuation.resume(returning: error == nil)
            })
        }
    }

    private static let reasons: [Int: String] = [
        200: "OK", 202: "Accepted", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
        405: "Method Not Allowed", 406: "Not Acceptable", 409: "Conflict", 413: "Content Too Large", 415: "Unsupported Media Type",
        421: "Misdirected Request", 429: "Too Many Requests", 431: "Request Header Fields Too Large", 500: "Internal Server Error",
        501: "Not Implemented", 503: "Service Unavailable",
    ]

    /// Writes one response. Returns false when the client has gone.
    private func write(_ response: HTTPResponse, keepAlive: Bool, withBody: Bool) async -> Bool {
        var head = "HTTP/1.1 \(response.statusCode) \(Self.reasons[response.statusCode] ?? "Status")\r\n"
        // Headers this writes itself, whatever the response carries.
        let own: Set<String> = ["content-length", "transfer-encoding", "connection"]
        for (name, value) in response.headers.sorted(by: { $0.key < $1.key }) where !own.contains(name.lowercased()) {
            // A header's value is one line.
            head += "\(name): \(value.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " "))\r\n"
        }
        head += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n"

        switch response.body {
        case .empty:
            // A HEAD answer says how long the body would have been.
            head += "Content-Length: \(response.headers.first { $0.key.lowercased() == "content-length" }?.value ?? "0")\r\n\r\n"
            return await send(Data(head.utf8))
        case .data(let data):
            head += "Content-Length: \(data.count)\r\n\r\n"
            return await send(Data(head.utf8) + (withBody ? data : Data()))
        case .stream(let stream):
            // Events as they come, each as one chunk.
            head += "Transfer-Encoding: chunked\r\n\r\n"
            guard await send(Data(head.utf8)) else { return false }
            do {
                for try await piece in stream where !piece.isEmpty {
                    guard await send(Data("\(String(piece.count, radix: 16))\r\n".utf8) + piece + Data("\r\n".utf8)) else { return false }
                }
            } catch {
                return false
            }
            return await send(Data("0\r\n\r\n".utf8))
        }
    }
}

/// Lets a request through only with this server's token: "Authorization: Bearer <token>".
struct TokenValidator: HTTPRequestValidator {
    let token: String

    func validate(_ request: HTTPRequest, context: HTTPValidationContext) -> HTTPResponse? {
        let sent = request.value(forHeader: HTTPHeaderName.authorization) ?? ""
        let wanted = "Bearer " + token
        // Compared in full whatever was sent, so the time it takes says nothing about the token.
        var difference = UInt8(sent.utf8.count == wanted.utf8.count ? 0 : 1)
        for (a, b) in zip(sent.utf8, wanted.utf8) { difference |= a ^ b }
        guard difference == 0, !token.isEmpty else {
            return .error(
                statusCode: 401,
                .invalidRequest("Unauthorized: send this server's token as “Authorization: Bearer <token>”. Scheduler shows it in Settings, under MCP."),
                headers: [HTTPHeaderName.wwwAuthenticate: "Bearer realm=\"Scheduler\""]
            )
        }
        return nil
    }
}
