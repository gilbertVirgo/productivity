import Foundation
import Testing
@testable import Core

@Suite struct DayLineTests {
    let cal = PeriodCalendar(timeZone: TimeZone(identifier: "UTC")!)
    func at(_ hm: String) -> Date { date("2026-11-30T\(hm):00Z") }
    func line(_ s: [DayLine.Stretch], now: String = "13:20", from: Int = 540, to: Int = 1005, ticks: [Date] = []) -> DayLine {
        DayLine.make(stretches: s, ticks: ticks, done: 3, total: 6, fromMinute: from, toMinute: to, now: at(now), calendar: cal)
    }
    func stretch(_ a: String, _ b: String) -> DayLine.Stretch { .init(start: at(a), end: at(b), colorHex: "#0F7B6C") }

    @Test func stretchesLeaveOutEverythingButFocus() {
        let s = focusedStretches(start: at("09:00"), end: at("12:00"), events: [
            SessionEvent(.breakStart, at: at("10:00")), SessionEvent(.breakEnd, at: at("10:15")),
            SessionEvent(.offtaskStart, at: at("11:00")), SessionEvent(.offtaskEnd, at: at("11:10")),
            SessionEvent(.idleStart, at: at("11:50"))])
        #expect(s == [DateInterval(start: at("09:00"), end: at("10:00")), DateInterval(start: at("10:15"), end: at("11:00")),
                      DateInterval(start: at("11:10"), end: at("11:50"))])
    }

    @Test func stretchesMatchTotalsAndJoinAcrossOtherEvents() {
        let ev = [SessionEvent(.wake, at: at("09:30")), SessionEvent(.sleep, at: at("10:00")), SessionEvent(.idleStart, at: at("10:00"))]
        let s = focusedStretches(start: at("09:00"), end: at("11:00"), events: ev)
        #expect(s == [DateInterval(start: at("09:00"), end: at("10:00"))])
        #expect(sessionTotals(start: at("09:00"), end: at("11:00"), events: ev).focusedSec == 3600)
        #expect(focusedStretches(start: at("10:00"), end: at("09:00"), events: []).isEmpty)
    }

    @Test func positionsAndTimeLeft() {
        let l = line([stretch("09:00", "10:33")])
        #expect(abs(l.position(at("10:33")) - 0.2) < 0.0001)
        #expect(l.position(at("08:00")) == 0 && l.position(at("20:00")) == 1)
        #expect(l.focusedSec == 93 * 60)
        #expect(l.leftSec(at: at("13:20")) == 205 * 60)
        #expect(l.leftSec(at: at("17:00")) == 0)
        #expect(l.leftSec(at: at("07:00")) == nil)
    }

    @Test func widensForWorkOutsideHours() {
        let l = line([stretch("07:20", "08:00")], now: "19:10", ticks: [at("18:30")])
        #expect(l.from == at("07:00") && l.to == at("19:00"))
        #expect(l.planTo == at("16:45"))
    }

    @Test func clipsToTodayAndSurvivesBackwardsHours() {
        let y = DayLine.Stretch(start: date("2026-11-29T23:00:00Z"), end: at("01:00"), colorHex: "#FFFFFF")
        let l = line([y], from: 1020, to: 540)
        #expect(l.focusedSec == 3600 && l.from == at("00:00"))
        #expect(l.to > l.from && l.planTo == at("18:00"))
    }

    @Test func oldSnapshotsDecodeAndYesterdaysLineGoes() throws {
        var s = WidgetSnapshot.build(projects: [], sessions: [], pointsToday: 0, now: at("13:20"), calendar: cal)
        s.day = line([stretch("09:00", "10:00")])
        #expect(try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(s)) == s)
        #expect(s.asOf(at("15:00"), calendar: cal).day == s.day)
        #expect(s.asOf(date("2026-12-01T08:00:00Z"), calendar: cal).day == nil)
        let old = Data(#"{"generatedAt":0,"lines":[],"pointsToday":0}"#.utf8)
        #expect(try JSONDecoder().decode(WidgetSnapshot.self, from: old).day == nil)
    }
}
