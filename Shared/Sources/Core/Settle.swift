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

    /// The wire carries milliseconds, so the same instant can differ by a fraction of one between devices.
    public static let tie: TimeInterval = 0.002

    /// What is left of this stint once the other device's stints have taken their time: the newest start wins and each
    /// minute counts once. nil when nothing changes. The first piece always begins at `startedAt` (and may be empty).
    /// - origin: when this stint was really begun; earlier than `startedAt` if midnight split it off.
    /// - auto: nobody ended it: it is still running, or midnight closed it.
    /// - tailMin: for an `auto` stint, focused seconds a later piece needs to be kept; nil drops them all,
    ///   because nothing shows anyone was there.
    /// - othersWinTies: the Mac keeps a takeover from the same second, so the phone yields on a tie.
    public func yielding(to others: [Stint], origin: Date? = nil, now: Date, auto: Bool, tailMin: Int?, othersWinTies: Bool) -> [Piece]? {
        let end = endedAt ?? now, origin = origin ?? startedAt
        var holes: [(from: Date, to: Date)] = []
        for o in others where o.id != id {
            let newer = o.startedAt.timeIntervalSince(origin) > Self.tie
                || (othersWinTies && abs(o.startedAt.timeIntervalSince(startedAt)) <= Self.tie)
            guard newer else { continue }
            let from: Date
            if endedAt == nil { from = min(max(o.startedAt, startedAt), end) } // a clock slightly ahead still ends us
            else if o.startedAt < end { from = max(o.startedAt, startedAt) } else { continue }
            // Still running over there, finished here: how far it reaches isn't known yet.
            if o.endedAt == nil, !auto { continue }
            let to = min(max(o.endedAt ?? end, from), end)
            // A Stop pressed on the Mac is meant for the phone's stint, even one the phone has since ended itself.
            if to == from, !auto, !(othersWinTies && o.endedAt == o.startedAt && from > startedAt) { continue }
            if !auto, to == from { holes.append((from, end)); continue }
            holes.append((from, to))
        }
        guard !holes.isEmpty else { return nil }
        let splitAfter = origin < startedAt && others.contains { $0.endedAt.map { $0 <= startedAt } ?? false && $0.endedAt! > $0.startedAt && $0.startedAt > origin }
        holes.sort { $0.from < $1.from }
        var cuts = [(startedAt, holes[0].from)], cursor = holes[0].to
        for h in holes.dropFirst() {
            if h.from > cursor { cuts.append((cursor, h.from)) }
            cursor = max(cursor, h.to)
        }
        if cursor < end { cuts.append((cursor, end)) }
        let pieces = cuts.enumerated().compactMap { i, c in
            let p = Piece(start: c.0, end: c.1, events: Self.clip(events, from: c.0, to: c.1, first: i == 0))
            guard i > 0 else { return p }
            // After a midnight split only the rest of the use is in this stint: the part before it vouches too.
            let need = auto ? tailMin.map { splitAfter ? 1 : $0 } : 1
            return need.map { p.totals.focusedSec >= $0 } == true ? p : nil
        }
        // A hole before a midnight split that leaves all of it: cutting would only rename it, again and again.
        if pieces.count == 2, pieces[0].end == startedAt, pieces[1].start == startedAt, pieces[1].end == end { return nil }
        return pieces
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
