import Foundation

/// What a move does (spec 2026-12-15 §2.4).
public enum MoveKind: String, Sendable { case project, task, focus, remove, cancel }

/// Laid over recorded time (spec 2026-12-01 change project §3, §4; 2026-12-15 §2.4). Never edited: a newer one is laid over it.
public struct Move: Equatable, Sendable {
    public var id: UUID
    public var kind: MoveKind
    /// `project` moves only: always the recorded project (rule 2). Moving back is `toProject == fromProject` (rule 3).
    public var fromProject: UUID?, toProject: UUID?
    /// `task` moves: the task the stretch counts for.
    public var taskID: UUID?
    /// `cancel` moves: the move that no longer counts.
    public var cancels: UUID?
    public var start: Date, end: Date
    public var createdAt: Date
    public init(id: UUID = UUID(), kind: MoveKind, fromProject: UUID? = nil, toProject: UUID? = nil, taskID: UUID? = nil, cancels: UUID? = nil,
                start: Date, end: Date, createdAt: Date) {
        self.id = id; self.kind = kind; self.fromProject = fromProject; self.toProject = toProject; self.taskID = taskID; self.cancels = cancels
        self.start = start; self.end = end; self.createdAt = createdAt
    }
    public init(id: UUID = UUID(), fromProject: UUID, toProject: UUID, start: Date, end: Date, createdAt: Date) {
        self.init(id: id, kind: .project, fromProject: fromProject, toProject: toProject, start: start, end: end, createdAt: createdAt)
    }
}

/// A finished stint or added row, as the parts see it. Moves never apply to a running stint (spec 1.4): pass finished ones only.
public struct Recorded: Equatable, Sendable {
    /// `projectID`: the project it was recorded under (old stints; new ones have none). `taskID`: its task.
    public var id: UUID, projectID: UUID?, taskID: UUID?, start: Date, end: Date
    /// nil: not known on this device (a Mac stint on the phone whose events weren't read, R1).
    public var events: [SessionEvent]?
    /// As stored or listed. Kept as they are when one part takes the whole stint.
    public var totals: SessionTotals
    public init(id: UUID, projectID: UUID?, taskID: UUID? = nil, start: Date, end: Date, events: [SessionEvent]?, totals: SessionTotals) {
        self.id = id; self.projectID = projectID; self.taskID = taskID; self.start = start; self.end = end; self.events = events; self.totals = totals
    }
}

/// Part of a stint, with the task and group it counts for.
public struct Part: Equatable, Sendable {
    public var sessionID: UUID, recordedProject: UUID?
    /// The group it counts for (nil: none), and its task.
    public var projectID: UUID?, taskID: UUID?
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
    /// Idle, sleep and off-task counted as focused (a `focus` move).
    var allFocused: SessionTotals { SessionTotals(focusedSec: focusedSec + offtaskSec + idleSec + sleepSec, breakSec: breakSec) }
}

/// Lays moves over recorded time. Ported to SQL as `credited_parts` (migrations 14, 17): keep the two in lockstep
/// (shared vectors in CoreTests/MoveVectorsTests.swift and supabase/tests/08_time_move_test.sql).
public enum Credit {
    /// The wire carries ms, so an edge can come back up to a ms off: within this of a stint edge, a move edge is that edge (R4).
    public static let snap: Int64 = 2

    /// Whole ms, rounded (as the wire and Postgres' `round` do; never floored).
    public static func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }
    public static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }

    /// A stretch and what it counts for: its task and group (`project`), and whether a `focus` move covers it.
    public struct Segment: Equatable, Sendable { public var start: Int64, end: Int64, task: UUID?, project: UUID?, focus: Bool }

    /// What each stretch of `[start, end]` (recorded with `task` and `project`) counts for. `cancel` moves take the moves they name out
    /// first. Per stretch the newest `project`, `task` or `remove` move covering it (`createdAt` in whole ms, then the lower id as
    /// `uuidString`, which orders like Postgres' bytes) says what: none, the stint's own (its task and `group(task)`, or with no task
    /// its project); `project` (only from the recorded project) gives `toProject`, keeping the task, and moving back is the stint's own;
    /// `task` gives that task and its group; `remove` leaves the stretch out. Any `focus` move covering it sets `focus`.
    /// Neighbours alike are one. Needs no events: words and "is it split" use this alone.
    public static func segments(task: UUID?, project: UUID?, start: Date, end: Date, moves: [Move], group: (UUID) -> UUID?) -> [Segment] {
        let s = ms(start), e = ms(end)
        guard e > s else { return [] }
        func edge(_ m: Int64) -> Int64 { abs(m - s) <= snap ? s : abs(m - e) <= snap ? e : min(max(m, s), e) }
        let cancelled = Set(moves.compactMap { $0.kind == .cancel ? $0.cancels : nil })
        let live = moves.filter { m in
            guard !cancelled.contains(m.id) else { return false }
            switch m.kind {
            case .project: return m.fromProject != nil && m.fromProject == project && m.toProject != nil
            case .task: return m.taskID != nil
            case .focus, .remove: return true
            case .cancel: return false
            }
        }.map { (a: edge(ms($0.start)), b: edge(ms($0.end)), m: $0) }.filter { $0.b > $0.a }
        let cuts = Array(Set([s, e] + live.flatMap { [$0.a, $0.b] })).sorted()
        let own = (task, task.map(group) ?? project)
        var out: [Segment] = []
        for (a, b) in zip(cuts, cuts.dropFirst()) {
            let over = live.filter { $0.a <= a && $0.b >= b }
            let win = over.filter { $0.m.kind != .focus }.max { x, y in
                let cx = ms(x.m.createdAt), cy = ms(y.m.createdAt)
                return cx != cy ? cx < cy : x.m.id.uuidString > y.m.id.uuidString
            }?.m
            let who: (UUID?, UUID?)
            switch win?.kind {
            case .remove?: continue
            case .task?: who = (win!.taskID, win!.taskID.flatMap(group))
            case .project? where win!.toProject != project: who = (task, win!.toProject)
            default: who = own
            }
            let seg = Segment(start: a, end: b, task: who.0, project: who.1, focus: over.contains { $0.m.kind == .focus })
            if let l = out.last, l.end == a, l.task == seg.task, l.project == seg.project, l.focus == seg.focus { out[out.count - 1].end = b }
            else { out.append(seg) }
        }
        return out
    }

    /// One part over all of it? Groups don't matter to the answer.
    static func whole(_ segs: [Segment], _ start: Date, _ end: Date) -> Bool {
        segs.count == 1 && segs[0].start == ms(start) && segs[0].end == ms(end)
    }

    /// Whether moves cut the stint into parts or take some of it away: then its events are needed.
    public static func isSplit(task: UUID?, project: UUID?, start: Date, end: Date, moves: [Move]) -> Bool {
        ms(end) > ms(start) && !whole(segments(task: task, project: project, start: start, end: end, moves: moves, group: { _ in nil }), start, end)
    }

    /// The stint's parts. One part over all of it: the stint's own totals. Split: each part is F(end) - F(start), F being the stint's
    /// running totals from its start (ms) with all its events, so the parts add up (never `Stint.clip`, research B5). Parts with nothing
    /// in any bucket are left out. Split but events unknown: the whole stint as its own (R1). `group`: a task's current group.
    public static func parts(_ r: Recorded, moves: [Move], group: (UUID) -> UUID?) -> [Part] {
        let segs = segments(task: r.taskID, project: r.projectID, start: r.start, end: r.end, moves: moves, group: group)
        func part(_ g: Segment, _ a: Date, _ b: Date, _ t: SessionTotals, _ exact: Bool) -> Part {
            Part(sessionID: r.id, recordedProject: r.projectID, projectID: g.project, taskID: g.task, stintStart: r.start, start: a, end: b,
                 totals: g.focus ? t.allFocused : t, exact: exact)
        }
        if whole(segs, r.start, r.end) { return [part(segs[0], r.start, r.end, r.totals, r.events != nil)] }
        guard !segs.isEmpty else { return [] } // all of it removed: no events needed
        guard let events = r.events else {
            let own = Segment(start: 0, end: 0, task: r.taskID, project: r.taskID.map(group) ?? r.projectID, focus: false)
            return [part(own, r.start, r.end, r.totals, false)]
        }
        let s = date(ms(r.start))
        func f(_ c: Int64) -> SessionTotals { sessionTotals(start: s, end: date(c), events: events) }
        return segs.map { part($0, date($0.start), date($0.end), f($0.end) - f($0.start), true) }.filter { !$0.totals.isZero }
    }

    /// What `[from, to]` of a stint holds, its edges taken as a move's would be (Move part's figure). nil when the events aren't known here.
    public static func totals(_ r: Recorded, from: Date, to: Date) -> SessionTotals? {
        let probe = UUID()
        let segs = segments(task: nil, project: nil, start: r.start, end: r.end,
                            moves: [Move(kind: .task, taskID: probe, start: from, end: to, createdAt: .distantFuture)], group: { _ in nil })
        guard let mid = segs.first(where: { $0.task == probe }) else { return SessionTotals() }
        if mid.start == ms(r.start) && mid.end == ms(r.end) { return r.totals }
        guard let events = r.events else { return nil }
        let s = date(ms(r.start))
        return sessionTotals(start: s, end: date(mid.end), events: events) - sessionTotals(start: s, end: date(mid.start), events: events)
    }

    /// What the Stints list shows (R14): a part with no focused time joins the row before it in its stint (the one after, if it is
    /// first); a stint with no focused time isn't shown; neighbours of one task and group are one row. Sorted by start.
    public static func rows(_ parts: [Part]) -> [Part] {
        func join(_ a: Part, _ b: Part, _ like: Part) -> Part {
            var j = a; j.start = min(a.start, b.start); j.end = max(a.end, b.end); j.totals = a.totals + b.totals
            j.projectID = like.projectID; j.taskID = like.taskID; j.exact = a.exact && b.exact; return j
        }
        var out: [Part] = []
        for ps in Dictionary(grouping: parts, by: \.sessionID).values.map({ $0.sorted { $0.start < $1.start } }) {
            // a stint with no focused part only ever fills `lead`, which is dropped: not shown
            var rows: [Part] = [], lead: Part?
            for p in ps {
                if p.totals.focusedSec == 0 {
                    if let last = rows.last { rows[rows.count - 1] = join(last, p, last) } else { lead = lead.map { join($0, p, p) } ?? p }
                    continue
                }
                let q = lead.map { join($0, p, p) } ?? p
                lead = nil
                if let last = rows.last, last.projectID == q.projectID, last.taskID == q.taskID { rows[rows.count - 1] = join(last, q, q) } else { rows.append(q) }
            }
            out += rows
        }
        return out.sorted { $0.start != $1.start ? $0.start < $1.start : $0.sessionID.uuidString < $1.sessionID.uuidString }
    }
}
