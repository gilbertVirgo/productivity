import Foundation

/// What is left of `asked` once `occupied` has taken its time (spec 2026-11-30 add time §4). Under a minute is dropped.
public func freeTime(in asked: DateInterval, occupied: [DateInterval]) -> [DateInterval] {
    var cursor = asked.start, out: [DateInterval] = []
    func keep(to end: Date) { if end.timeIntervalSince(cursor) >= 60 { out.append(DateInterval(start: cursor, end: end)) } }
    for o in occupied.sorted(by: { $0.start < $1.start }) where o.duration > 0 && o.end > asked.start && o.start < asked.end {
        keep(to: o.start)
        cursor = max(cursor, o.end)
    }
    keep(to: asked.end)
    return out
}

/// The latest gap between two stints of the day, or between its last one and now. nil on a day without stints.
public func latestGap(in day: DateInterval, occupied: [DateInterval], now: Date) -> DateInterval? {
    let on = occupied.filter { $0.duration > 0 && $0.end > day.start && $0.start < day.end }
    guard let first = on.map(\.start).min(), let last = on.map(\.end).max() else { return nil }
    let from = max(first, day.start), to = now < day.end ? now : last
    guard to > from else { return nil }
    return freeTime(in: DateInterval(start: from, end: to), occupied: on).last
}
