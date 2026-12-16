import Foundation
import Testing
import SwiftData
import Core
@testable import StintData

@MainActor @Suite struct SettlingTests {
    static var keep: [ModelContainer] = []
    let cal = PeriodCalendar(timeZone: TimeZone(identifier: "Europe/London")!)
    let t0 = ISO8601DateFormatter().date(from: "2026-11-30T09:00:00Z")!
    let a = UUID(), b = UUID()
    func at(_ min: Double) -> Date { t0 + min * 60 }
    func ctx() throws -> ModelContext {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(c)
        return c.mainContext
    }
    func all(_ c: ModelContext, _ device: String = Ledger.phone) -> [SessionRecord] { Ledger.records(c, device: device, since: .distantPast) }
    func spans(_ c: ModelContext, _ device: String = Ledger.phone) -> [[Double]] {
        all(c, device).map { [$0.startedAt.timeIntervalSince(t0) / 60, ($0.endedAt ?? .distantFuture).timeIntervalSince(t0) / 60] }
    }
    func act(_ c: ModelContext, _ cmd: SessionCommand, _ min: Double, over: RunningSession? = nil) throws -> Bool {
        try PhoneLedger.act(c, cmd, over: over, now: at(min), calendar: cal)
    }

    @Test func startBreakResumeSwitchStop() throws {
        let c = try ctx()
        #expect(try act(c, .stop, 0) == false)
        #expect(try act(c, .switchTo(taskID: a), 0))
        #expect(try act(c, .switchTo(taskID: a), 5)) // already on it
        #expect(try act(c, .breakStart, 30) && act(c, .breakStart, 31) && act(c, .breakEnd, 40))
        #expect(try act(c, .switchTo(taskID: b), 60))
        #expect(try act(c, .breakStart, 80) && act(c, .stop, 90)) // stopping on a break closes it
        let r = all(c)
        #expect(spans(c) == [[0, 60], [60, 90]] && r.map(\.firstTaskID) == [a, b] && r.allSatisfy { $0.projectID == nil })
        #expect(r.map(\.focusedSec) == [3000, 1200] && r.map(\.breakSec) == [600, 600])
        #expect(r.map(\.endKind) == ["switched", "stopped"] && r.allSatisfy { $0.isDirty && $0.device == "ios" })
        #expect(PhoneLedger.open(c) == nil)
    }

    @Test func survivesTermination() throws {
        let url = URL.temporaryDirectory.appending(path: "stint-\(UUID()).store")
        func open() throws -> ModelContext { ModelContext(try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(url: url))) }
        do { let c = try open(); _ = try act(c, .switchTo(taskID: a), 0); _ = try act(c, .breakStart, 10) }
        let c = try open()
        let r = try #require(PhoneLedger.open(c))
        #expect(RunningSession(r).onBreak && RunningSession(r).totals(at: at(20)).focusedSec == 600)
        _ = try act(c, .breakEnd, 20); _ = try act(c, .stop, 30)
        #expect(all(c).map(\.focusedSec) == [1200])
    }

    @Test func midnightEndsItWheneverTheAppNextRuns() throws {
        let c = try ctx()
        _ = try act(c, .switchTo(taskID: a), 0)
        let r = try #require(PhoneLedger.open(c))
        #expect(r.end(asOf: at(14 * 60), cal) == nil && r.end(asOf: at(40 * 60), cal) == at(15 * 60))
        _ = try act(c, .switchTo(taskID: a), 40 * 60) // next day: a new stint, not the old one
        #expect(spans(c).first == [0, 15 * 60] && all(c).count == 2)
    }

    @Test func clockSetBackNeverMakesANegativeStint() throws {
        let c = try ctx()
        _ = try act(c, .switchTo(taskID: a), 60); _ = try act(c, .stop, 10)
        #expect(spans(c) == [[60, 60]])
    }

    @Test func takesOverAMacThatIsntAnswering() throws {
        let mac = RunningSession(id: UUID(), projectID: a, firstTaskID: nil, startedAt: at(-60), lastSeen: at(-30), events: [])
        let stop = try ctx(), brk = try ctx(), resume = try ctx()
        #expect(try act(stop, .stop, 0, over: mac) && spans(stop) == [[0, 0]]) // a marker that ends the Mac's
        #expect(try act(brk, .breakStart, 0, over: mac) && RunningSession(#require(PhoneLedger.open(brk))).onBreak)
        #expect(try act(resume, .breakEnd, 0, over: mac) && !RunningSession(#require(PhoneLedger.open(resume))).onBreak)
    }

    @Test func yieldsToANewerMacStint() throws {
        let c = try ctx()
        _ = try act(c, .switchTo(taskID: a), 0)
        #expect(try PhoneLedger.settle(c, mac: [Stint(id: UUID(), startedAt: at(-30), endedAt: nil)], now: at(10), calendar: cal) == false)
        #expect(try PhoneLedger.settle(c, mac: [Stint(id: UUID(), startedAt: at(20), endedAt: nil)], now: at(30), calendar: cal))
        #expect(spans(c) == [[0, 20]] && all(c)[0].focusedSec == 1200)
    }

    /// Both offline, then both sync: whatever the order, every minute is counted once and none is lost.
    @Test func bothOfflineNothingLostNothingTwice() throws {
        let c = try ctx()
        _ = try act(c, .switchTo(taskID: a), 0); _ = try act(c, .stop, 180)
        let mac = SessionRecord(projectID: b, firstTaskID: nil, plannedMin: 0, startedAt: at(60), allowData: Data("[]".utf8))
        mac.endedAt = at(90); mac.setTotals(SessionTotals(focusedSec: 1800)); c.insert(mac)
        let early = SessionRecord(projectID: b, firstTaskID: nil, plannedMin: 0, startedAt: at(-60), allowData: Data("[]".utf8))
        early.endedAt = at(30); early.setTotals(SessionTotals(focusedSec: 5400)); c.insert(early)
        func others(_ d: String) -> [Stint] { all(c, d).map { $0.stint(asOf: at(300), cal) } }
        for _ in 0..<2 { // the second pass must change nothing
            try PhoneLedger.settle(c, mac: others(Ledger.mac), now: at(300), calendar: cal)
            try Ledger.settleClosed(c, device: Ledger.mac, others: others(Ledger.phone), now: at(300), calendar: cal) { _ in true }
        }
        #expect(spans(c) == [[0, 60], [90, 180]] && spans(c, Ledger.mac) == [[-60, 0], [60, 90]])
        #expect((all(c) + all(c, Ledger.mac)).reduce(0) { $0 + $1.focusedSec } == 240 * 60) // -60…180, once each
    }

    @Test func phoneRowsSurviveAMacRestart() throws {
        let c = try ctx()
        _ = try act(c, .switchTo(taskID: a), 0)
        #expect(try Ledger.recoverOrphans(c, now: at(10)).isEmpty && PhoneLedger.open(c) != nil)
    }
}
