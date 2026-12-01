import Foundation
import SwiftData
import Core

/// Time that is already somebody's, with its project, for the forms.
public struct Taken: Equatable, Sendable {
    public var projectID: UUID, span: DateInterval
    public init(projectID: UUID, span: DateInterval) { self.projectID = projectID; self.span = span }
}

// MARK: added time (spec 2026-11-30 add time §3, §4)

public extension Ledger {
    /// `session.device` of time added afterwards. Neither device's: the merge never looks at it, the newest edit wins.
    nonisolated static let added = "added"

    /// Added time that still stands. A removed row has zero length, because remote deletes aren't pulled.
    static func addedRows(_ ctx: ModelContext) -> [SessionRecord] {
        records(ctx, device: added, since: .distantPast).filter { r in r.endedAt.map { $0 > r.startedAt } ?? false }
    }

    private static func span(_ r: SessionRecord) -> DateInterval { DateInterval(start: r.startedAt, end: max(r.startedAt, r.endedAt ?? r.startedAt)) }

    @discardableResult
    static func addTime(_ ctx: ModelContext, projectID: UUID, in asked: DateInterval, taken: [DateInterval], now: Date) throws -> [SessionRecord] {
        let rows = freeTime(in: asked, occupied: taken + addedRows(ctx).map(span)).map { insert(ctx, projectID, $0, createdAt: now, now: now) }
        try ctx.save()
        return rows
    }

    private static func insert(_ ctx: ModelContext, _ projectID: UUID, _ s: DateInterval, createdAt: Date, now: Date) -> SessionRecord {
        let r = SessionRecord(projectID: projectID, firstTaskID: nil, plannedMin: 0, startedAt: s.start, allowData: Data("[]".utf8))
        r.device = added; r.endKind = StretchEnd.stopped.rawValue; r.createdAt = createdAt
        set(r, s, now: now)
        ctx.insert(r)
        return r
    }

    private static func set(_ r: SessionRecord, _ s: DateInterval, now: Date) {
        r.startedAt = s.start; r.endedAt = s.end
        r.setTotals(sessionTotals(start: s.start, end: s.end, events: []))
        r.updatedAt = max(now, r.updatedAt.addingTimeInterval(0.001))
        r.syncedAt = nil
    }

    static func removeAdded(_ ctx: ModelContext, _ r: SessionRecord, now: Date) throws {
        set(r, DateInterval(start: r.startedAt, duration: 0), now: now)
        try ctx.save()
    }

    /// Gives back what was recorded after all, on the other device. Only ever takes time away, and the same on both devices.
    @discardableResult
    static func trimAdded(_ ctx: ModelContext, recorded: [DateInterval], now: Date) throws -> Bool {
        let since = now.addingTimeInterval(-settleWindow)
        var kept: [DateInterval] = [], changed = false
        // The same instant can differ by a fraction of a millisecond between devices: let that much overlap.
        func shrunk(_ s: [DateInterval]) -> [DateInterval] {
            s.filter { $0.duration > 2 * Stint.tie }.map { DateInterval(start: $0.start + Stint.tie, end: $0.end - Stint.tie) }
        }
        let occupied = shrunk(recorded)
        let rows = addedRows(ctx).filter { $0.startedAt >= since }
            .sorted { $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.id.uuidString < $1.id.uuidString }
        for r in rows {
            let was = span(r), free = freeTime(in: was, occupied: occupied + shrunk(kept))
            guard free != [was], was.duration >= 60 || !free.isEmpty else { kept.append(was); continue }
            changed = true
            set(r, free.first ?? DateInterval(start: was.start, duration: 0), now: now)
            for p in free.dropFirst() {
                let id = SyncIDs.derived(r.id, "added", Int(p.start.timeIntervalSince1970.rounded()))
                guard try ctx.fetchCount(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })) == 0 else { continue }
                insert(ctx, r.projectID, p, createdAt: r.createdAt, now: now).id = id
            }
            kept += free
        }
        if changed { try ctx.save() }
        return changed
    }

    /// Seconds from the start of the earliest added row of a chain leading straight into a stint of the same project to that stint's
    /// start, so `startedAt - adjoining` is where the added time really begins. 0 when nothing adjoins.
    static func adjoining(_ ctx: ModelContext, projectID: UUID, startedAt: Date) -> TimeInterval {
        let rows = addedRows(ctx).filter { $0.projectID == projectID }
        var start = startedAt
        while let r = rows.first(where: { abs($0.endedAt!.timeIntervalSince(start)) <= Stint.tie && $0.startedAt < start }) { start = r.startedAt }
        return startedAt.timeIntervalSince(start)
    }
}
