import Foundation
import Testing
@testable import Core

@Suite struct FreeTimeTests {
    let t0 = ISO8601DateFormatter().date(from: "2026-11-30T09:00:00Z")!
    func iv(_ a: Double, _ b: Double) -> DateInterval { DateInterval(start: t0 + a * 60, end: t0 + b * 60) }

    @Test func whatIsLeft() {
        #expect(freeTime(in: iv(0, 60), occupied: []) == [iv(0, 60)])
        #expect(freeTime(in: iv(0, 60), occupied: [iv(-10, 10), iv(50, 70)]) == [iv(10, 50)])
        #expect(freeTime(in: iv(0, 60), occupied: [iv(30, 40), iv(20, 35)]) == [iv(0, 20), iv(40, 60)]) // unsorted, overlapping
        #expect(freeTime(in: iv(0, 60), occupied: [iv(-5, 90)]).isEmpty)
        #expect(freeTime(in: iv(0, 60), occupied: [iv(0.5, 60)]).isEmpty) // half a minute is dropped
        #expect(freeTime(in: iv(0, 60), occupied: [iv(30, 30)]) == [iv(0, 60)]) // zero length takes nothing
    }

    @Test func prefill() {
        let day = iv(-540, 900)
        #expect(latestGap(in: day, occupied: [], now: t0) == nil)
        #expect(latestGap(in: day, occupied: [iv(0, 30), iv(60, 90)], now: t0 + 90 * 60) == iv(30, 60))
        #expect(latestGap(in: day, occupied: [iv(0, 30), iv(60, 90)], now: t0 + 120 * 60) == iv(90, 120))
        #expect(latestGap(in: day, occupied: [iv(0, 30)], now: t0 + 2000 * 60) == nil) // a past day has no "until now"
    }

    /// 23 and 25 hour days: lengths are real seconds, never wall-clock hours.
    @Test func clockChanges() {
        let cal = PeriodCalendar(timeZone: TimeZone(identifier: "Europe/London")!), f = ISO8601DateFormatter()
        for (noon, hours) in [("2026-03-29T12:00:00Z", 23.0), ("2026-10-25T12:00:00Z", 25.0)] {
            let day = cal.dayInterval(containing: f.date(from: noon)!)
            #expect(freeTime(in: day, occupied: []).reduce(0) { $0 + $1.duration } == hours * 3600)
        }
    }
}
