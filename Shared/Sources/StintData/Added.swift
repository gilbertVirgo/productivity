import Foundation
import SwiftData
import Core
import os

/// Time that is already somebody's, with its task and group (or recorded project), for the forms.
public struct Taken: Equatable, Sendable {
    public var projectID: UUID?, taskID: UUID?, span: DateInterval
    /// A Mac stint that isn't responding and that nothing here has ended: when it was last seen. It runs on to now, and no time
    /// after this can be added until it is stopped, because when the Mac wakes its stint covers the sleep too.
    public var seen: Date?
    public init(projectID: UUID?, taskID: UUID? = nil, span: DateInterval, seen: Date? = nil) {
        self.projectID = projectID; self.taskID = taskID; self.span = span; self.seen = seen
    }
    /// What it is named for: its task, else its group. A zero id (named as nothing known) when neither.
    public var who: UUID { taskID ?? projectID ?? WidgetSnapshot.noGroup }
}

// MARK: what is recorded (spec 2026-11-30 add time §4)

/// A device pushes before it settles, so a stint it is about to cut reaches the other one whole, and what is trimmed off added
/// time by such a stint never comes back. So the other device's stints count as their owner will leave them.
/// `sure` (to trim): only what can't turn out otherwise. A piece the owner keeps after a cut reaches here as a row of its own,
/// and takes its time then. Not `sure` (to say what is free): those pieces too, so nothing is added that they will take.
public extension Ledger {
    /// Closed by nobody (`auto`), only the first piece is left.
    private static func settled(_ s: Stint, origin: Date, ours: [Stint], now: Date, auto: Bool, othersWinTies: Bool) -> [DateInterval] {
        let pieces = s.yielding(to: ours, origin: origin, now: now, auto: auto, tailMin: nil, othersWinTies: othersWinTies)
        let spans = pieces?.map { ($0.start, $0.end) } ?? [(s.startedAt, s.endedAt ?? now)]
        return spans.map { DateInterval(start: $0, end: max($0, $1)) }
    }

    private static func atMidnight(_ end: Date, _ cal: PeriodCalendar) -> Bool { end == cal.dayInterval(containing: end).start }

    /// When an open phone stint really ended: at something newer, or at midnight. nil while it is still running.
    static func phoneEnd(_ r: SessionRecord, own: [SessionRecord], phones: [SessionRecord], now: Date, calendar cal: PeriodCalendar) -> Date? {
        let newer = own.first { $0.startedAt.timeIntervalSince(r.startedAt) >= -Stint.tie }?.startedAt
        let next = phones.first { $0.startedAt > r.startedAt }?.startedAt
        return [newer, next, r.end(asOf: now, cal)].compactMap { $0 }.min().map { max($0, r.startedAt) }
    }

    /// Everything recorded, on the Mac. The phone never keeps a piece that has to be judged by use, so not `sure` is exactly what
    /// it will keep. The window reaches past the earliest day time can be added to (6 days before today).
    static func recordedOnMac(_ ctx: ModelContext, sure: Bool, now: Date, calendar cal: PeriodCalendar) -> [Taken] {
        let since = now.addingTimeInterval(-settleWindow)
        let own = records(ctx, device: mac, since: since), phones = records(ctx, device: phone, since: since)
        let ours = own.map { $0.stint(asOf: now, cal) } // Stop markers too
        func left(_ r: SessionRecord) -> [DateInterval] {
            // One that runs is never stale: the phone has no heartbeat, so it goes on to now.
            let end = max(r.startedAt, r.endedAt ?? phoneEnd(r, own: own, phones: phones, now: now, calendar: cal) ?? now)
            // No end, or one given here: it may have been stopped long before, out of reach. What it last said is sure, no more.
            let given = endGiven(r, at: end, among: own + phones, cal)
            if sure, r.endedAt == nil || given { return [DateInterval(start: r.startedAt, end: min(end, max(r.startedAt, r.events.last?.at ?? r.startedAt)))] }
            guard r.endedAt != nil else { return [DateInterval(start: r.startedAt, end: end)] }
            return settled(r.stint(asOf: now, cal), origin: origin(of: r, in: phones, cal), ours: ours, now: now,
                           auto: sure || atMidnight(end, cal), othersWinTies: true)
        }
        // A stint of the phone's whose end only this Mac gave may still change what one ended here by hand keeps (item 4): until its
        // own end comes, only what is before the first of the phone's newer stints there is sure.
        let waiting = phones.filter { r in r.endedAt.map { endGiven(r, at: $0, among: own + phones, cal) } ?? true }
        func mine(_ r: SessionRecord) -> DateInterval {
            let end = max(r.startedAt, r.endedAt ?? now)
            guard sure, r.endedAt != nil, !atMidnight(end, cal) else { return DateInterval(start: r.startedAt, end: end) }
            let begun: Date = origin(of: r, in: own, cal)
            let newer = phones.filter { $0.startedAt.timeIntervalSince(begun) > Stint.tie && $0.startedAt < end && ($0.endedAt ?? end) >= r.startedAt }
            guard newer.contains(where: { w in waiting.contains { $0.id == w.id } }), let first = newer.map(\.startedAt).min() else {
                return DateInterval(start: r.startedAt, end: end)
            }
            return DateInterval(start: r.startedAt, end: max(r.startedAt, first))
        }
        return (own.map { Taken(projectID: $0.projectID, taskID: $0.firstTaskID, span: mine($0)) }
                + phones.flatMap { r in left(r).map { Taken(projectID: r.projectID, taskID: r.firstTaskID, span: $0) } }).filter { $0.span.duration > 0 }
    }

    /// Everything recorded, on the phone. Whether the Mac was used enough to keep a piece after a stint of the phone's can't be told
    /// from here, so one that midnight closed, or that still runs, counts up to that stint, as it does while it runs.
    /// - mine: ids in the store that the feed may list too.
    static func recordedOnPhone(_ ctx: ModelContext, feed: SessionFeed, mine: Set<UUID>, sure: Bool, now: Date, calendar cal: PeriodCalendar) -> [Taken] {
        let own = records(ctx, device: phone, since: .distantPast), ours = own.map { $0.stint(asOf: now, cal) }
        let rows = feed.rows.filter { !mine.contains($0.sessionID) }
        func origin(_ start: Date, _ project: UUID?, _ task: UUID?) -> Date { // as Ledger.origin, from the feed
            var start = start
            while start == cal.dayInterval(containing: start).start,
                  let before = rows.filter({ $0.projectID == project && $0.firstTaskID == task && $0.startedAt < start }).max(by: { $0.startedAt < $1.startedAt }) { start = before.startedAt }
            return start
        }
        var out = own.map { Taken(projectID: $0.projectID, taskID: $0.firstTaskID, span: DateInterval(start: $0.startedAt, end: max($0.startedAt, $0.end(asOf: now, cal) ?? now))) }
        for r in rows {
            guard var end = r.endedAt else { continue }
            // The Mac ends its rows at midnight, so one ended past a midnight was ended here (superseded) while it was quiet. Only up
            // to that midnight is sure: what it keeps after reaches here as rows of their own.
            if sure { end = min(end, max(r.startedAt, cal.dayInterval(containing: r.startedAt).end)) }
            out += settled(Stint(id: r.sessionID, startedAt: r.startedAt, endedAt: end), origin: origin(r.startedAt, r.projectID, r.firstTaskID), ours: ours, now: now,
                           auto: sure || atMidnight(end, cal), othersWinTies: false).map { Taken(projectID: r.projectID, taskID: r.firstTaskID, span: $0) }
        }
        if let r = feed.running, !mine.contains(r.id),
           let left = settled(Stint(id: r.id, startedAt: r.startedAt, endedAt: nil), origin: origin(r.startedAt, r.projectID, r.firstTaskID), ours: ours, now: now,
                              auto: true, othersWinTies: false).first {
            // To trim: it may have gone quiet long before that, or have been stopped since it was last heard of. To add: it covers
            // the sleep once it wakes, so it runs on until something here ends it, where the merge will end it (spec §4).
            let end = sure ? min(left.end, r.lastSeen) : left.end
            let seen = !sure && r.isStale(at: now) && left.end >= now ? r.lastSeen : nil
            out.append(Taken(projectID: r.projectID, taskID: r.firstTaskID, span: DateInterval(start: r.startedAt, end: max(r.startedAt, end)), seen: seen))
        }
        return out.filter { $0.span.duration > 0 }
    }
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

    /// An edit of sessions that is saved whole or not at all. It is made in a context of its own, thrown away if it fails:
    /// after a failed save `rollback()` isn't enough. macOS 26.6 keeps changed values and new rows, and the next save writes them;
    /// iOS 27.2 gives changed values back, but still writes the new rows unless something was fetched in between.
    /// Whatever is unsaved in `ctx` (a checkpoint, a project being typed into, a pull halfway) is saved first, so the edit sees
    /// it; if that throws, the edit isn't begun. Afterwards the rows held in `ctx` are brought up to date.
    static func whole<T>(_ ctx: ModelContext, _ edit: (ModelContext) throws -> T) throws -> T {
        try ctx.save()
        let own = ModelContext(ctx.container)
        own.autosaveEnabled = false
        let done = try edit(own)
        do { _ = try ctx.fetch(FetchDescriptor<SessionRecord>()) }
        catch { Logger(subsystem: "dev.stint", category: "ledger").error("after edit: \(error)") } // saved all the same
        return done
    }

    @discardableResult
    /// - taskID: the task the time was spent on (Started earlier, a spoken past task), kept in `first_task_id` by every piece; then
    ///   `projectID` is left out (spec 2026-12-15 §2.2). Without one, the rows are the group's (Add time's form).
    static func addTime(_ ctx: ModelContext, projectID: UUID?, in asked: DateInterval, taken: [DateInterval], device: String, now: Date,
                        taskID: UUID? = nil) throws -> [SessionRecord] {
        let projectID = taskID == nil ? projectID : nil
        let rows = freeTime(in: asked, occupied: taken + addedRows(ctx).map(span)).map { insert(ctx, projectID, $0, taskID: taskID, createdAt: now, device: device, now: now) }
        // A move laid over this time before (moved, removed and added again; or the stint it moved was cut away) would catch it:
        // a move back in the same save keeps it as it was added (R2): to its task, or back to its project. Only over the pieces caught:
        // moves apply by time to every row there, so a wider one would undo a move of a stint not heard of yet (review I1). Rows and
        // pieces are disjoint, so each stamp sees only the moves from before. A `focus` move changes nothing in added time.
        var known = Self.moves(ctx)
        let group = groups(ctx)
        for r in rows {
            let a = Credit.ms(r.startedAt), b = Credit.ms(r.endedAt!)
            let own = Credit.segments(task: taskID, project: projectID, start: r.startedAt, end: r.endedAt!, moves: [], group: group).first
            var caught: [(Int64, Int64)] = [], at = a
            func catchUp(_ x: Int64, _ y: Int64) { if caught.last?.1 == x { caught[caught.count - 1].1 = y } else { caught.append((x, y)) } }
            for seg in Credit.segments(task: taskID, project: projectID, start: r.startedAt, end: r.endedAt!, moves: known, group: group) {
                if seg.start > at { catchUp(at, seg.start) } // removed
                if seg.task != own?.task || seg.project != own?.project { catchUp(seg.start, seg.end) }
                at = seg.end
            }
            if b > at { catchUp(at, b) }
            for (x, y) in caught {
                let span = DateInterval(start: Credit.date(x), end: Credit.date(y)), c = stamp(known, range: span, device: device, now: now)
                let m = taskID.map { Move(kind: .task, taskID: $0, start: span.start, end: span.end, createdAt: c) }
                    ?? projectID.map { Move(fromProject: $0, toProject: $0, start: span.start, end: span.end, createdAt: c) }
                if let m { ctx.insert(TimeMove(m)); known.append(m) }
            }
        }
        try ctx.save()
        return rows
    }

    private static func insert(_ ctx: ModelContext, _ projectID: UUID?, _ s: DateInterval, taskID: UUID?, createdAt: Date, device: String, now: Date) -> SessionRecord {
        let r = SessionRecord(projectID: projectID, firstTaskID: taskID, plannedMin: 0, startedAt: s.start, allowData: Data("[]".utf8))
        r.device = added; r.endKind = StretchEnd.stopped.rawValue; r.createdAt = createdAt
        set(r, s, device: device, now: now)
        ctx.insert(r)
        return r
    }

    /// Stamps `updatedAt` on a whole ms (what the wire keeps), after the row's last stamp and not before `now`. Even ms for the
    /// Mac and odd for the phone, so two devices editing at the same instant never tie and last-write-wins always has a winner.
    /// A trim gives no `now`: it goes 1 or 2 ms after the row's own stamp. A removal goes a whole second (`above`) after it, however
    /// far behind this device's clock is, so it beats the trims of a device that hasn't heard of it, up to a few hundred in a row.
    private static func set(_ r: SessionRecord, _ s: DateInterval, device: String, now: Date = .distantPast, above: Int64 = 1) {
        r.startedAt = s.start; r.endedAt = s.end
        r.setTotals(sessionTotals(start: s.start, end: s.end, events: []))
        func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }
        var m = max(ms(now), ms(r.updatedAt) + above)
        if m & 1 != (device == mac ? 0 : 1) { m += 1 }
        r.updatedAt = Date(timeIntervalSince1970: Double(m) / 1000)
        r.syncedAt = nil
    }

    /// `r` may be held in another context than the one it is removed in.
    static func removeAdded(_ ctx: ModelContext, _ r: SessionRecord, device: String, now: Date) throws {
        let id = r.id
        guard let r = try ctx.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })).first else { return }
        set(r, DateInterval(start: r.startedAt, duration: 0), device: device, now: now, above: 1000)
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
            set(r, free.first ?? DateInterval(start: was.start, duration: 0), device: device)
            if let first = free.first { kept.append(first) }
            for p in free.dropFirst() {
                let id = SyncIDs.derived(r.id, "added", Int((p.start.timeIntervalSince1970 * 1000).rounded()))
                guard try ctx.fetchCount(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })) == 0 else { continue }
                insert(ctx, r.projectID, p, taskID: r.firstTaskID, createdAt: r.createdAt, device: device, now: r.updatedAt).id = id
                kept.append(p)
            }
        }
        if changed { try ctx.save() }
        return changed
    }

    /// Where the chain of added rows leading straight into a stint of the same task (an old stint: project) begins: the earliest such
    /// row's start, or `startedAt` when nothing adjoins. Only rows whose time all counts for that task (or project), whatever they were
    /// added to (spec 2026-12-01, B12: credited to it).
    static func chainStart(_ ctx: ModelContext, taskID: UUID?, projectID: UUID?, startedAt: Date) -> Date {
        let moves = Self.moves(ctx), group = groups(ctx)
        guard let key = taskID ?? projectID else { return startedAt }
        let rows = addedRows(ctx).filter { creditedProjects($0, moves: moves, group: group) == [key] }
        var start = startedAt
        while let r = rows.first(where: { abs($0.endedAt!.timeIntervalSince(start)) <= Stint.tie && $0.startedAt < start }) { start = r.startedAt }
        return start
    }

    /// Seconds from `chainStart` to the stint's start, fractions kept: for showing where the time really begins ("since").
    /// Never add it to a total; use `leadSec`.
    static func adjoining(_ ctx: ModelContext, taskID: UUID?, projectID: UUID?, startedAt: Date) -> TimeInterval {
        startedAt.timeIntervalSince(chainStart(ctx, taskID: taskID, projectID: projectID, startedAt: startedAt))
    }

    /// Whole seconds of added time to add to a running stint's totals (dial, Live Activity, any running figure). Core's
    /// whole-second rule floors both ends, so the stint's totals plus this are exactly the span from the chain's start.
    static func leadSec(_ ctx: ModelContext, taskID: UUID?, projectID: UUID?, startedAt: Date) -> Int {
        sessionTotals(start: chainStart(ctx, taskID: taskID, projectID: projectID, startedAt: startedAt), end: startedAt, events: []).focusedSec
    }
}
