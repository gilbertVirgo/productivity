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

