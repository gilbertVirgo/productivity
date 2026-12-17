import Foundation

/// The day as a vertical timeline (spec 2026-12-15 §3): what a drag shows and what it saves. Pure: the apps draw it, StintData saves it.
public enum Timeline {
    /// A bar as a drag sees it.
    public struct Bar: Equatable, Sendable {
        public var id: String, start: Date, end: Date
        public init(id: String, start: Date, end: Date) { self.id = id; self.start = start; self.end = end }
    }
    public enum Edge: Sendable { case start, end }

    /// Idle or asleep time inside a finished stint that nothing counts yet: a dashed box with Count it.
    public struct Idle: Equatable, Sendable {
        public var sessionID: UUID, span: DateInterval, asleep: Bool
    }

    /// `edge` of bar `id` dragged to `t`. Always from the bars as they were when the drag began, so shrinking back brings a
    /// neighbour back (decision 3). A neighbour the bar reaches shrinks; one it covers goes. The bar keeps `minLength` and
    /// stays inside `bounds` (the day, up to now).
    public static func push(_ bars: [Bar], id: String, edge: Edge, to t: Date, bounds: DateInterval, minLength: TimeInterval = 60) -> [Bar] {
        guard let i = bars.firstIndex(where: { $0.id == id }) else { return bars }
        var out = bars
        switch edge {
        case .end:
            out[i].end = min(bounds.end, max(out[i].start.addingTimeInterval(minLength), t))
            for j in out.indices where j != i && out[j].start >= out[i].start && out[j].start < out[i].end { out[j].start = out[i].end }
        case .start:
            out[i].start = max(bounds.start, min(out[i].end.addingTimeInterval(-minLength), t))
            for j in out.indices where j != i && out[j].end <= out[i].end && out[j].end > out[i].start { out[j].end = out[i].start }
        }
        return out.filter { $0.end > $0.start }
    }

    /// A bar moved whole so it starts at `start` (kept inside `bounds`): neighbours it now covers are pushed back as by an edge.
    public static func move(_ bars: [Bar], id: String, to start: Date, bounds: DateInterval) -> [Bar] {
        guard let b = bars.first(where: { $0.id == id }) else { return bars }
        let len = b.end.timeIntervalSince(b.start)
        guard bounds.duration >= len else { return bars }
        let s = min(max(start, bounds.start), bounds.end.addingTimeInterval(-len)), later = s > b.start
        let first = push(bars, id: id, edge: later ? .end : .start, to: later ? s.addingTimeInterval(len) : s, bounds: bounds)
        return push(first, id: id, edge: later ? .start : .end, to: later ? s : s.addingTimeInterval(len), bounds: bounds)
    }

    /// Where a dragged edge lands (decision 19): an edge within `reach` (nearby bars, the now line), else the nearest `step`.
    public static func snap(_ t: Date, to edges: [Date], reach: TimeInterval, step: TimeInterval = 300) -> Date {
        if let e = edges.min(by: { abs($0.timeIntervalSince(t)) < abs($1.timeIntervalSince(t)) }), abs(e.timeIntervalSince(t)) <= reach { return e }
        return Date(timeIntervalSince1970: (t.timeIntervalSince1970 / step).rounded() * step)
    }

    /// What resizing a bar saves: the stretches it took (they count for its task now) and the ones it gave up (they count for nothing).
    public static func saves(from old: DateInterval, to new: DateInterval) -> (claim: [DateInterval], remove: [DateInterval]) {
        var claim: [DateInterval] = [], remove: [DateInterval] = []
        if new.start < old.start { claim.append(DateInterval(start: new.start, end: min(old.start, new.end))) }
        if new.start > old.start { remove.append(DateInterval(start: old.start, end: min(new.start, old.end))) }
        if new.end > old.end { claim.append(DateInterval(start: max(old.end, new.start), end: new.end)) }
        if new.end < old.end { remove.append(DateInterval(start: max(new.end, old.start), end: old.end)) }
        return (claim.filter { $0.duration > 0 }, remove.filter { $0.duration > 0 })
    }

    /// The rows drawn as bars, and how many short ones are hidden behind Show (decision 20).
    public static func shown(_ rows: [Part], all: Bool, under: TimeInterval = 60) -> (bars: [Part], hidden: Int) {
        let short = rows.filter { $0.end.timeIntervalSince($0.start) < under }
        return (all ? rows : rows.filter { $0.end.timeIntervalSince($0.start) >= under }, all ? 0 : short.count)
    }

    /// Idle and asleep stretches of finished stints, less what a `focus` or `remove` move covers. Stints whose events aren't
    /// known here show none.
    public static func idle(_ recorded: [Recorded], moves: [Move], under: TimeInterval = 60) -> [Idle] {
        var out: [Idle] = []
        for r in recorded.sorted(by: { $0.start < $1.start }) {
            guard let events = r.events else { continue }
            for s in idleStretches(start: r.start, end: r.end, events: events) {
                for seg in Credit.segments(task: r.taskID, project: r.projectID, start: s.span.start, end: s.span.end, moves: moves, group: { _ in nil })
                where !seg.focus {
                    let span = DateInterval(start: Credit.date(seg.start), end: Credit.date(seg.end))
                    if let l = out.last, l.sessionID == r.id, l.asleep == s.asleep, Credit.ms(l.span.end) == seg.start { out[out.count - 1].span.end = span.end }
                    else { out.append(Idle(sessionID: r.id, span: span, asleep: s.asleep)) }
                }
            }
        }
        return out.filter { $0.span.duration >= under }
    }
}
