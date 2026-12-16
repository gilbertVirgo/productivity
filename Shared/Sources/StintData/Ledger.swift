import Foundation
import SwiftData
import Core
import os

public enum LedgerError: Error { case insufficientPoints }

@MainActor
public enum Ledger {
    private static let log = Logger(subsystem: "dev.stint", category: "ledger")
    private static func enc<T: Encodable>(_ v: T) throws -> Data { try JSONEncoder().encode(v) }
    private static func dec<T: Decodable>(_ d: Data) -> [T] { (try? JSONDecoder().decode([T].self, from: d)) ?? [] }

    public static func checkpoint(_ ctx: ModelContext, record: SessionRecord, events: [SessionEvent], allowAdded: [AllowEntry], at: Date) throws {
        let e = try enc(events), a = try enc(allowAdded)
        record.eventsData = e
        record.allowAddedData = a
        record.updatedAt = at
        try ctx.save()
    }

    public static func task(_ ctx: ModelContext, _ id: UUID?) -> TaskItem? {
        guard let id else { return nil }
        return (try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == id })))?.first
    }

    /// Each task's current group, for `Credit.parts` (spec 2026-12-15 §2.2). Tasks not here yet have none.
    public static func groups(_ ctx: ModelContext) -> (UUID) -> UUID? {
        let byTask = Dictionary(((try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? []).map { ($0.id, $0.project?.id) }, uniquingKeysWith: { a, _ in a })
        return { byTask[$0] ?? nil }
    }

    /// Opens a stretch on a task (spec 2026-11-26 §3, 2026-12-15 §2.2): no project, no planned length (stored as 0, sent as null),
    /// no allowlist snapshot. `projectID` only for a marker that stands for an old stint.
    public static func openStretch(_ ctx: ModelContext, taskID: UUID?, projectID: UUID? = nil, startedAt: Date) throws -> SessionRecord {
        let r = SessionRecord(projectID: projectID, firstTaskID: taskID, plannedMin: 0, startedAt: startedAt, allowData: Data("[]".utf8))
        ctx.insert(r)
        try ctx.save()
        return r
    }

    /// Closes a stretch and brings `day`'s points up to date (spec §4). `now` stamps `updatedAt`: a backdated
    /// end can be earlier than the last checkpoint, and the server drops updates older than what it has.
    @discardableResult
    public static func closeStretch(_ ctx: ModelContext, record: SessionRecord, result: StretchResult,
                                    day: DateInterval, allowanceSec: Int, now: Date) throws -> [PointLine] {
        guard record.endedAt == nil else { return [] }
        let t = result.totals
        record.focusedSec = t.focusedSec; record.offtaskSec = t.offtaskSec; record.breakSec = t.breakSec
        record.idleSec = t.idleSec; record.sleepSec = t.sleepSec
        record.endedAt = result.endedAt
        record.endKind = result.end.rawValue
        record.eventsData = try enc(result.events)
        record.updatedAt = max(now, record.updatedAt)
        record.syncedAt = nil
        try ctx.save()

        let start = day.start, end = day.end, added = Ledger.added // added time earns no points
        let closed = try ctx.fetch(FetchDescriptor<SessionRecord>(
            predicate: #Predicate { $0.endedAt != nil && $0.startedAt >= start && $0.startedAt < end && $0.device != added }))
        let today = closed.reduce(SessionTotals()) {
            $0 + SessionTotals(focusedSec: $1.focusedSec, offtaskSec: $1.offtaskSec, breakSec: $1.breakSec)
        }
        var written: [PointKind: Int] = [:]
        for e in try ctx.fetch(FetchDescriptor<PointEvent>(predicate: #Predicate { $0.at >= start && $0.at < end })) {
            if let k = PointKind(rawValue: e.kind), [.focus, .offtask, .breakOver].contains(k) { written[k, default: 0] += e.delta }
        }
        let lines = dayPoints(today: today, allowanceSec: allowanceSec, written: written)
        let at = min(result.endedAt, end.addingTimeInterval(-1)) // a midnight split ends at the next day's first second
        let note = task(ctx, record.firstTaskID)?.project?.name ?? ""
        for l in lines { ctx.insert(PointEvent(at: at, delta: l.delta, kind: l.kind.rawValue, refID: record.id, note: note)) }
        try ctx.save()
        return lines
    }

    /// Closes stretches left open by a quit or crash at their last checkpoint; returns their ids so the caller
    /// can end the phone's Live Activity.
    @discardableResult
    public static func recoverOrphans(_ ctx: ModelContext, now: Date, allowanceSec: Int = 3600) throws -> [UUID] {
        let open = (try? ctx.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.endedAt == nil && $0.device == "mac" }))) ?? []
        let cal = PeriodCalendar(timeZone: .current)
        var closed: [UUID] = []
        for r in open {
            let end = r.updatedAt
            let events = (dec(r.eventsData) as [SessionEvent]).filter { $0.at <= end }
            let result = StretchResult(taskID: r.firstTaskID ?? r.id, startedAt: r.startedAt, endedAt: end, end: .stopped,
                                       events: events, totals: sessionTotals(start: r.startedAt, end: end, events: events))
            do {
                try closeStretch(ctx, record: r, result: result, day: cal.dayInterval(containing: r.startedAt),
                                 allowanceSec: allowanceSec, now: now)
                closed.append(r.id)
            } catch { log.error("recoverOrphans failed for \(r.id): \(error)") }
        }
        return closed
    }

    public static func balance(_ ctx: ModelContext) -> Int {
        ((try? ctx.fetch(FetchDescriptor<PointEvent>())) ?? []).reduce(0) { $0 + $1.delta }
    }

    public static func redeem(_ ctx: ModelContext, treat: Treat, at: Date) throws {
        guard canRedeem(cost: treat.cost, balance: balance(ctx)) else { throw LedgerError.insufficientPoints }
        ctx.insert(PointEvent(at: at, delta: -treat.cost, kind: PointKind.redeem.rawValue, refID: treat.id, note: treat.name))
        try ctx.save()
    }

    /// Credited (spec 2026-12-01 change project §5): never use it for the merge or points.
    public static func summaries(_ ctx: ModelContext, since: Date) -> [SessionSummary] {
        parts(ctx, since: since).map(\.summary)
    }

    public static func breakUsedSec(_ ctx: ModelContext, in interval: DateInterval) -> Int {
        Core.breakSec(summaries(ctx, since: interval.start), in: interval)
    }
}

public extension ModelContext {
    func saveLogged() {
        do { try save() } catch { Logger(subsystem: "dev.stint", category: "ui").error("save: \(error)") }
    }
}
