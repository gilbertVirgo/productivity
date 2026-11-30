import Foundation
import Testing
@testable import Core

@Suite struct DayPlanTests {
    let cal = PeriodCalendar(timeZone: TimeZone(identifier: "Europe/London")!)
    let now = Date(timeIntervalSince1970: 1_796_034_000) // 2026-11-30, morning

    @Test func anotherDaysPlanIsNoPlan() {
        let p = DayPlan(day: "2026-11-30", taskIDs: [UUID()])
        #expect(DayPlan.today(p, now: now, calendar: cal) == p)
        let next = DayPlan.today(p, now: now + 86_400, calendar: cal)
        #expect(next == DayPlan(day: "2026-12-01") && next.asks)
    }

    @Test func asksUntilPlannedSkippedOrFinished() {
        #expect(DayPlan(day: "d").asks)
        #expect(!DayPlan(day: "d", taskIDs: [UUID()]).asks)
        #expect(!DayPlan(day: "d", skipped: true).asks)
        #expect(!DayPlan(day: "d", finished: true).asks)
    }

    @Test func pictureColoursAreReadable() {
        for hex in ["#0F7B6C", "#B7671F", "#6E56CF", "#2F6FB5", "#B5476A", "#000000", "#00F", "junk"] {
            let out = PictureColor.readable(hex)
            #expect(PictureColor.contrast(UInt32(out.dropFirst(), radix: 16)!) >= 4.5)
        }
        #expect(PictureColor.readable("#FFFFFF") == "#FFFFFF")
    }
}
