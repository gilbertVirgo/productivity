import Foundation
import SwiftData
import Core
import os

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

    /// An edit of added time that is saved whole or not at all. It is made in a context of its own, thrown away if it fails:
    /// after a failed save `rollback()` isn't enough. macOS 26.6 keeps changed values and new rows, and the next save writes them;
    /// iOS 27.2 gives changed values back, but still writes the new rows unless something was fetched in between.
    /// Whatever is unsaved in `ctx` (a checkpoint, a project being typed into, a pull halfway) is saved first, so the edit sees
    /// it; if that throws, the edit isn't begun. Afterwards the rows held in `ctx` are brought up to date.
    static func whole<T>(_ ctx: ModelContext, _ edit: (ModelContext) throws -> T) throws -> T {
        try ctx.save()
        let own = ModelContext(ctx.container)
        own.autosaveEnabled = false
        let done = try edit(own)
        let device = added
        do { _ = try ctx.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.device == device })) }
        catch { Logger(subsystem: "dev.stint", category: "ledger").error("after added: \(error)") } // saved all the same
        return done
    }

    @discardableResult
    static func addTime(_ ctx: ModelContext, projectID: UUID, in asked: DateInterval, taken: [DateInterval], device: String, now: Date) throws -> [SessionRecord] {
        let rows = freeTime(in: asked, occupied: taken + addedRows(ctx).map(span)).map { insert(ctx, projectID, $0, createdAt: now, device: device, now: now) }
        try ctx.save()
        return rows
    }

    private static func insert(_ ctx: ModelContext, _ projectID: UUID, _ s: DateInterval, createdAt: Date, device: String, now: Date) -> SessionRecord {
        let r = SessionRecord(projectID: projectID, firstTaskID: nil, plannedMin: 0, startedAt: s.start, allowData: Data("[]".utf8))
        r.device = added; r.endKind = StretchEnd.stopped.rawValue; r.createdAt = createdAt
        set(r, s, device: device, now: now)
        ctx.insert(r)
        return r
    }

    /// Stamps `updatedAt` on a whole ms (what the wire keeps), after the row's last stamp and not before `now`. Even ms for the
    /// Mac and odd for the phone, so two devices editing at the same instant never tie and last-write-wins always has a winner.
    private static func set(_ r: SessionRecord, _ s: DateInterval, device: String, now: Date) {
        r.startedAt = s.start; r.endedAt = s.end
        r.setTotals(sessionTotals(start: s.start, end: s.end, events: []))
        func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }
        var m = max(ms(now), ms(r.updatedAt) + 1)
        if m & 1 != (device == mac ? 0 : 1) { m += 1 }
        r.updatedAt = Date(timeIntervalSince1970: Double(m) / 1000)
        r.syncedAt = nil
    }

    /// `r` may be held in another context than the one it is removed in.
    static func removeAdded(_ ctx: ModelContext, _ r: SessionRecord, device: String, now: Date) throws {
        let id = r.id
        guard let r = try ctx.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })).first else { return }
        set(r, DateInterval(start: r.startedAt, duration: 0), device: device, now: now)
        try ctx.save()
    }

    /// Gives back what was recorded after all, on the other device. Only ever takes time away, and the same on both devices.
    /// A row is left alone unless something overlaps it by more than `Stint.tie`: times lose fractions of a millisecond on the
    /// wire, and cutting at exact edges (not inside the tie) leaves both devices slack to agree. Run it in `whole`, so one that can't be saved is undone.
    @discardableResult
    static func trimAdded(_ ctx: ModelContext, recorded: [DateInterval], device: String, now: Date) throws -> Bool {
        let since = now.addingTimeInterval(-settleWindow)
        var kept: [DateInterval] = [], changed = false // only spans that rows really hold
        func ms(_ d: Date) -> Double { (d.timeIntervalSince1970 * 1000).rounded() }
        let rows = addedRows(ctx).filter { $0.startedAt >= since }.sorted {
            ms($0.createdAt) != ms($1.createdAt) ? ms($0.createdAt) < ms($1.createdAt)
                : ms($0.startedAt) != ms($1.startedAt) ? ms($0.startedAt) > ms($1.startedAt) : $0.id.uuidString < $1.id.uuidString
        }
        for r in rows {
            let was = span(r)
            let hits = (recorded + kept).filter { $0.duration > 0 && min($0.end, was.end).timeIntervalSince(max($0.start, was.start)) > Stint.tie }
            guard !hits.isEmpty else { kept.append(was); continue }
            let free = freeTime(in: was, occupied: hits)
            changed = true
            set(r, free.first ?? DateInterval(start: was.start, duration: 0), device: device, now: now)
            if let first = free.first { kept.append(first) }
            for p in free.dropFirst() {
                let id = SyncIDs.derived(r.id, "added", Int((p.start.timeIntervalSince1970 * 1000).rounded()))
                guard try ctx.fetchCount(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })) == 0 else { continue }
                insert(ctx, r.projectID, p, createdAt: r.createdAt, device: device, now: now).id = id
                kept.append(p)
            }
        }
        if changed { try ctx.save() }
        return changed
    }

    /// Where the chain of added rows leading straight into a stint of the same project begins: the earliest such row's start,
    /// or `startedAt` when nothing adjoins.
    static func chainStart(_ ctx: ModelContext, projectID: UUID, startedAt: Date) -> Date {
        let rows = addedRows(ctx).filter { $0.projectID == projectID }
        var start = startedAt
        while let r = rows.first(where: { abs($0.endedAt!.timeIntervalSince(start)) <= Stint.tie && $0.startedAt < start }) { start = r.startedAt }
        return start
    }

    /// Seconds from `chainStart` to the stint's start, fractions kept: for showing where the time really begins ("since").
    /// Never add it to a total; use `leadSec`.
    static func adjoining(_ ctx: ModelContext, projectID: UUID, startedAt: Date) -> TimeInterval {
        startedAt.timeIntervalSince(chainStart(ctx, projectID: projectID, startedAt: startedAt))
    }

    /// Whole seconds of added time to add to a running stint's totals (dial, Live Activity, any running figure). Core's
    /// whole-second rule floors both ends, so the stint's totals plus this are exactly the span from the chain's start.
    static func leadSec(_ ctx: ModelContext, projectID: UUID, startedAt: Date) -> Int {
        sessionTotals(start: chainStart(ctx, projectID: projectID, startedAt: startedAt), end: startedAt, events: []).focusedSec
    }
}
