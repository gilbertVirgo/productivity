import Foundation

/// Recorded time given to another project (spec 2026-12-01 change project §3, §4). Never edited: a newer one is laid over it.
public struct Move: Equatable, Sendable {
    public var id: UUID
    /// Always the recorded project (rule 2). Moving back is `toProject == fromProject` (rule 3).
    public var fromProject: UUID, toProject: UUID
    public var start: Date, end: Date
    public var createdAt: Date
    public init(id: UUID = UUID(), fromProject: UUID, toProject: UUID, start: Date, end: Date, createdAt: Date) {
        self.id = id; self.fromProject = fromProject; self.toProject = toProject; self.start = start; self.end = end; self.createdAt = createdAt
    }
}

/// A finished stint or added row, as the parts see it. Moves never apply to a running stint (spec 1.4): pass finished ones only.
public struct Recorded: Equatable, Sendable {
    public var id: UUID, projectID: UUID, start: Date, end: Date
    /// nil: not known on this device (a Mac stint on the phone whose events weren't read, R1).
    public var events: [SessionEvent]?
    /// As stored or listed. Kept as they are when one project takes the whole stint.
    public var totals: SessionTotals
    public init(id: UUID, projectID: UUID, start: Date, end: Date, events: [SessionEvent]?, totals: SessionTotals) {
        self.id = id; self.projectID = projectID; self.start = start; self.end = end; self.events = events; self.totals = totals
    }
}

/// Part of a stint, with the project it counts for.
public struct Part: Equatable, Sendable {
    public var sessionID: UUID, recordedProject: UUID, projectID: UUID
    /// The stint's own start: the day and week the part counts in (R5).
    public var stintStart: Date
    public var start: Date, end: Date
    public var totals: SessionTotals
    /// Its stint's events are known here, so it can be split (Move part).
    public var exact: Bool
    public var summary: SessionSummary { SessionSummary(projectID: projectID, startedAt: stintStart, focusedSec: totals.focusedSec, breakSec: totals.breakSec) }
}

public extension SessionTotals {
    static func - (l: SessionTotals, r: SessionTotals) -> SessionTotals {
        SessionTotals(focusedSec: l.focusedSec - r.focusedSec, offtaskSec: l.offtaskSec - r.offtaskSec, breakSec: l.breakSec - r.breakSec,
                      idleSec: l.idleSec - r.idleSec, sleepSec: l.sleepSec - r.sleepSec)
    }
    var isZero: Bool { self == SessionTotals() }
}

/// Lays moves over recorded time. Ported to SQL as `credited_parts` (migration 14): keep the two in lockstep
/// (shared vectors in CoreTests/MoveVectorsTests.swift and supabase/tests/08_time_move_test.sql).
public enum Credit {
    /// The wire carries ms, so an edge can come back up to a ms off: within this of a stint edge, a move edge is that edge (R4).
    public static let snap: Int64 = 2

    /// Whole ms, rounded (as the wire and Postgres' `round` do; never floored).
    public static func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }
    public static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }

    public struct Segment: Equatable, Sendable { public var start: Int64, end: Int64, project: UUID }

    /// Which project each stretch of `[start, end]` (recorded for `project`) counts for: the newest move of `project` covering it
    /// (`createdAt` in whole ms), then the lower id (as `uuidString`, which orders like Postgres' bytes). Neighbours of one project are one.
    /// Needs no events: words and "is it split" use this alone.
    public static func segments(project: UUID, start: Date, end: Date, moves: [Move]) -> [Segment] {
        let s = ms(start), e = ms(end)
        guard e > s else { return [] }
        func edge(_ m: Int64) -> Int64 { abs(m - s) <= snap ? s : abs(m - e) <= snap ? e : min(max(m, s), e) }
        let mine = moves.filter { $0.fromProject == project }.map { (a: edge(ms($0.start)), b: edge(ms($0.end)), m: $0) }.filter { $0.b > $0.a }
        let cuts = Array(Set([s, e] + mine.flatMap { [$0.a, $0.b] })).sorted()
        var out: [Segment] = []
        for (a, b) in zip(cuts, cuts.dropFirst()) {
            let win = mine.filter { $0.a <= a && $0.b >= b }.max { x, y in
                let cx = ms(x.m.createdAt), cy = ms(y.m.createdAt)
                return cx != cy ? cx < cy : x.m.id.uuidString > y.m.id.uuidString
            }
            let p = win?.m.toProject ?? project
            if out.last?.project == p { out[out.count - 1].end = b } else { out.append(Segment(start: a, end: b, project: p)) }
        }
        return out
    }

    /// The stint's parts. One project over all of it: the stint's own totals. Split: each part is F(end) - F(start), F being the stint's
    /// running totals from its start (ms) with all its events, so the parts add up (never `Stint.clip`, research B5). Parts with nothing
    /// in any bucket are left out. Split but events unknown: the whole stint on its recorded project (R1).
    public static func parts(_ r: Recorded, moves: [Move]) -> [Part] {
        let segs = segments(project: r.projectID, start: r.start, end: r.end, moves: moves)
        func part(_ p: UUID, _ a: Date, _ b: Date, _ t: SessionTotals, _ exact: Bool) -> Part {
            Part(sessionID: r.id, recordedProject: r.projectID, projectID: p, stintStart: r.start, start: a, end: b, totals: t, exact: exact)
        }
        guard let first = segs.first else { return [] }
        if segs.count == 1 { return [part(first.project, r.start, r.end, r.totals, r.events != nil)] }
        guard let events = r.events else { return [part(r.projectID, r.start, r.end, r.totals, false)] }
        let s = date(ms(r.start))
        func f(_ c: Int64) -> SessionTotals { sessionTotals(start: s, end: date(c), events: events) }
        return segs.map { part($0.project, date($0.start), date($0.end), f($0.end) - f($0.start), true) }.filter { !$0.totals.isZero }
    }

    /// What `[from, to]` of a stint holds, its edges taken as a move's would be (Move part's figure). nil when the events aren't known here.
    public static func totals(_ r: Recorded, from: Date, to: Date) -> SessionTotals? {
        let probe = UUID()
        let segs = segments(project: r.projectID, start: r.start, end: r.end,
                            moves: [Move(fromProject: r.projectID, toProject: probe, start: from, end: to, createdAt: .distantFuture)])
        guard let mid = segs.first(where: { $0.project == probe }) else { return SessionTotals() }
        if mid.start == ms(r.start) && mid.end == ms(r.end) { return r.totals }
        guard let events = r.events else { return nil }
        let s = date(ms(r.start))
        return sessionTotals(start: s, end: date(mid.end), events: events) - sessionTotals(start: s, end: date(mid.start), events: events)
    }

    /// What the Stints list shows (R14): a part with no focused time joins the row before it in its stint (the one after, if it is
    /// first); a stint with no focused time isn't shown; neighbours of one project are one row. Sorted by start.
    public static func rows(_ parts: [Part]) -> [Part] {
        func join(_ a: Part, _ b: Part, _ project: UUID) -> Part {
            var j = a; j.start = min(a.start, b.start); j.end = max(a.end, b.end); j.totals = a.totals + b.totals
            j.projectID = project; j.exact = a.exact && b.exact; return j
        }
        var out: [Part] = []
        for ps in Dictionary(grouping: parts, by: \.sessionID).values.map({ $0.sorted { $0.start < $1.start } }) {
            // a stint with no focused part only ever fills `lead`, which is dropped: not shown
            var rows: [Part] = [], lead: Part?
            for p in ps {
                if p.totals.focusedSec == 0 {
                    if let last = rows.last { rows[rows.count - 1] = join(last, p, last.projectID) } else { lead = lead.map { join($0, p, p.projectID) } ?? p }
                    continue
                }
                let q = lead.map { join($0, p, p.projectID) } ?? p
                lead = nil
                if let last = rows.last, last.projectID == q.projectID { rows[rows.count - 1] = join(last, q, q.projectID) } else { rows.append(q) }
            }
            out += rows
        }
        return out.sorted { $0.start != $1.start ? $0.start < $1.start : $0.sessionID.uuidString < $1.sessionID.uuidString }
    }
}
