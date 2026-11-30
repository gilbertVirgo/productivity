import Foundation

/// The day as a line (spec 2026-11-30 day line): focused stretches, a tick per completed card, between the two pings' times.
public struct DayLine: Codable, Sendable, Equatable {
    public struct Stretch: Codable, Sendable, Equatable {
        public var start: Date, end: Date, colorHex: String
        public init(start: Date, end: Date, colorHex: String) { self.start = start; self.end = end; self.colorHex = colorHex }
    }
    public var stretches: [Stretch]
    public var ticks: [Date]
    public var done: Int, total: Int
    /// What the line spans: the working day, widened to the hour for work outside it.
    public var from: Date, to: Date
    /// The working day itself.
    public var planFrom: Date, planTo: Date

    public static func make(stretches: [Stretch], ticks: [Date], done: Int, total: Int, fromMinute: Int, toMinute: Int,
                            now: Date, calendar: PeriodCalendar) -> DayLine {
        let c = calendar.calendar, day = calendar.dayInterval(containing: now)
        func at(_ m: Int) -> Date { c.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: now) ?? day.start }
        let from = at(fromMinute)
        // Pings set the wrong way round still need a line.
        let to = toMinute > fromMinute ? at(toMinute) : min(day.end, from.addingTimeInterval(3600))
        let shown = stretches.compactMap { s -> Stretch? in
            let a = max(s.start, day.start), b = min(s.end, day.end)
            return b > a ? Stretch(start: a, end: b, colorHex: s.colorHex) : nil
        }.sorted { $0.start < $1.start }
        let marks = ticks.filter { $0 >= day.start && $0 < day.end }.sorted()
        let edges = shown.flatMap { [$0.start, $0.end] } + marks
        func hour(_ d: Date) -> Date { c.dateInterval(of: .hour, for: d)!.start }
        var lo = from, hi = to
        if let e = edges.min(), e < lo { lo = hour(e) }
        if let e = edges.max(), e > hi { hi = hour(e) == e ? e : hour(e).addingTimeInterval(3600) }
        return DayLine(stretches: shown, ticks: marks, done: done, total: total, from: lo, to: min(hi, day.end), planFrom: from, planTo: to)
    }

    public var focusedSec: Int { stretches.reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start)) } }

    /// 0…1 along the line.
    public func position(_ d: Date) -> Double {
        min(1, max(0, d.timeIntervalSince(from) / max(1, to.timeIntervalSince(from))))
    }

    /// Seconds of the working day left; 0 once it's over, nil before it starts.
    public func leftSec(at now: Date) -> Int? {
        now < planFrom ? nil : max(0, Int(planTo.timeIntervalSince(now)))
    }
}
