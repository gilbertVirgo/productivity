import Foundation
import Testing
import Core
import StintData
@testable import Stint

@MainActor @Suite struct SpokenPastTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ m: Double) -> Date { t0 + m * 60 }
    func iv(_ a: Double, _ b: Double) -> DateInterval { DateInterval(start: at(a), end: at(b)) }
    let acme = UUID()
    func name(_ id: UUID) -> String { id == acme ? "Acme" : "Other" }

    @Test func cutAtNowAndFuture() {
        #expect(AddTimeCheck.spoken(iv(10, 50), taken: [], now: at(30), name: name).free == [iv(10, 30)])
        #expect(AddTimeCheck.spoken(iv(40, 50), taken: [], now: at(30), name: name).problem == "That time is still to come")
    }

    @Test func recordedTimeIsLeftOut() {
        let c = AddTimeCheck.spoken(iv(0, 40), taken: [Taken(projectID: acme, span: iv(15, 30))], now: at(60), name: name)
        #expect(c.free == [iv(0, 15), iv(30, 40)] && c.note?.hasPrefix("Acme was recorded") == true)
        #expect(AddTimeCheck.spoken(iv(15, 30), taken: [Taken(projectID: acme, span: iv(0, 40))], now: at(60), name: name).problem == "All of this time is already recorded.")
    }

    @Test func aLaterRowCantCountWhatAnEarlierOneAdds() {
        let a = DraftTask(title: "A", projectID: acme, estimateMin: nil, estimateGuessed: false, past: iv(0, 30))
        let b = DraftTask(title: "B", projectID: acme, estimateMin: nil, estimateGuessed: false, past: iv(20, 40))
        let off = DraftTask(title: "C", projectID: acme, estimateMin: nil, estimateGuessed: false, checked: false, past: iv(0, 40))
        let c = AddTimeCheck.spoken([a, b, off], taken: [], now: at(60), name: name)
        #expect(c[a.id]?.free == [iv(0, 30)] && c[b.id]?.free == [iv(30, 40)] && c[off.id] == nil)
    }

    @Test func rangeFromPickers() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let day = cal.startOfDay(for: t0)
        let r = PastRange.make(day: day, from: day + 13.5 * 3600 + 86400 * 5, to: day + 14 * 3600 - 86400, calendar: cal) // only hour and minute count
        #expect(r == DateInterval(start: day + 13.5 * 3600, end: day + 14 * 3600))
        #expect(PastRange.make(day: day, from: day + 3600, to: day + 3600, calendar: cal) == nil)
    }

    @Test func sameAmountsAllowTheWiresSlack() {
        #expect(AddPress.same([iv(0, 10)], [DateInterval(start: at(0) + 0.0004, end: at(10))]))
        #expect(!AddPress.same([iv(0, 10)], [iv(0, 9)]))
        #expect(AddPress.same([], []))
    }
}
