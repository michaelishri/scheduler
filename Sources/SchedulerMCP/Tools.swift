import Foundation
import MCP
import SchedulerCore

/// Something a tool could not do, said in words the agent can act on. It reaches the agent as the
/// tool's result, marked as an error, so its model can read it and try something else.
struct ToolFailure: LocalizedError {
    let message: String

    init(_ message: String) { self.message = message }

    var errorDescription: String? { message }
}

/// The arguments of one tool call.
struct Arguments: Sendable {
    let values: [String: Value]

    /// True when the argument was sent at all, even as null.
    func has(_ key: String) -> Bool { values[key] != nil }

    private func value(_ key: String) -> Value? {
        guard let value = values[key], !value.isNull else { return nil }
        return value
    }

    func string(_ key: String) throws -> String {
        guard let text = try optionalString(key) else { throw ToolFailure("Missing argument: \(key).") }
        return text
    }

    func optionalString(_ key: String) throws -> String? {
        guard let value = value(key) else { return nil }
        guard let text = value.stringValue else { throw ToolFailure("\(key) must be a string.") }
        return text
    }

    func optionalInt(_ key: String) throws -> Int? {
        guard let value = value(key) else { return nil }
        if let number = value.intValue { return number }
        // Some clients write whole numbers as 5.0.
        if let number = value.doubleValue, number == number.rounded(), abs(number) < 1e9 { return Int(number) }
        throw ToolFailure("\(key) must be a whole number.")
    }

    func optionalBool(_ key: String) throws -> Bool? {
        guard let value = value(key) else { return nil }
        guard let flag = value.boolValue else { throw ToolFailure("\(key) must be true or false.") }
        return flag
    }

    func optionalStrings(_ key: String) throws -> [String]? {
        guard let value = value(key) else { return nil }
        guard let items = value.arrayValue else { throw ToolFailure("\(key) must be a list.") }
        return try items.map { item in
            guard let text = item.stringValue else { throw ToolFailure("\(key) must be a list of strings.") }
            return text
        }
    }
}

/// Scheduler's jobs and groups as tools: what an agent connected over MCP can see and do.
/// Everything goes through the same engine the window uses, so the same rules hold.
@MainActor
public final class SchedulerTools {
    let engine: Engine

    public init(engine: Engine) {
        self.engine = engine
    }

    /// One tool: how it is described to the agent, and what it does.
    struct Definition {
        let tool: Tool
        let run: @MainActor @Sendable (SchedulerTools, Arguments) async throws -> Value
    }

    // MARK: Limits

    /// The most a call may wait for a job or a group to end.
    static let longestWait = 600
    /// The most output one call returns, so a noisy job cannot flood the agent.
    static let mostOutputCharacters = 200_000
    static let mostScriptBytes = 1_048_576

    // MARK: Describing

    private static func time(_ date: Date) -> Value {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = .current
        return .string(formatter.string(from: date))
    }

    private static func seconds(_ interval: TimeInterval) -> Value { .double((interval * 10).rounded() / 10) }

    func describe(_ run: RunRecord) -> Value {
        var fields: [String: Value] = [
            "id": .string(run.id),
            "job": .string(run.jobID),
            "status": .string(run.status.rawValue),
            "started": Self.time(run.start),
            "started_by": .string(Self.startedBy(run.trigger)),
        ]
        if let trigger = run.startTrigger { fields["start_trigger"] = Self.describe(trigger) }
        if let name = run.sourceName { fields["source_name"] = .string(name) }
        if let id = run.sourceRunID { fields["source_run_id"] = .string(id) }
        if let end = run.end { fields["ended"] = Self.time(end) }
        if let duration = run.duration { fields["duration_seconds"] = Self.seconds(duration) }
        if let code = run.exitCode { fields["exit_code"] = .int(Int(code)) }
        if let signal = run.signal { fields["signal"] = .int(Int(signal)) }
        if run.truncated { fields["output_truncated"] = true }
        return .object(fields)
    }

    private static func startedBy(_ trigger: RunTrigger) -> String {
        switch trigger {
        case .schedule: "schedule"
        case .manual: "user"
        case .group: "group run"
        case .agent: "agent"
        case .afterSuccess: "after_success"
        }
    }

    private static func describe(_ trigger: StartTrigger) -> Value {
        if let id = trigger.source { return ["after_success": .string(id)] }
        guard case .object(var fields) = describe(trigger.clockSchedule ?? .manual) else { return [:] }
        fields["kind"] = nil
        fields["text"] = nil
        return .object(fields)
    }

    private static func describe(_ schedule: Schedule) -> Value {
        var fields: [String: Value] = ["text": .string(ScheduleText.summary(schedule))]
        switch schedule {
        case .triggers(let list):
            if list.count == 1, let id = list.first?.source {
                fields["kind"] = "after_success"
                fields["after_success"] = .string(id)
            } else { fields["kind"] = "multiple" }
        case .manual:
            fields["kind"] = "manual"
        case .every(let minutes):
            fields["kind"] = "every"
            fields["every_minutes"] = .int(minutes)
        case .at(let time, let days):
            fields["kind"] = "at"
            fields["at"] = .string(time.string)
            if !days.isEmpty { fields["days"] = .array(days.sorted().map { .string($0.rawValue) }) }
        }
        return .object(fields)
    }

    private static func name(_ status: JobStatus) -> String {
        switch status {
        case .running: "running"
        case .fileError: "file_error"
        case .paused: "paused"
        case .new: "not_run_yet"
        case .succeeded: "succeeded"
        case .failed: "failed"
        case .stopped: "stopped"
        }
    }

    /// A job as the agent sees it. `recentRuns` adds that many of its latest runs.
    func describe(_ entry: JobEntry, recentRuns: Int = 0) -> Value {
        let job = entry.job
        var fields: [String: Value] = [
            "id": .string(job.id),
            "name": .string(job.name),
            "description": .string(job.description),
            "run": .string(job.run),
            "args": .array(job.arguments.map(Value.string)),
            "schedule": Self.describe(job.schedule),
            "start_triggers": .array(job.startTriggers.map(Self.describe)),
            "enabled": .bool(job.enabled),
            "status": .string(Self.name(engine.status(of: job.id))),
            "running": .bool(engine.isRunning(job.id)),
            "file": .string(engine.jobs.fileURL(for: job.id).path),
        ]
        let issues = job.startTriggers.compactMap(\.source).compactMap { engine.jobs.problem(source: $0, target: job.id) }
        if !issues.isEmpty { fields["trigger_errors"] = .array(issues.map(Value.string)) }
        if let group = entry.groupID { fields["group"] = .string(group) }
        if let script = job.scriptURL { fields["script"] = .string(script.path) }
        if let next = engine.scheduler.nextRuns[job.id] { fields["next_run"] = Self.time(next) }
        if let latest = engine.runs.latest(job.id) { fields["last_run"] = describe(latest) }
        if let error = entry.error { fields["file_error"] = .string(error.description) }
        if recentRuns > 0 {
            fields["recent_runs"] = .array((engine.runs.runs[job.id] ?? []).prefix(recentRuns).map(describe))
        }
        return .object(fields)
    }

    func describe(_ group: GroupEntry) -> Value {
        var fields: [String: Value] = [
            "id": .string(group.id),
            "name": .string(group.name),
            "description": .string(group.description),
            "jobs": .array(group.jobIDs.map(Value.string)),
            "file": .string(engine.jobs.fileURL(for: group.id).path),
        ]
        if let error = group.error { fields["file_error"] = .string(error.description) }
        if let run = engine.groupRuns[group.id] {
            var going: [String: Value] = [
                "mode": .string(run.mode == .together ? "together" : "in_order"),
                "started": Self.time(run.started),
                "started_by": run.byAgent ? "agent" : "user",
            ]
            if let current = run.current { going["current_job"] = .string(current) }
            if run.mode == .together { going["still_running"] = .array(run.pending.sorted().map(Value.string)) }
            fields["run"] = .object(going)
        }
        return .object(fields)
    }

    // MARK: Looking things up

    private func job(_ arguments: Arguments, _ key: String = "id") throws -> JobEntry {
        let id = try arguments.string(key)
        guard let entry = engine.jobs.entry(id) else {
            throw ToolFailure("There is no job with the id “\(id)”. list_jobs shows the ids.")
        }
        return entry
    }

    private func group(_ id: String) throws -> GroupEntry {
        guard let group = engine.jobs.group(id) else {
            throw ToolFailure("There is no group with the id “\(id)”. list_jobs shows the ids.")
        }
        return group
    }

    /// The job as it is now, for a result.
    private func current(_ id: String) throws -> Value {
        guard let entry = engine.jobs.entry(id) else { throw ToolFailure("The job “\(id)” is no longer there.") }
        return describe(entry)
    }

    private func usable(_ entry: JobEntry) throws {
        guard entry.hasValidSettings else {
            throw ToolFailure("\(entry.fileName) has an error and has never been valid, so “\(entry.job.name)” cannot be used until the file is fixed. \(entry.error?.description ?? "")")
        }
    }

    private func name(_ arguments: Arguments) throws -> String {
        let name = try arguments.string("name").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ToolFailure("name must not be empty.") }
        guard !name.contains("\n") else { throw ToolFailure("name must be one line.") }
        return name
    }

    /// The schedule the arguments ask for, or nil when they say nothing about it.
    private func schedule(_ arguments: Arguments) throws -> Schedule? {
        if let raw = arguments.values["start_triggers"] {
            guard case .array(let rows) = raw, !["at","every_minutes","manual","days"].contains(where: arguments.has) else {
                throw ToolFailure("Give start_triggers as a list without legacy schedule fields.")
            }
            var list: [StartTrigger] = []
            for row in rows {
                guard case .object(let fields) = row, Set(fields.keys).isSubset(of: ["at","days","every_minutes","after_success"]) else {
                    throw ToolFailure("Each trigger needs at, every_minutes or after_success.")
                }
                let args = Arguments(values: fields)
                if let source = try args.optionalString("after_success") {
                    guard fields.count == 1 else { throw ToolFailure("Give after_success on its own.") }
                    list.append(.afterSuccess(jobID: source))
                } else if let clock = try schedule(args)?.startTriggers.first {
                    list.append(clock.normalized)
                } else { throw ToolFailure("Empty trigger.") }
            }
            return .triggers(list)
        }
        let at = try arguments.optionalString("at")
        let every = try arguments.optionalInt("every_minutes")
        let manual = try arguments.optionalBool("manual") ?? false
        let days = try arguments.optionalStrings("days")
        guard [at != nil, every != nil, manual].filter({ $0 }).count <= 1 else {
            throw ToolFailure("Give only one of at, every_minutes and manual.")
        }
        if let at {
            guard let time = TimeOfDay(string: at) else { throw ToolFailure("at must be a 24-hour time such as 09:30.") }
            let chosen = try (days ?? []).map { day in
                guard let weekday = Weekday(rawValue: day.lowercased()) else {
                    throw ToolFailure("days must be from mon, tue, wed, thu, fri, sat, sun.")
                }
                return weekday
            }
            return .at(time, days: Set(chosen))
        }
        guard days == nil else { throw ToolFailure("days only goes with at.") }
        if let every {
            guard (1...10_080).contains(every) else { throw ToolFailure("every_minutes must be between 1 and 10080.") }
            return .every(minutes: every)
        }
        return manual ? .manual : nil
    }

    private func wait(_ arguments: Arguments) throws -> Int {
        min(max(try arguments.optionalInt("wait_seconds") ?? 0, 0), Self.longestWait)
    }

    /// Looks every tenth of a second until `done` or the time is up. Throws when the request is cancelled.
    private func wait(seconds: Double, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// The last `lines` lines of some output, and how many lines before them were left out.
    static func tail(_ text: String, lines: Int) -> (text: String, omitted: Int) {
        var all = text.split(separator: "\n", omittingEmptySubsequences: false)
        if all.last?.isEmpty == true { all.removeLast() }
        var kept = all.suffix(lines)
        // A few very long lines can still be too much.
        var size = kept.reduce(0) { $0 + $1.count + 1 }
        while size > mostOutputCharacters, kept.count > 1 {
            size -= kept.removeFirst().count + 1
        }
        var result = kept.joined(separator: "\n")
        if result.count > mostOutputCharacters { result = String(result.suffix(mostOutputCharacters)) }
        return (result, all.count - kept.count)
    }

    // MARK: Seeing

    func listJobs(_ arguments: Arguments) throws -> Value {
        let only = try arguments.optionalString("group")
        if let only { _ = try group(only) }
        let groups = engine.jobs.groups.filter { only == nil || $0.id == only }
        let jobs = engine.jobs.entries.filter { only == nil || $0.groupID == only }
        return ["groups": .array(groups.map(describe)), "jobs": .array(jobs.map { describe($0) })]
    }

    func getJob(_ arguments: Arguments) throws -> Value {
        let count = min(max(try arguments.optionalInt("runs") ?? 5, 0), 50)
        return describe(try job(arguments), recentRuns: count)
    }

    func listRuns(_ arguments: Arguments) throws -> Value {
        let entry = try job(arguments)
        let limit = min(max(try arguments.optionalInt("limit") ?? 20, 1), 50)
        return ["job": .string(entry.id), "runs": .array((engine.runs.runs[entry.id] ?? []).prefix(limit).map(describe))]
    }

    func getOutput(_ arguments: Arguments) throws -> Value {
        let entry = try job(arguments)
        let run: RunRecord
        if let runID = try arguments.optionalString("run") {
            guard let found = engine.runs.run(runID, job: entry.id) else {
                throw ToolFailure("“\(entry.job.name)” has no run with the id “\(runID)”. list_runs shows the ids.")
            }
            run = found
        } else {
            guard let latest = engine.runs.latest(entry.id) else { throw ToolFailure("“\(entry.job.name)” has not run yet.") }
            run = latest
        }
        let lines = min(max(try arguments.optionalInt("tail_lines") ?? 200, 1), 5000)
        let output = Self.tail(engine.runs.output(of: run), lines: lines)
        return ["run": describe(run), "output": .string(output.text), "lines_omitted": .int(output.omitted)]
    }

    func getScript(_ arguments: Arguments) throws -> Value {
        let entry = try job(arguments)
        guard let url = entry.job.scriptURL else { throw ToolFailure("“\(entry.job.name)” has no script path yet.") }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ["path": .string(url.path), "exists": false]
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ToolFailure("\(url.path) could not be read. \(error.localizedDescription)")
        }
        guard data.count <= Self.mostScriptBytes else {
            throw ToolFailure("\(url.path) is \(data.count) bytes, too large to return.")
        }
        guard let text = String(data: data, encoding: .utf8) else { throw ToolFailure("\(url.path) is not text.") }
        return ["path": .string(url.path), "exists": true, "text": .string(text)]
    }

    // MARK: Running

    func runJob(_ arguments: Arguments) async throws -> Value {
        let entry = try job(arguments)
        let seconds = try wait(arguments)
        try usable(entry)
        guard !engine.isRunning(entry.id) else {
            throw ToolFailure("“\(entry.job.name)” is already running. get_output shows what it has printed; stop_job stops it.")
        }
        guard let started = engine.runNow(entry.id, trigger: .agent) else {
            throw ToolFailure("“\(entry.job.name)” could not be started.")
        }
        func latest() -> RunRecord { engine.runs.run(started.id, job: entry.id) ?? started }
        try await wait(seconds: Double(seconds)) { latest().status != .running }
        let run = latest()
        var result: [String: Value] = ["run": describe(run), "finished": .bool(run.status != .running)]
        if run.status != .running {
            let output = Self.tail(engine.runs.output(of: run), lines: 200)
            result["output"] = .string(output.text)
            result["lines_omitted"] = .int(output.omitted)
        }
        return .object(result)
    }

    func stopJob(_ arguments: Arguments) async throws -> Value {
        let entry = try job(arguments)
        guard engine.isRunning(entry.id), let run = engine.runs.latest(entry.id) else {
            throw ToolFailure("“\(entry.job.name)” is not running.")
        }
        engine.stop(entry.id)
        // A script gets a few seconds to end by itself before it is killed.
        try await wait(seconds: engine.runner.killGrace + 2) { !self.engine.isRunning(entry.id) }
        let now = engine.runs.run(run.id, job: entry.id) ?? run
        return ["run": describe(now), "stopped": .bool(now.status != .running)]
    }

    func runGroup(_ arguments: Arguments) async throws -> Value {
        let group = try group(try arguments.string("id"))
        let seconds = try wait(arguments)
        let mode: GroupRun.Mode
        switch try arguments.optionalString("mode") ?? "in_order" {
        case "in_order": mode = .inOrder
        case "together": mode = .together
        default: throw ToolFailure("mode must be in_order or together.")
        }
        guard group.hasValidSettings else {
            throw ToolFailure("\(group.fileName) has an error and has never been valid, so the group cannot be run until the file is fixed.")
        }
        guard !group.jobIDs.isEmpty else { throw ToolFailure("“\(group.name)” has no jobs.") }
        guard !engine.isRunningGroup(group.id) else {
            throw ToolFailure("“\(group.name)” is already being run. stop_group ends that run.")
        }
        guard engine.runGroup(group.id, mode: mode, byAgent: true) else {
            throw ToolFailure("Nothing was started: every job in “\(group.name)” is already running.")
        }
        try await wait(seconds: Double(seconds)) { !self.engine.isRunningGroup(group.id) }
        return [
            "group": describe(try self.group(group.id)),
            "finished": .bool(!engine.isRunningGroup(group.id)),
            "jobs": .array(engine.jobs.entries(in: group.id).map { describe($0) }),
        ]
    }

    func stopGroup(_ arguments: Arguments) async throws -> Value {
        let group = try group(try arguments.string("id"))
        guard engine.isRunningGroup(group.id) else { throw ToolFailure("“\(group.name)” is not being run.") }
        engine.stopGroup(group.id)
        try await wait(seconds: engine.runner.killGrace + 2) { !self.engine.isRunningGroup(group.id) }
        return [
            "group": describe(try self.group(group.id)),
            "stopped": .bool(!engine.isRunningGroup(group.id)),
            "jobs": .array(engine.jobs.entries(in: group.id).map { describe($0) }),
        ]
    }

    // MARK: Changing

    func createJob(_ arguments: Arguments) throws -> Value {
        // Everything is checked before anything is written.
        let name = try name(arguments)
        let description = try arguments.optionalString("description") ?? ""
        let run = try arguments.optionalString("run") ?? ""
        let args = try arguments.optionalStrings("args") ?? []
        let schedule = try schedule(arguments) ?? .manual
        let enabled = try arguments.optionalBool("enabled") ?? true
        let groupID = try arguments.optionalString("group")
        if let groupID { _ = try group(groupID) }
        let job = try engine.jobs.create(name: name, in: groupID) { job in
            job.description = description
            job.run = run
            job.arguments = args
            job.schedule = schedule
            job.enabled = enabled
        }
        return try current(job.id)
    }

    func updateJob(_ arguments: Arguments) throws -> Value {
        let entry = try job(arguments)
        guard entry.error == nil else {
            throw ToolFailure("\(entry.fileName) has an error, so it cannot be changed from here. Fix the file first. \(entry.error?.description ?? "")")
        }
        var job = entry.job
        if arguments.has("name") { job.name = try name(arguments) }
        if let description = try arguments.optionalString("description") { job.description = description }
        if let run = try arguments.optionalString("run") { job.run = run }
        if let args = try arguments.optionalStrings("args") { job.arguments = args }
        if let schedule = try schedule(arguments) {
            job.schedule = schedule
            if job.isManual { job.enabled = true }
        }
        if let enabled = try arguments.optionalBool("enabled") { job.enabled = enabled }
        guard job != entry.job else { return describe(entry) }
        try engine.jobs.update(job)
        return try current(job.id)
    }

    func deleteJob(_ arguments: Arguments) throws -> Value {
        let entry = try job(arguments)
        let affected = engine.jobs.dependents(of: [entry.id]).map { Value.string($0.id) }
        try engine.delete(entry.id)
        return ["triggers_removed_from": .array(affected), "deleted": .string(entry.id), "name": .string(entry.job.name)]
    }

    private static let busy = "The job is running, and a running job cannot be moved. Stop it first, or wait for it to end."

    func moveJob(_ arguments: Arguments) throws -> Value {
        let entry = try job(arguments)
        guard arguments.has("group") || arguments.has("position") else {
            throw ToolFailure("Give group, position or both.")
        }
        let position = try arguments.optionalInt("position")
        var id = entry.id
        if arguments.has("group") {
            let target = try arguments.optionalString("group") ?? ""
            if target.isEmpty {
                // Out of its group, to a file of its own.
                guard position == nil else { throw ToolFailure("position only applies to a job in a group.") }
                if entry.groupID != nil {
                    guard let moved = try engine.removeFromGroup(id) else { throw ToolFailure(Self.busy) }
                    id = moved
                }
            } else {
                _ = try group(target)
                if entry.groupID != target {
                    guard let moved = try engine.move(id, toGroup: target) else { throw ToolFailure(Self.busy) }
                    id = moved
                }
            }
        }
        if let position {
            guard let groupID = Job.groupID(of: id), let ids = engine.jobs.group(groupID)?.jobIDs, let from = ids.firstIndex(of: id) else {
                throw ToolFailure("position only applies to a job in a group.")
            }
            guard (1...ids.count).contains(position) else {
                throw ToolFailure("position must be between 1 and \(ids.count), the number of jobs in the group.")
            }
            try engine.jobs.reorder(groupID, from: from, to: position - 1)
        }
        return try current(id)
    }

    func createGroup(_ arguments: Arguments) throws -> Value {
        let made = try engine.jobs.createGroup(name: try name(arguments), description: try arguments.optionalString("description") ?? "")
        return describe(try group(made.id))
    }

    func updateGroup(_ arguments: Arguments, renameOnly: Bool = false) throws -> Value {
        let group = try group(try arguments.string("id"))
        let name = !renameOnly && !arguments.has("name") ? nil : try name(arguments)
        let description = !renameOnly ? try arguments.optionalString("description") : nil
        guard group.error == nil else {
            throw ToolFailure("\(group.fileName) has an error, so it cannot be changed from here. Fix the file first.")
        }
        if (name ?? group.name) != group.name || (description ?? group.description) != group.description {
            try engine.jobs.updateGroup(group.id, name: name, description: description)
        }
        return describe(try self.group(group.id))
    }

    func deleteGroup(_ arguments: Arguments) throws -> Value {
        let group = try group(try arguments.string("id"))
        let affected = engine.jobs.dependents(of: Set(group.jobIDs)).map { Value.string($0.id) }
        try engine.deleteGroup(group.id)
        return ["triggers_removed_from": .array(affected), "deleted": .string(group.id), "name": .string(group.name), "jobs_removed": .int(group.jobIDs.count)]
    }

    func writeScript(_ arguments: Arguments) throws -> Value {
        let entry = try job(arguments)
        let text = try arguments.string("text")
        guard let url = entry.job.scriptURL else {
            throw ToolFailure("“\(entry.job.name)” has no script path yet. Give it one with update_job (run), then write the script.")
        }
        guard text.utf8.count <= Self.mostScriptBytes else { throw ToolFailure("The script is too large.") }
        var isFolder: ObjCBool = false
        let existed = FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
        guard !isFolder.boolValue else { throw ToolFailure("\(url.path) is a folder.") }
        do {
            // Keeps an existing file's permissions; a new file is made executable.
            try ScriptDocument.write(text, to: url)
        } catch {
            throw ToolFailure("\(url.path) could not be written. \(error.localizedDescription)")
        }
        return ["path": .string(url.path), "created": .bool(!existed), "bytes": .int(text.utf8.count)]
    }
}

// MARK: The tools as the agent is told about them

extension SchedulerTools {
    private static func object(_ properties: [String: Value], required: [String] = []) -> Value {
        ["type": "object", "properties": .object(properties), "required": .array(required.map(Value.string))]
    }

    private static func text(_ description: String) -> Value { ["type": "string", "description": .string(description)] }
    private static func number(_ description: String) -> Value { ["type": "integer", "description": .string(description)] }
    private static func flag(_ description: String) -> Value { ["type": "boolean", "description": .string(description)] }

    private static let args: Value = [
        "type": "array",
        "items": ["type": "string"],
        "description": "Arguments passed to the script, each one as it is: no shell splits or expands them.",
    ]
    private static let jobID = text("The job's id, as list_jobs gives it: \"SCH-12\", or \"<group id>/<job>\" for a job in a group.")
    private static let groupID = text("The group's id, as list_jobs gives it.")
    private static let waitSeconds = number("How long to wait for the end before answering, in seconds, up to 600. Default 0: answer at once.")
    private static let clockFields: [String: Value] = [
        "at": text("Run at this time of day, 24-hour, such as \"09:30\"."),
        "days": [
            "type": "array",
            "items": ["type": "string", "enum": ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]],
            "description": "With at: only on these days. Left out, every day.",
        ],
        "every_minutes": number("Run every this many minutes, aligned to the clock (15 means :00, :15, :30, :45)."),
    ]
    private static let scheduleFields: [String: Value] = clockFields.merging([
        "start_triggers": [
            "type": "array",
            "description": "Replace all automatic triggers. Any one starts the job. Empty means manual. Each item has at (optional days), every_minutes or after_success (job id). Use instead of legacy scheduling fields.",
            "items": object(clockFields.merging(["after_success": jobID]) { first, _ in first }),
        ],
        "manual": flag("True for no schedule: the job runs only when it is started."),
    ]) { first, _ in first }

    private static let see: Tool.Annotations = [.readOnly, .closedWorld]
    private static let act: Tool.Annotations = [.readOnly(false), .openWorld]
    private static let add: Tool.Annotations = [.readOnly(false), .nonDestructive, .closedWorld]
    private static let change: Tool.Annotations = [.readOnly(false), .destructive, .closedWorld]

    static let instructions = """
        Scheduler runs scripts on this Mac: at a time of day, every few minutes, or only when started. \
        A job has one script and zero or more independent start_triggers, including after_success. A group holds jobs in a run order and can be run in order \
        (stopping at the first failure) or all together. Start with list_jobs to get the ids. \
        Jobs run as the person who owns this Mac, so create, change and run them only as they asked.
        """

    static let definitions: [Definition] = [
        Definition(
            tool: Tool(
                name: "list_jobs",
                description: "Lists every group and every job: ids, names, schedules, whether each is running, how its last run went and when it runs next.",
                inputSchema: object(["group": text("Only this group and its jobs.")]),
                title: "List jobs", annotations: see
            ),
            run: { try $0.listJobs($1) }
        ),
        Definition(
            tool: Tool(
                name: "get_job",
                description: "One job in full, with its latest runs.",
                inputSchema: object(["id": jobID, "runs": number("How many of its latest runs to include, up to 50. Default 5.")], required: ["id"]),
                title: "Get job", annotations: see
            ),
            run: { try $0.getJob($1) }
        ),
        Definition(
            tool: Tool(
                name: "list_runs",
                description: "A job's run history, newest first: when each run started, what started it, how it ended. Scheduler keeps the last 50.",
                inputSchema: object(["id": jobID, "limit": number("How many runs, up to 50. Default 20.")], required: ["id"]),
                title: "List runs", annotations: see
            ),
            run: { try $0.listRuns($1) }
        ),
        Definition(
            tool: Tool(
                name: "get_output",
                description: "What a run printed (standard output and error together). The latest run unless another is named; works while the run is still going.",
                inputSchema: object(
                    [
                        "id": jobID,
                        "run": text("A run id from list_runs. Left out, the latest run."),
                        "tail_lines": number("How many lines from the end, up to 5000. Default 200."),
                    ], required: ["id"]),
                title: "Get output", annotations: see
            ),
            run: { try $0.getOutput($1) }
        ),
        Definition(
            tool: Tool(
                name: "get_script",
                description: "The text of the script a job runs.",
                inputSchema: object(["id": jobID], required: ["id"]),
                title: "Get script", annotations: see
            ),
            run: { try $0.getScript($1) }
        ),
        Definition(
            tool: Tool(
                name: "run_job",
                description: "Starts a job now, whatever its schedule. With wait_seconds it waits for the end and returns the status and output; otherwise use get_output later.",
                inputSchema: object(["id": jobID, "wait_seconds": waitSeconds], required: ["id"]),
                title: "Run job", annotations: act
            ),
            run: { try await $0.runJob($1) }
        ),
        Definition(
            tool: Tool(
                name: "stop_job",
                description: "Stops a running job: its script and everything it started are asked to end, then killed after a few seconds.",
                inputSchema: object(["id": jobID], required: ["id"]),
                title: "Stop job", annotations: act
            ),
            run: { try await $0.stopJob($1) }
        ),
        Definition(
            tool: Tool(
                name: "run_group",
                description: "Runs a group's jobs. in_order: one after another, top to bottom, stopping at the first that fails. together: all at once; one failing does not stop the others.",
                inputSchema: object(
                    [
                        "id": groupID,
                        "mode": ["type": "string", "enum": ["in_order", "together"], "description": "Default in_order."],
                        "wait_seconds": waitSeconds,
                    ], required: ["id"]),
                title: "Run group", annotations: act
            ),
            run: { try await $0.runGroup($1) }
        ),
        Definition(
            tool: Tool(
                name: "stop_group",
                description: "Ends a group's run. In order: stops the job it has reached and leaves the rest. Together: stops every job it started.",
                inputSchema: object(["id": groupID], required: ["id"]),
                title: "Stop group", annotations: act
            ),
            run: { try await $0.stopGroup($1) }
        ),
        Definition(
            tool: Tool(
                name: "create_job",
                description: "Creates a job. Give start_triggers or a single legacy schedule. Defaults to manual. run is the path of the script; write_script can create it afterwards.",
                inputSchema: object(
                    [
                        "name": text("The job's name."),
                        "description": text("Multiline description. Empty clears it."),
                        "run": text("The script's path. May start with ~."),
                        "args": args,
                        "group": text("Put it at the end of this group. Left out, the job stands on its own."),
                        "enabled": flag("False to create it paused, so its schedule does not start it. Default true."),
                    ].merging(scheduleFields) { first, _ in first }, required: ["name"]),
                title: "Create job", annotations: add
            ),
            run: { try $0.createJob($1) }
        ),
        Definition(
            tool: Tool(
                name: "update_job",
                description: "Changes a job's name, description, script path, arguments, start triggers or whether it is paused. A supplied schedule replaces all triggers. Omit scheduling fields to preserve them.",
                inputSchema: object(
                    [
                        "id": jobID,
                        "name": text("A new name. The id stays the same."),
                        "description": text("Multiline description. Empty clears it."),
                        "run": text("A new script path."),
                        "args": args,
                        "enabled": flag("False pauses the job's schedule; true resumes it."),
                    ].merging(scheduleFields) { first, _ in first }, required: ["id"]),
                title: "Update job", annotations: change
            ),
            run: { try $0.updateJob($1) }
        ),
        Definition(
            tool: Tool(
                name: "delete_job",
                description: "Deletes a job and its run history, stopping it if it is running. A job on its own has its file moved to the Trash. The script is not touched.",
                inputSchema: object(["id": jobID], required: ["id"]),
                title: "Delete job", annotations: change
            ),
            run: { try $0.deleteJob($1) }
        ),
        Definition(
            tool: Tool(
                name: "move_job",
                description: "Moves a job into a group, out of its group, or to another place in its group's run order. Its id changes when its group does; the result has the new id. Run history moves with it. A running job cannot be moved.",
                inputSchema: object(
                    [
                        "id": jobID,
                        "group": text("The group to move it into (it goes to the end), or an empty string to take it out of its group."),
                        "position": number("Its place in the group's run order, 1 for first."),
                    ], required: ["id"]),
                title: "Move job", annotations: change
            ),
            run: { try $0.moveJob($1) }
        ),
        Definition(
            tool: Tool(
                name: "create_group",
                description: "Creates an empty group. create_job or move_job puts jobs in it.",
                inputSchema: object(["name": text("The group's name."), "description": text("Multiline description.")], required: ["name"]),
                title: "Create group", annotations: add
            ),
            run: { try $0.createGroup($1) }
        ),
        Definition(
            tool: Tool(
                name: "update_group",
                description: "Change a group's name or multiline description.",
                inputSchema: object(["id": groupID, "name": text("New name."), "description": text("Empty clears it.")], required: ["id"]),
                title: "Update group", annotations: change
            ),
            run: { try $0.updateGroup($1) }
        ),
        Definition(
            tool: Tool(
                name: "rename_group",
                description: "Renames a group. Its id and its jobs' ids stay the same.",
                inputSchema: object(["id": groupID, "name": text("The new name.")], required: ["id", "name"]),
                title: "Rename group", annotations: change
            ),
            run: { try $0.updateGroup($1, renameOnly: true) }
        ),
        Definition(
            tool: Tool(
                name: "delete_group",
                description: "Deletes a group with every job in it and their run history, stopping any that are running. The group's file is moved to the Trash. The scripts are not touched.",
                inputSchema: object(["id": groupID], required: ["id"]),
                title: "Delete group", annotations: change
            ),
            run: { try $0.deleteGroup($1) }
        ),
        Definition(
            tool: Tool(
                name: "write_script",
                description: "Replaces the text of the script a job runs, creating the file (executable) if it is not there. The job needs a script path first.",
                inputSchema: object(["id": jobID, "text": text("The whole script, starting with its #! line.")], required: ["id", "text"]),
                title: "Write script", annotations: change
            ),
            run: { try $0.writeScript($1) }
        ),
    ]

    /// A tool's result: the data itself, and the same as text for clients that only read text.
    nonisolated static func result(_ value: Value) -> CallTool.Result {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return .structured(value, content: [.text(text)])
    }

    /// A server that offers these tools for `engine`. Each connection, and the HTTP endpoint, gets its own.
    public static func makeServer(engine: Engine, version: String) async -> Server {
        let server = Server(
            info: Implementation(name: "scheduler", version: version, title: "Scheduler"),
            instructions: instructions
        )
        let tools = SchedulerTools(engine: engine)
        for definition in definitions {
            let run = definition.run
            await server.addTool(definition.tool) { arguments, _ in
                result(try await run(tools, Arguments(values: arguments)))
            }
        }
        return server
    }
}
