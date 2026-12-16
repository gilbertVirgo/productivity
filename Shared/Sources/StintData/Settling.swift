import Foundation
import SwiftData
import Core

public extension SessionRecord {
    var events: [SessionEvent] { (try? JSONDecoder().decode([SessionEvent].self, from: eventsData)) ?? [] }

    func setTotals(_ t: SessionTotals) {
        focusedSec = t.focusedSec; offtaskSec = t.offtaskSec; breakSec = t.breakSec; idleSec = t.idleSec; sleepSec = t.sleepSec
    }

    /// When it ended, or will have: a phone stint never outlives its day, however long the phone slept through midnight.
    func end(asOf now: Date, _ cal: PeriodCalendar) -> Date? {
        if let endedAt { return endedAt }
        let midnight = cal.dayInterval(containing: startedAt).end
        return device == Ledger.phone && now >= midnight ? midnight : nil
    }

    func stint(asOf now: Date, _ cal: PeriodCalendar) -> Stint { Stint(id: id, startedAt: startedAt, endedAt: end(asOf: now, cal), events: events) }
}

// MARK: one timeline from two devices (spec 2026-11-30 track from phone §3)

public extension Ledger {
    /// `session.device` values.
    nonisolated static let mac = "mac", phone = "ios"

    /// This device's and the other's sessions that can still matter.
    static func records(_ ctx: ModelContext, device: String, since: Date) -> [SessionRecord] {
        ((try? ctx.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.device == device }, sortBy: [SortDescriptor(\.startedAt)]))) ?? [])
            .filter { ($0.endedAt ?? .distantFuture) >= since }
    }

    /// How far back overlaps are looked for.
    nonisolated static let settleWindow: TimeInterval = 8 * 86400

    /// Cuts what the other device's stints took out of this device's finished ones. Returns whether anything changed.
    /// - observed: whether use of this device shows up in a stint's events (false for the phone and off-Mac projects).
    @discardableResult
    static func settleClosed(_ ctx: ModelContext, device: String, others: [Stint], now: Date, calendar cal: PeriodCalendar,
                             observed: (SessionRecord) -> Bool) throws -> Bool {
        let own = records(ctx, device: device, since: now.addingTimeInterval(-settleWindow))
        // Before any is cut: what midnight split off a row can't be followed back to it once its end is gone.
        let origins: [Stint.Origin] = own.map { origin(of: $0, in: own, cal) }
        // An end this Mac gave the phone's stint (at its own next start, or midnight, also one read from a row still running) may be
        // later than the phone's own, which hasn't come: until it does, that stint takes nothing from a stint ended here by hand
        // (item 4). One that midnight ended is judged as before: holding it meanwhile, the phone would trim time added beside it.
        let phones = device == mac ? records(ctx, device: phone, since: now.addingTimeInterval(-settleWindow)) : []
        let waits = Set(phones.filter { r in r.endedAt.map { endGiven(r, at: $0, among: own + phones, cal) } ?? true }.map(\.id))
        var changed = false
        for (r, origin) in zip(own, origins) {
            guard let end = r.endedAt else { continue }
            let auto = end == cal.dayInterval(containing: end).start // midnight ended it, nobody did
            guard let pieces = r.stint(asOf: now, cal).yielding(to: others, origin: origin, now: now, auto: auto,
                                                                 tailMin: observed(r) ? 300 : nil, othersWinTies: device == phone, waiting: auto ? [] : waits) else { continue }
            try cut(ctx, r, into: pieces, now: now)
            changed = true
        }
        return changed
    }

    /// Whether another device's stint got its end here, not from that device: an end at midnight or at a start, written after.
    static func endGiven(_ r: SessionRecord, at end: Date, among rows: [SessionRecord], _ cal: PeriodCalendar) -> Bool {
        r.updatedAt < end && (end == cal.dayInterval(containing: end).start || rows.contains { abs($0.startedAt.timeIntervalSince(end)) <= Stint.tie })
    }

    /// When a stint was really begun, and its other days: midnight splits are followed both ways.
    static func origin(of r: SessionRecord, in own: [SessionRecord], _ cal: PeriodCalendar) -> Stint.Origin {
        func midnight(_ d: Date) -> Bool { d == cal.dayInterval(containing: d).start }
        func stint(_ r: SessionRecord) -> Stint { Stint(id: r.id, startedAt: r.startedAt, endedAt: r.endedAt, events: r.events) }
        var o = Stint.Origin(start: r.startedAt, before: []), end = r.endedAt
        func same(_ x: SessionRecord) -> Bool { x.id != r.id && x.projectID == r.projectID && x.firstTaskID == r.firstTaskID }
        // Only a stint that ran into it makes a row begin at midnight: this task's last row begun before, even once a cut has
        // moved its end (a day emptied, or ended where the other device's stint began) or no end at all.
        while midnight(o.start), let b = own.filter({ same($0) && $0.startedAt < o.start }).max(by: { $0.startedAt < $1.startedAt }) {
            o.before?.append(stint(b)); o.start = b.startedAt
        }
        // And on to the next midnight row, also past a day emptied by a cut: it held the day before it began. Not an empty row
        // beside it (a Stop).
        func key(_ x: SessionRecord) -> (Date, Int) { (x.startedAt, x.endedAt == x.startedAt ? 1 : 0) }
        var at = r
        while let e = end, let a = own.filter({ same($0) && $0.startedAt > at.startedAt }).min(by: { key($0) < key($1) }),
              midnight(a.startedAt), a.startedAt == e || (e == at.startedAt && midnight(e)) {
            o.after.append(stint(a)); end = a.endedAt; at = a
        }
        if let e = end, !o.after.isEmpty, !midnight(e) { o.ended = e }
        return o
    }
    /// Only the start. `yielding` gets the other days too, unless it is asked for a `Date`.
    @_disfavoredOverload
    static func origin(of r: SessionRecord, in own: [SessionRecord], _ cal: PeriodCalendar) -> Date {
        let o: Stint.Origin = origin(of: r, in: own, cal)
        return o.start
    }

    /// The record keeps the first piece; the others become records of their own, with ids that come out the same every time.
    /// Returns those it made (not any already there).
    @discardableResult
    static func cut(_ ctx: ModelContext, _ r: SessionRecord, into pieces: [Stint.Piece], now: Date) throws -> [SessionRecord] {
        guard let first = pieces.first else { return [] }
        var made: [SessionRecord] = []
        func fill(_ r: SessionRecord, _ p: Stint.Piece) throws {
            r.endedAt = p.end
            r.eventsData = try JSONEncoder().encode(p.events)
            r.setTotals(p.totals)
            r.endKind = r.endKind ?? StretchEnd.stopped.rawValue
            r.updatedAt = max(now, r.updatedAt)
            r.syncedAt = nil
        }
        for p in pieces.dropFirst() {
            let id = SyncIDs.derived(r.id, "tail", Int(p.start.timeIntervalSince1970))
            guard try ctx.fetchCount(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })) == 0 else { continue }
            let t = SessionRecord(projectID: r.projectID, firstTaskID: r.firstTaskID, plannedMin: 0, startedAt: p.start, allowData: Data("[]".utf8))
            t.id = id; t.device = r.device; t.endKind = r.endKind
            try fill(t, p)
            ctx.insert(t)
            made.append(t)
        }
        r.endKind = pieces.count > 1 ? StretchEnd.switched.rawValue : r.endKind
        try fill(r, first)
        try ctx.save()
        return made
    }
}

// MARK: the phone's own stints

/// Recording on the phone: saved before anything is shown, and timed from the saved start, so nothing needs to keep running.
@MainActor
public enum PhoneLedger {
    public static func open(_ ctx: ModelContext) -> SessionRecord? {
        Ledger.records(ctx, device: Ledger.phone, since: .distantPast).last { $0.endedAt == nil }
    }

    /// Applies one action at `now`. `over` is the Mac's stint the user is looking at, if any: acting on it takes it over,
    /// and Stop leaves a zero-length stint that ends it wherever it is. False if there was nothing to act on.
    @discardableResult
    public static func act(_ ctx: ModelContext, _ cmd: SessionCommand, over mac: RunningSession? = nil, now: Date, calendar: PeriodCalendar) throws -> Bool {
        try closeExpired(ctx, now: now, calendar: calendar)
        let own = open(ctx)
        // Never earlier than what it follows: a clock set back mid-stint mustn't end it before it began.
        let now = max(now, own?.startedAt ?? now, own?.events.last?.at ?? now)
        switch cmd {
        case let .switchTo(tid):
            if own?.firstTaskID == tid { return true }
            if let own { end(own, at: now, .switched) }
            _ = start(ctx, tid, nil, at: now)
        case .stop:
            if let own { end(own, at: now, .stopped) }
            else if let mac { end(start(ctx, mac.firstTaskID, mac.projectID, at: now), at: now, .stopped) }
            else { return false }
        case .breakStart, .breakEnd:
            guard let r = own ?? mac.map({ start(ctx, $0.firstTaskID, $0.projectID, at: now) }) else { return false }
            let type: SessionEventType = cmd == .breakStart ? .breakStart : .breakEnd
            var ev = r.events
            if RunningSession(r).onBreak != (type == .breakStart) {
                ev.append(SessionEvent(type, at: now))
                r.eventsData = try JSONEncoder().encode(ev)
                r.updatedAt = max(.now, now, r.updatedAt.addingTimeInterval(0.001))
            }
        case .legacy: return false
        }
        try ctx.save()
        return true
    }

    /// On a task; a project only when it takes over an old stint that has none.
    private static func start(_ ctx: ModelContext, _ task: UUID?, _ project: UUID?, at now: Date) -> SessionRecord {
        let r = SessionRecord(projectID: task == nil ? project : nil, firstTaskID: task, plannedMin: 0, startedAt: now, allowData: Data("[]".utf8))
        r.device = Ledger.phone
        ctx.insert(r)
        return r
    }

    private static func end(_ r: SessionRecord, at end: Date, _ kind: StretchEnd) {
        let ev = Stint.clip(r.events, from: r.startedAt, to: end)
        r.endedAt = end; r.endKind = kind.rawValue
        r.eventsData = (try? JSONEncoder().encode(ev)) ?? r.eventsData
        r.setTotals(sessionTotals(start: r.startedAt, end: end, events: ev))
        r.updatedAt = max(.now, end, r.updatedAt)
        r.syncedAt = nil
    }

    /// Midnight ends a phone stint, whenever the app next runs.
    public static func closeExpired(_ ctx: ModelContext, now: Date, calendar: PeriodCalendar) throws {
        guard let r = open(ctx), let end = r.end(asOf: now, calendar) else { return }
        self.end(r, at: end, .stopped)
        try ctx.save()
    }

    /// Yields to the Mac's stints. Returns whether anything changed.
    @discardableResult
    public static func settle(_ ctx: ModelContext, mac: [Stint], now: Date, calendar: PeriodCalendar) throws -> Bool {
        try closeExpired(ctx, now: now, calendar: calendar)
        var changed = false
        if let r = open(ctx),
           let p = r.stint(asOf: now, calendar).yielding(to: mac, now: now, auto: true, tailMin: nil, othersWinTies: true) {
            try Ledger.cut(ctx, r, into: p, now: now)
            changed = true
        }
        return try Ledger.settleClosed(ctx, device: Ledger.phone, others: mac, now: now, calendar: calendar) { _ in false } || changed
    }
}
