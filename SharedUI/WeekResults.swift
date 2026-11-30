import SwiftUI
import Core
import StintData

struct WeekGoals: Identifiable {
    var weekStart: Date
    var results: [GoalResultRecord]
    var id: Date { weekStart }
}

private let gmt: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }()
private let utc = PeriodCalendar(timeZone: TimeZone(identifier: "UTC")!)

/// Weekly hour goals by week, newest first. Daily and task-count results stay stored but aren't shown.
/// `periodStart` is stored as UTC midnight (Mapping), so group in UTC.
func weekResults(_ records: [GoalResultRecord]) -> [WeekGoals] {
    Dictionary(grouping: records.filter { $0.period == "week" && $0.goalKind == "hours" }) { utc.weekInterval(containing: $0.periodStart).start }
        .map { WeekGoals(weekStart: $0, results: $1.sorted { $0.target > $1.target }) }
        .sorted { $0.weekStart > $1.weekStart }
}

/// "Last week", then "16 to 22 Nov". `start` is UTC midnight.
func weekTitle(_ start: Date, now: Date = .now) -> String {
    let local = PeriodCalendar(timeZone: .current), days = Calendar.current.dateComponents([.year, .month, .day], from: local.weekInterval(containing: now).start)
    if let this = gmt.date(from: days), this.addingTimeInterval(-7 * 86400) == start { return "Last week" }
    return range(start, start.addingTimeInterval(6 * 86400), .gmt)
}

/// "30 Nov to 6 Dec".
func weekRange(_ week: DateInterval) -> String { range(week.start, week.end.addingTimeInterval(-1), .current) }

private func range(_ a: Date, _ b: Date, _ zone: TimeZone) -> String {
    let f = Date.FormatStyle(timeZone: zone).day().month(.abbreviated)
    return "\(a.formatted(f)) to \(b.formatted(f))"
}

struct ResultRow: View {
    let result: GoalResultRecord
    let name: String
    let opens: Bool
    var body: some View {
        Row(result.met ? "Met" : "Missed", opens: opens, bold: true) { Text(name) } value: {
            Text("\(spentText(Int((result.actual * 3600).rounded()))) of \(goalText(Int((result.target * 3600).rounded())))")
        }
        .accessibilityElement(children: .combine)
    }
}
