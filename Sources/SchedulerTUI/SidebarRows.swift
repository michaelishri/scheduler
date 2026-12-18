import Foundation
import SchedulerControl
import SchedulerCore

/// What the sidebar lists: the groups with their jobs, or every job by what it did last.
public enum SidebarMode: String, CaseIterable, Sendable {
    case groups = "Groups"
    case activity = "Activity"
}

/// What the main pane shows: one job, or one group.
public enum Shown: Hashable, Sendable {
    case job(String)
    case group(String)
}

/// One line of the sidebar.
public enum SidebarRow: Equatable, Sendable {
    /// A small heading: "JOBS", "RUNNING", "TODAY".
    case heading(String)
    case group(GroupEntry, running: Int, failed: Int, expanded: Bool)
    /// A job. `detail` is its second line; `indented` when it is listed under its group.
    case job(JobEntry, status: JobStatus, detail: String, indented: Bool)

    /// What picking this row shows. A heading cannot be picked.
    public var target: Shown? {
        switch self {
        case .heading: nil
        case .group(let group, _, _, _): .group(group.id)
        case .job(let entry, _, _, _): .job(entry.id)
        }
    }
}

/// Every job, whichever group it is in, sorted by what it did last. The same rule as the app's Activity list.
public enum Activity {
    public enum Bucket: String, CaseIterable, Sendable {
        case running = "Running"
        case today = "Today"
        case earlier = "Earlier"
        case never = "Not run yet"
    }

    public struct Item: Equatable, Sendable {
        public let entry: JobEntry
        public let latest: RunRecord?
        public let bucket: Bucket
    }

    /// Running first, then by when each job last ran, newest first; jobs that have never run come last, by name.
    @MainActor
    public static func items(_ session: any SchedulerSession, now: Date = .now, calendar: Calendar = .current) -> [Item] {
        let items = session.entries.map { entry -> Item in
            let latest = session.latest(entry.id)
            let bucket: Bucket
            if let latest {
                bucket = latest.status == .running ? .running : calendar.isDate(latest.start, inSameDayAs: now) ? .today : .earlier
            } else {
                bucket = .never
            }
            return Item(entry: entry, latest: latest, bucket: bucket)
        }
        func rank(_ bucket: Bucket) -> Int { Bucket.allCases.firstIndex(of: bucket) ?? 0 }
        return items.sorted { a, b in
            if a.bucket != b.bucket { return rank(a.bucket) < rank(b.bucket) }
            if let first = a.latest, let second = b.latest, first.start != second.start { return first.start > second.start }
            return (a.entry.job.name.lowercased(), a.entry.id) < (b.entry.job.name.lowercased(), b.entry.id)
        }
    }
}

extension SidebarRow {
    /// The sidebar's lines for a session, top to bottom.
    @MainActor
    public static func rows(
        _ session: any SchedulerSession, mode: SidebarMode, collapsed: Set<String>,
        now: Date = .now, calendar: Calendar = .current
    ) -> [SidebarRow] {
        switch mode {
        case .groups:
            // One heading over everything, as in the app; loose jobs follow the groups.
            var rows: [SidebarRow] = [.heading("JOBS")]
            for group in session.groups {
                let members = session.entries(in: group.id)
                let expanded = !collapsed.contains(group.id)
                rows.append(.group(
                    group,
                    running: members.filter { session.isRunning($0.id) }.count,
                    failed: members.filter { session.status(of: $0.id) == .failed }.count,
                    expanded: expanded
                ))
                guard expanded else { continue }
                rows += members.map { .job($0, status: session.status(of: $0.id), detail: $0.scheduleLine, indented: true) }
            }
            rows += session.looseEntries.map { .job($0, status: session.status(of: $0.id), detail: $0.scheduleLine, indented: false) }
            return rows
        case .activity:
            var rows: [SidebarRow] = []
            var bucket: Activity.Bucket?
            for item in Activity.items(session, now: now, calendar: calendar) {
                if item.bucket != bucket {
                    bucket = item.bucket
                    rows.append(.heading(item.bucket.rawValue.uppercased()))
                }
                let group = item.entry.groupID.flatMap { session.group($0)?.name }
                rows.append(.job(
                    item.entry, status: session.status(of: item.entry.id),
                    detail: item.entry.activityLine(latest: item.latest, group: group, now: now, calendar: calendar),
                    indented: false
                ))
            }
            return rows
        }
    }
}
