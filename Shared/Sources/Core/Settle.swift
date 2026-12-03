import Foundation

/// A session as the merge sees it (spec 2026-11-30 track from phone §3).
public struct Stint: Equatable, Sendable {
    public var id: UUID
    public var startedAt: Date
    public var endedAt: Date?
    public var events: [SessionEvent]
    public init(id: UUID, startedAt: Date, endedAt: Date?, events: [SessionEvent] = []) {
        self.id = id; self.startedAt = startedAt; self.endedAt = endedAt; self.events = events
    }

    public struct Piece: Equatable, Sendable {
        public var start: Date, end: Date, events: [SessionEvent]
        public var totals: SessionTotals { sessionTotals(start: start, end: end, events: events) }
    }

    /// What midnight split a stint off from, and what it split off it: one stint, in a row for each day.
    public struct Origin: Equatable, Sendable {
        /// When it was really begun; earlier than `startedAt` if midnight split it off.
        public var start: Date
        /// The other days. nil: not known. Then a split-off row is taken to have been in use since another device's stint, but not since a Stop.
        public var before: [Stint]?, after: [Stint]
        /// When it ended, if on a later day and not at midnight.
        public var ended: Date?
        public init(start: Date, before: [Stint]? = nil, after: [Stint] = [], ended: Date? = nil) {
            self.start = start; self.before = before; self.after = after; self.ended = ended
        }
    }

    private func focusedSec(from: Date, to: Date) -> Int {
        let from = max(from, startedAt), to = min(to, endedAt ?? to)
        guard from < to else { return 0 }
        return sessionTotals(start: from, end: to, events: Self.clip(events, from: from, to: to, first: from == startedAt)).focusedSec
    }

    /// A piece that was cut off a stint: its id is derived (version 5). Not a new start.
    var cutOff: Bool { id.uuid.6 >> 4 == 5 }

    /// The wire carries milliseconds, so the same instant can differ by a fraction of one between devices.
    public static let tie: TimeInterval = 0.002

    /// What is left of this stint once the other device's stints have taken their time: the newest start wins and each
    /// minute counts once. nil when nothing changes. The first piece always begins at `startedAt` (and may be empty).
    /// Newer is judged from where the stint was begun (`origin`), so a midnight split is no new start, and neither is a piece:
    /// it loses a tie to a stint that was begun, though not to the Stop it was cut off at.
    /// A stint that still runs over there takes nothing from one ended here until its end is known; what it will take is cut
    /// then, so a piece may for a while begin in the same second as it.
    /// - auto: nobody ended it: it is still running, or midnight closed it.
    /// - tailMin: for an `auto` stint, the focused seconds a later piece needs, counted from the end of the last of the other
    ///   device's stints before it to the start of the next, over all its days; nil drops them all, because nothing shows anyone
    ///   was there. A later piece of a stint ended by hand needs only to have been used.
    /// - othersWinTies: the Mac keeps a takeover from the same second, so the phone yields on a tie.
    /// - waiting: those of `others` whose end was given here, not by their own device: they take nothing until it comes.
    public func yielding(to others: [Stint], origin: Origin, now: Date, auto: Bool, tailMin: Int?, othersWinTies: Bool,
                         waiting: Set<UUID> = []) -> [Piece]? {
        let end = endedAt ?? now
        let cutOff = origin.before?.last?.cutOff ?? cutOff
        var holes: [(from: Date, to: Date)] = [], last: Stint? // the last of them begun before this row
        // An empty row is a Stop, unless one of theirs begins in the same instant: a switch taken back (undoSwitch) leaves the
        // suggested row empty beside the row it goes back to (6d Minor 4).
        func stop(_ o: Stint) -> Bool {
            o.endedAt == o.startedAt && !others.contains { $0.endedAt != $0.startedAt && abs($0.startedAt.timeIntervalSince(o.startedAt)) <= Self.tie }
        }
        for o in others where o.id != id && !waiting.contains(o.id) {
            let after = o.startedAt.timeIntervalSince(origin.start)
            // A piece loses a tie, but not to the Stop it was cut off at.
            let loses = cutOff == o.cutOff ? othersWinTies : cutOff && !stop(o)
            let newer = after > Self.tie || (loses && abs(after) <= Self.tie)
            guard newer else { continue }
            if o.startedAt <= startedAt, o.startedAt >= last?.startedAt ?? o.startedAt { last = o }
            let from: Date
            if endedAt == nil { from = min(max(o.startedAt, startedAt), end) } // a clock slightly ahead still ends us
            else if o.startedAt < end { from = max(o.startedAt, startedAt) } else { continue }
            // Still running over there, finished here: how far it reaches isn't known yet.
            if o.endedAt == nil, !auto { continue }
            let to = min(max(o.endedAt ?? end, from), end)
            // Over before a later day of it began: that day goes on after it and is judged like a piece, ended by hand or not.
            if to == from, from == startedAt, origin.start < startedAt { holes.append((from, to)); continue }
            // A Stop pressed on the Mac is meant for the phone's stint, even one the phone has since ended itself.
            if to == from, !auto, !(othersWinTies && stop(o) && from > startedAt) { continue }
            if !auto, to == from { holes.append((from, end)); continue }
            holes.append((from, to))
        }
        guard !holes.isEmpty else { return nil }
        // Use on the other days, in the same gap between the other device's stints.
        let next = others.map(\.startedAt).filter { $0 >= end }.min() ?? .distantFuture
        let usedBefore = last.flatMap { l in l.endedAt.map { e in
            origin.before.map { $0.reduce(0) { $0 + $1.focusedSec(from: e, to: startedAt) } } ?? (e > l.startedAt ? Int(startedAt.timeIntervalSince(e)) : 0)
        } } ?? 0
        let usedAfter = origin.after.reduce(0) { $0 + $1.focusedSec(from: end, to: min(next, $1.endedAt ?? now)) }
        holes.sort { $0.from < $1.from }
        var cuts = [(startedAt, holes[0].from)], cursor = holes[0].to
        for h in holes.dropFirst() {
            if h.from > cursor { cuts.append((cursor, h.from)) }
            cursor = max(cursor, h.to)
        }
        if cursor < end { cuts.append((cursor, end)) }
        // By hand, that is, and not by a stint of the other device's.
        let byHand = origin.ended.map { e in !others.contains { abs($0.startedAt.timeIntervalSince(e)) <= Self.tie } } ?? false
        // Still running, with nothing of the other device's after it: the gap at its end is still open.
        let runs = endedAt == nil || origin.after.last.map { $0.endedAt == nil && next == .distantFuture } == true
        var early = false
        let pieces = cuts.enumerated().compactMap { i, c in
            let p = Piece(start: c.0, end: c.1, events: Self.clip(events, from: c.0, to: c.1, first: i == 0))
            guard i > 0 else { return p }
            let used = p.totals.focusedSec, before = c.0 == startedAt ? usedBefore : 0, after = c.1 == end ? usedAfter : 0
            // Use since the other device's stint on the days before counts too: else the day it was ended on goes, and with it that
            // it was ended by hand (MergeFuzz seed 57 case 131).
            guard auto else { return before + used > 0 ? p : nil }
            guard let tailMin else { return nil }
            // What came before goes on here, used or not; what comes after only saves what was used.
            if before + used >= tailMin || (used > 0 && (byHand || before + used + after >= tailMin)) { return p }
            // 5 minutes of use can't be told apart from sleep before 5 minutes have gone by (ruling JJ): judge it then.
            let gap = c.0 == startedAt ? last?.endedAt ?? c.0 : c.0
            if runs, c.1 == end, now < gap + TimeInterval(tailMin) { early = true }
            return nil
        }
        if early { return nil }
        // A hole before a midnight split that leaves all of it: cutting would only rename it, again and again.
        if pieces.count == 2, pieces[0].end == startedAt, pieces[1].start == startedAt, pieces[1].end == end { return nil }
        return pieces
    }

    /// The same for when the other days aren't known, or don't matter.
    public func yielding(to others: [Stint], origin: Date? = nil, now: Date, auto: Bool, tailMin: Int?, othersWinTies: Bool) -> [Piece]? {
        yielding(to: others, origin: Origin(start: origin ?? startedAt), now: now, auto: auto, tailMin: tailMin, othersWinTies: othersWinTies)
    }

    /// `events` inside `from...to`, opening what was already going on and closing what still is.
    public static func clip(_ events: [SessionEvent], from: Date, to: Date, first: Bool = true) -> [SessionEvent] {
        let pairs: [(SessionEventType, SessionEventType)] = [(.offtaskStart, .offtaskEnd), (.breakStart, .breakEnd), (.idleStart, .idleEnd), (.sleep, .wake)]
        var out: [SessionEvent] = []
        if !first {
            for (s, e) in pairs {
                if let last = events.last(where: { ($0.type == s || $0.type == e) && $0.at <= from }), last.type == s {
                    out.append(SessionEvent(s, at: from, detail: last.detail))
                }
            }
        }
        out += events.filter { $0.at <= to && (first || $0.at > from) }
        for (s, e) in pairs {
            if let last = out.last(where: { $0.type == s || $0.type == e }), last.type == s { out.append(SessionEvent(e, at: to)) }
        }
        return out
    }
}
