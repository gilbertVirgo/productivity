import Foundation
import SwiftData
import Core

/// A past row's task and the range to add for it (spec 2026-12-03).
public struct PastTime: Equatable, Sendable {
    public let taskID: UUID, projectID: UUID?, span: DateInterval
    public init(taskID: UUID, projectID: UUID?, span: DateInterval) { self.taskID = taskID; self.projectID = projectID; self.span = span }
}

/// Turning a ramble into today's plan (spec 2026-11-30 §4).
@MainActor
public enum DayPlanning {
    /// Active and Pending cards, in board order.
    public static func open(_ tasks: [TaskItem]) -> [TaskItem] {
        tasks.filter { $0.deletedAt == nil && $0.state != .done && $0.project?.archivedAt == nil }
            .sorted { ($0.state == .active ? 0 : 1, $0.sort, $0.createdAt) < ($1.state == .active ? 0 : 1, $1.sort, $1.createdAt) }
    }

    /// Matched tasks take the card's own title and project; unknown ids become new tasks; a repeated card is dropped.
    public static func match(_ parsed: [ParsedTask], open: [TaskItem]) -> [ParsedTask] {
        let byID = Dictionary(open.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen: Set<UUID> = []
        return parsed.compactMap { p in
            var p = p
            guard let id = p.taskID, let card = byID[id] else { p.taskID = nil; return p }
            guard seen.insert(id).inserted else { return nil }
            p.title = card.title; p.projectID = card.project?.id; p.newProject = nil
            return p
        }
    }

    /// Open cards that are neither in the ticked rows nor already added.
    public static func leftovers(_ open: [TaskItem], rows: [DraftTask], added: [UUID]) -> [TaskItem] {
        let used = Set(rows.filter(\.checked).compactMap(\.taskID) + added)
        return open.filter { !used.contains($0.id) }
    }

    /// Creates the new tasks, moves the plan's Pending cards to the top in order, and returns the plan's ids.
    public static func save(_ rows: [DraftTask], added: [UUID], projects: [Project], in ctx: ModelContext, now: Date) throws -> [UUID] {
        let all = try ctx.fetch(FetchDescriptor<TaskItem>())
        let cards = Dictionary(open(all).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let byID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var plan: [TaskItem] = []
        func include(_ t: TaskItem) { if !plan.contains(where: { $0.id == t.id }) { plan.append(t) } }
        for d in rows where d.checked && d.past == nil {
            if let id = d.taskID {
                if let t = cards[id] { include(t) } // finished or deleted elsewhere meanwhile: leave it out
                continue
            }
            let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let p = d.projectID.flatMap { byID[$0] }
            guard !title.isEmpty, p != nil || d.projectID == nil else { continue }
            let t = TaskItem(title: title, estimateMin: d.estimateMin, estimateGuessed: d.estimateMin != nil && d.estimateGuessed,
                             source: "voice", now: now)
            ctx.insert(t)
            t.project = p
            include(t)
        }
        for id in added { if let t = cards[id] { include(t) } }
        let pending = plan.filter { $0.state == .pending }
        let base = (all.map(\.sort).min() ?? 0) - pending.count
        for (i, t) in pending.enumerated() { t.sort = base + i; t.updatedAt = now }
        try ctx.save()
        return plan.map(\.id)
    }

    /// Past rows become done tasks, or mark their matched card done. Their time is added afterwards, by Add time (spec 2026-12-03).
    public static func savePast(_ rows: [DraftTask], projects: [Project], in ctx: ModelContext, now: Date) throws -> [PastTime] {
        let cards = Dictionary(open(try ctx.fetch(FetchDescriptor<TaskItem>())).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let byID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [PastTime] = []
        for d in rows where d.checked {
            guard let span = d.past else { continue }
            let t: TaskItem
            if let id = d.taskID {
                guard let c = cards[id] else { continue } // finished or deleted elsewhere meanwhile
                t = c
            } else {
                let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let p = d.projectID.flatMap { byID[$0] }
                guard !title.isEmpty, p != nil || d.projectID == nil else { continue }
                t = TaskItem(title: title, source: "voice", now: now)
                ctx.insert(t); t.project = p
            }
            t.doneAt = min(span.end, now); t.updatedAt = now
            out.append(PastTime(taskID: t.id, projectID: t.project?.id, span: span))
        }
        try ctx.save()
        return out
    }

    /// The plan's live cards, in plan order.
    public static func tasks(_ plan: DayPlan, in all: [TaskItem]) -> [TaskItem] {
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return plan.taskIDs.compactMap { byID[$0] }.filter { $0.deletedAt == nil && $0.project?.archivedAt == nil }
    }
}

extension DayPlanning {
    /// Done and total for the day line: the plan's cards plus anything else completed today; with no plan, Active plus completed.
    public static func counts(_ plan: DayPlan, tasks: [TaskItem], board: Board) -> (done: Int, total: Int) {
        let base = plan.isPlanned ? self.tasks(plan, in: tasks) : board.active
        let open = Set(base.filter { $0.state != .done }.map(\.id)).count
        return (board.doneToday.count, board.doneToday.count + open)
    }
}

/// Wrapping the day up (spec 2026-11-30 §5).
@MainActor
public enum WindDown {
    public enum Choice: String, CaseIterable, Sendable { case tomorrow, done, drop }

    /// Planned cards that aren't done; with no plan, the Active cards.
    public static func unfinished(_ plan: DayPlan, tasks: [TaskItem]) -> [TaskItem] {
        plan.isPlanned ? DayPlanning.tasks(plan, in: tasks).filter { $0.state != .done }
            : DayPlanning.open(tasks).filter { $0.state == .active }
    }

    /// Completed today, oldest first.
    public static func done(_ board: Board) -> [TaskItem] { board.doneToday.reversed() }

    /// Cards finished or deleted elsewhere in the meantime are left alone. Unchosen cards go to tomorrow.
    public static func apply(_ choices: [UUID: Choice], to tasks: [TaskItem], now: Date) {
        for t in tasks where t.deletedAt == nil && t.state != .done {
            switch choices[t.id] ?? .tomorrow {
            case .tomorrow: if t.state == .active { Board.toPending(t, now: now) }
            case .done: Board.complete(t, now: now)
            case .drop: Board.delete(t, now: now)
            }
        }
    }
}

/// What the run-down picture shows.
@MainActor
public struct Rundown {
    public struct Group: Identifiable, Sendable {
        public var id: UUID
        public var name: String
        public var colorHex: String
        public var sec: Int
        public var tasks: [String]
    }
    public static let maxTasks = 12

    public var totalSec: Int
    public var doneCount: Int
    /// Largest time first, at most `maxTasks` tasks in all.
    public var groups: [Group]
    /// Completed titles in completion order, for when project names are off; same cap.
    public var titles: [String]
    public var more: Int
    public var showsTime: Bool { totalSec >= 60 }

    public static func make(done: [TaskItem], lines: [WidgetSnapshot.Line]) -> Rundown {
        var groups = lines.map { Group(id: $0.id, name: $0.name, colorHex: $0.colorHex, sec: $0.todayFocusedSec, tasks: []) }
        for t in done {
            let id = t.project?.id ?? WidgetSnapshot.noGroup
            if let i = groups.firstIndex(where: { $0.id == id }) { groups[i].tasks.append(t.shownTitle) }
            else { groups.append(Group(id: id, name: t.project?.name ?? WidgetSnapshot.noGroupName, colorHex: t.project?.colorHex ?? WidgetSnapshot.noGroupColor, sec: 0, tasks: [t.shownTitle])) }
        }
        groups = groups.filter { $0.sec >= 60 || !$0.tasks.isEmpty }.sorted { ($1.sec, $0.name) < ($0.sec, $1.name) }
        var room = maxTasks
        for i in groups.indices {
            groups[i].tasks = Array(groups[i].tasks.prefix(room))
            room -= groups[i].tasks.count
        }
        groups = groups.filter { $0.sec >= 60 || !$0.tasks.isEmpty }
        return Rundown(totalSec: lines.reduce(0) { $0 + $1.todayFocusedSec }, doneCount: done.count, groups: groups,
                       titles: done.prefix(maxTasks).map(\.shownTitle), more: max(0, done.count - maxTasks))
    }
}
