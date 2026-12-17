import Darwin
import Foundation
import MCP
import SchedulerCore
import Testing
@testable import SchedulerMCP

/// A throwaway folder with a jobs folder, a support folder and scripts, removed when the test ends.
final class Folder {
    let url: URL

    init() {
        // Short, because a socket's path has to fit in about a hundred bytes.
        url = URL(fileURLWithPath: "/private/tmp/sched-mcp-\(UUID().uuidString.prefix(8))")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    var jobs: URL { url.appendingPathComponent("jobs") }
    var support: URL { url.appendingPathComponent("support") }

    func write(_ name: String, _ text: String) {
        let target = url.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! text.write(to: target, atomically: true, encoding: .utf8)
    }

    func read(_ name: String) -> String? {
        try? String(contentsOf: url.appendingPathComponent(name), encoding: .utf8)
    }

    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path)
    }

    /// Writes an executable script and returns its path.
    @discardableResult
    func script(_ name: String, _ body: String) -> String {
        write(name, body)
        let path = url.appendingPathComponent(name).path
        chmod(path, 0o755)
        return path
    }

    /// An engine on this folder. What it deletes goes to the folder's own "trash".
    @MainActor
    func makeEngine() -> Engine {
        let engine = Engine(locations: .init(jobs: jobs, support: support))
        engine.runner.useLoginShell = false
        engine.runner.killGrace = 1
        let bin = url.appendingPathComponent("trash")
        engine.jobs.trash = { url in
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
        }
        engine.start(watching: false)
        return engine
    }
}

/// Polls until `condition` holds or the time runs out.
@MainActor
func eventually(timeout: TimeInterval = 20, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

extension CallTool.Result {
    /// A field of the result's data, by its path: "run.status", "jobs.0.id".
    func at(_ path: String) -> Value? {
        var value = structuredContent
        for part in path.split(separator: ".") {
            guard let current = value else { return nil }
            if let index = Int(part) {
                guard let items = current.arrayValue, items.indices.contains(index) else { return nil }
                value = items[index]
            } else {
                value = current.objectValue?[String(part)]
            }
        }
        return value
    }

    /// The text the result carries: what a tool that failed has to say.
    var message: String {
        content.compactMap { block in
            if case .text(let text, _, _) = block { return text }
            return nil
        }.joined(separator: "\n")
    }
}
