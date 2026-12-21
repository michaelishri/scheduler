import Darwin
import Foundation
import Observation

/// Runs job scripts and records what they print.
@MainActor
@Observable
public final class JobRunner {
    /// The run in progress for each job that is running, by job id.
    public private(set) var running: [String: String] = [:]

    /// Run through the user's login shell so scripts see the same PATH as in Terminal.
    @ObservationIgnored public var useLoginShell = true
    /// How long Stop waits after asking politely before it kills the script.
    @ObservationIgnored public var killGrace: TimeInterval = 5
    /// Called when a run ends, with the job and run ids.
    @ObservationIgnored public var onFinish: ((String, String) -> Void)?

    private struct Active {
        let runID: String
        let pid: pid_t
        let reader: PipeReader
        var stopRequested = false
    }

    @ObservationIgnored private var active: [String: Active] = [:]
    @ObservationIgnored private let store: RunStore
    @ObservationIgnored private let now: () -> Date

    public init(store: RunStore, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.now = now
    }

    public func isRunning(_ jobID: String) -> Bool { running[jobID] != nil }

    /// Starts the job's script. Returns nil when the job is already running.
    @discardableResult
    public func start(_ job: Job, trigger: RunTrigger, cause: StartTrigger? = nil, sourceName: String? = nil, sourceRunID: String? = nil) -> RunRecord? {
        guard active[job.id] == nil else { return nil }
        let record = store.begin(jobID: job.id, trigger: trigger, at: now(), cause: cause, sourceName: sourceName, sourceRunID: sourceRunID)

        guard let script = job.scriptURL else {
            return fail(record, "No script has been chosen for this job.\n")
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: script.path, isDirectory: &isFolder), !isFolder.boolValue else {
            return fail(record, "Script not found: \(job.run)\n")
        }

        let child: ProcessLauncher.Child
        do {
            child = try launch(script, arguments: job.arguments)
        } catch {
            return fail(record, "Could not start the script. \(error)\n")
        }

        let (stream, continuation) = AsyncStream<Data>.makeStream()
        let reader = PipeReader(
            fd: child.outputFD,
            onData: { continuation.yield($0) },
            onEnd: { continuation.finish() }
        )
        active[job.id] = Active(runID: record.id, pid: child.pid, reader: reader)
        running[job.id] = record.id

        let jobID = job.id, runID = record.id, pid = child.pid
        Task { @MainActor [weak self, store] in
            let pump = Task { @MainActor in
                for await chunk in stream { store.append(runID, data: chunk) }
            }
            let status = await ProcessLauncher.waitForExit(pid)
            // The script has ended. Its last output normally arrives at once; if something it
            // started still holds the pipe open, stop listening rather than wait for that too.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { reader.cancel() }
            await pump.value
            self?.finished(jobID: jobID, runID: runID, status: status)
        }
        return record
    }

    /// Asks the script, and everything it started, to end; kills them if they have not after `killGrace`.
    public func stop(_ jobID: String) {
        guard var entry = active[jobID], !entry.stopRequested else { return }
        entry.stopRequested = true
        active[jobID] = entry
        killpg(entry.pid, SIGTERM)
        let pid = entry.pid, runID = entry.runID
        DispatchQueue.main.asyncAfter(deadline: .now() + killGrace) { [weak self] in
            MainActor.assumeIsolated {
                if self?.active[jobID]?.runID == runID { killpg(pid, SIGKILL) }
            }
        }
    }

    /// Ends every running script and records the runs as stopped. For when the app quits:
    /// scripts get `grace` seconds to finish cleanly, then whatever is left is killed, so nothing outlives the app.
    public func shutdown(grace: TimeInterval = 2) {
        guard !active.isEmpty else { return }
        let groups = active.values.map(\.pid)
        for (jobID, entry) in active {
            killpg(entry.pid, SIGTERM)
            entry.reader.cancel()
            store.finish(entry.runID, status: .stopped, exitCode: nil, signal: nil, at: now())
            running[jobID] = nil
        }
        active.removeAll()
        let deadline = Date().addingTimeInterval(grace)
        // killpg with signal 0 only asks whether anything in the group is still there.
        while Date() < deadline, groups.contains(where: { killpg($0, 0) == 0 }) {
            usleep(50_000)
        }
        for group in groups { killpg(group, SIGKILL) }
    }

    private func launch(_ script: URL, arguments: [String]) throws -> ProcessLauncher.Child {
        let environment = ProcessInfo.processInfo.environment
        let folder = script.deletingLastPathComponent().path
        let command = ScriptCommand.make(script: script, arguments: arguments, loginShell: useLoginShell)
        do {
            return try ProcessLauncher.launch(
                executable: command.executable, arguments: command.arguments, environment: environment, directory: folder
            )
        } catch let error as LaunchError where error.code == ENOEXEC && !useLoginShell {
            // An executable text file with no "#!" line: run it the way a shell would.
            return try ProcessLauncher.launch(
                executable: "/bin/sh", arguments: [script.path] + arguments, environment: environment, directory: folder
            )
        }
    }

    private func fail(_ record: RunRecord, _ message: String) -> RunRecord {
        store.append(record.id, text: message)
        store.finish(record.id, status: .failed, exitCode: nil, signal: nil, at: now())
        onFinish?(record.jobID, record.id)
        return store.run(record.id, job: record.jobID) ?? record
    }

    private func finished(jobID: String, runID: String, status: ExitStatus) {
        guard let entry = active[jobID], entry.runID == runID else { return }
        active[jobID] = nil
        running[jobID] = nil
        var result: RunStatus
        var exitCode: Int32?
        var signal: Int32?
        switch status {
        case .exited(let code):
            exitCode = code
            result = code == 0 ? .succeeded : .failed
        case .signaled(let number):
            signal = number
            result = .failed
        }
        if entry.stopRequested {
            // Clear out anything the script left running.
            killpg(entry.pid, SIGKILL)
            result = .stopped
        }
        store.finish(runID, status: result, exitCode: exitCode, signal: signal, at: now())
        onFinish?(jobID, runID)
    }
}
