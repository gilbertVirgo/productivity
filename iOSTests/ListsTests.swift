import Foundation
import Testing
import SwiftData
import Core
import StintData
@testable import Stint

@MainActor @Suite struct ListsTests {
    @Test func weekResultsAreWeeklyHoursNewestFirst() {
        let p = UUID()
        func r(_ period: String, _ day: String, kind: String = "hours", target: Double = 2) -> GoalResultRecord {
            GoalResultRecord(projectID: p, period: period, periodStart: date(day), goalKind: kind, target: target, actual: 1, met: false)
        }
        let h = weekResults([r("day", "2026-11-24T00:00:00Z"), r("week", "2026-11-16T00:00:00Z"), r("week", "2026-11-23T00:00:00Z"),
                             r("week", "2026-11-23T00:00:00Z", target: 9), r("week", "2026-11-23T00:00:00Z", kind: "tasks")])
        #expect(h.map(\.weekStart) == [date("2026-11-23T00:00:00Z"), date("2026-11-16T00:00:00Z")])
        #expect(h[0].results.map(\.target) == [9, 2])
        #expect(weekTitle(h[0].weekStart, now: date("2026-12-02T12:00:00Z")) == "Last week")
        #expect(weekTitle(h[1].weekStart, now: date("2026-12-02T12:00:00Z")) != "Last week")
    }
}

private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
