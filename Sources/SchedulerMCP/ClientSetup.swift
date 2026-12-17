import Foundation

/// What to give an MCP client so that it adds Scheduler: a line for a terminal, or lines for the
/// client's settings file. Settings shows one of these per client, each with a Copy button.
public struct ClientSetup: Identifiable, Equatable, Sendable {
    /// How the client reaches Scheduler.
    public enum Route: String, CaseIterable, Sendable {
        /// It launches the `scheduler-mcp` command and talks to it over its input and output.
        case command
        /// It sends requests to the address on this Mac, with the token.
        case http
    }

    public enum Client: String, CaseIterable, Sendable {
        case claudeCode, codex, openCode, pi, other
    }

    public var client: Client
    /// The row's heading. It says where the text goes when that is not a terminal.
    public var title: String
    /// What is copied.
    public var text: String

    public var id: String { client.rawValue }

    /// The name the clients list Scheduler under.
    public static let serverName = "scheduler"

    /// Stands in for the token until there is one.
    public static let tokenPlaceholder = "<token>"

    /// One entry per client, in the order shown.
    /// - Parameters:
    ///   - commandPath: where the `scheduler-mcp` command is.
    ///   - port: the port Scheduler listens on.
    ///   - token: the token HTTP clients send; empty before MCP was ever switched on.
    public static func all(route: Route, commandPath: String, port: Int, token: String) -> [ClientSetup] {
        let name = serverName
        switch route {
        case .command:
            let command = shellWord(commandPath)
            return [
                ClientSetup(client: .claudeCode, title: "Claude Code", text: "claude mcp add \(name) -- \(command)"),
                ClientSetup(client: .codex, title: "Codex", text: "codex mcp add \(name) -- \(command)"),
                // Without --global OpenCode writes to the project's own settings, which may be shared.
                ClientSetup(client: .openCode, title: "OpenCode", text: "opencode mcp add --global \(name) -- \(command)"),
                ClientSetup(client: .pi, title: "Pi", text: "pi mcp add \(name) -- \(command)"),
                ClientSetup(client: .other, title: "Any other client: launch this command", text: commandPath),
            ]
        case .http:
            let address = MCPService.endpoint(port: port)
            let bearer = "Bearer \(token.isEmpty ? tokenPlaceholder : token)"
            return [
                ClientSetup(
                    client: .claudeCode, title: "Claude Code",
                    text: "claude mcp add --transport http \(name) \(address) --header \"Authorization: \(bearer)\""
                ),
                // Codex's own "mcp add" takes a token only from an environment variable, so this is
                // the entry for its settings file instead.
                ClientSetup(
                    client: .codex, title: "Codex: add to ~/.codex/config.toml",
                    text: """
                    [mcp_servers.\(name)]
                    url = "\(address)"
                    http_headers = { Authorization = "\(bearer)" }
                    """
                ),
                ClientSetup(
                    client: .openCode, title: "OpenCode",
                    text: "opencode mcp add --global \(name) --url \(address) --header \"Authorization=\(bearer)\""
                ),
                ClientSetup(
                    client: .pi, title: "Pi",
                    text: "pi mcp add \(name) --url \(address) --header \"Authorization=\(bearer)\""
                ),
                ClientSetup(client: .other, title: "Any other client: send this header", text: "Authorization: \(bearer)"),
            ]
        }
    }

    /// The text as one word for a shell: as it is when that is safe, otherwise in single quotes.
    public static func shellWord(_ text: String) -> String {
        if !text.isEmpty, text.unicodeScalars.allSatisfy(plainInAShell.contains) { return text }
        return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Characters a shell takes as they are, anywhere in a word.
    private static let plainInAShell = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-./:=@%+,")
}
