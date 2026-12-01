import Foundation
import Testing
import SwiftData
import Core
@testable import StintData

@MainActor @Suite struct AddedTests {
    static var keep: [ModelContainer] = []
    let cal = PeriodCalendar(timeZone: TimeZone(identifier: "Europe/London")!)
    let t0 = ISO8601DateFormatter().date(from: "2026-11-30T09:00:00Z")!
    let a = UUID(), b = UUID()
    func at(_ m: Double) -> Date { t0 + m * 60 }
    func iv(_ x: Double, _ y: Double) -> DateInterval { DateInterval(start: at(x), end: at(y)) }
    func ctx() throws -> ModelContext {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(c)
        return c.mainContext
    }
    func spans(_ c: ModelContext) -> [[Double]] {
        Ledger.addedRows(c).map { r in [r.startedAt, r.endedAt!].map { ($0.timeIntervalSince(t0) / 60).rounded() } } // a trim leaves 2 ms
    }

    @Test func addsWhatIsFree() throws {
        let c = try ctx()
        let rows = try Ledger.addTime(c, projectID: a, in: iv(0, 60), taken: [iv(20, 30)], now: at(90))
        #expect(spans(c) == [[0, 20], [30, 60]])
        #expect(rows.allSatisfy { $0.device == "added" && $0.endKind == "stopped" && $0.isDirty && $0.createdAt == at(90) })
        #expect(rows.map(\.focusedSec) == [1200, 1800])
        #expect(try c.fetchCount(FetchDescriptor<PointEvent>()) == 0)
        // Added time is occupied too.
        #expect(try Ledger.addTime(c, projectID: b, in: iv(0, 20), taken: [], now: at(91)).isEmpty)
    }

    @Test func removing() throws {
        let c = try ctx()
        let r = try Ledger.addTime(c, projectID: a, in: iv(0, 60), taken: [], now: at(90))[0]
        r.syncedAt = r.updatedAt
        try Ledger.removeAdded(c, r, now: at(90)) // same instant: still newer
        #expect(spans(c).isEmpty && r.endedAt == r.startedAt && r.focusedSec == 0 && r.isDirty)
    }

    @Test func trimsTheSameOnBothDevices() throws {
        let one = try ctx(), two = try ctx()
        let r = try Ledger.addTime(one, projectID: a, in: iv(0, 60), taken: [], now: at(90))[0]
        let copy = SessionRecord(projectID: a, firstTaskID: nil, plannedMin: 0, startedAt: r.startedAt, allowData: Data("[]".utf8))
        copy.id = r.id; copy.device = r.device; copy.createdAt = r.createdAt; copy.updatedAt = r.updatedAt
        copy.endedAt = r.endedAt; copy.endKind = r.endKind
        two.insert(copy)
        for c in [one, two] {
            #expect(try Ledger.trimAdded(c, recorded: [iv(20, 30)], now: at(100)))
            #expect(spans(c) == [[0, 20], [30, 60]])
            #expect(try !Ledger.trimAdded(c, recorded: [iv(20, 30)], now: at(101)))
        }
        #expect(Ledger.addedRows(one).map(\.id) == Ledger.addedRows(two).map(\.id))
        #expect(try Ledger.trimAdded(one, recorded: [iv(-5, 90)], now: at(110)))
        #expect(spans(one).isEmpty)
    }

    /// Times lose their fractions of a millisecond on the wire: that is not an overlap to trim, again and again.
    @Test func ignoresRoundingOnTheWire() throws {
        let c = try ctx()
        _ = try Ledger.addTime(c, projectID: a, in: iv(0, 60), taken: [], now: at(90))
        #expect(try !Ledger.trimAdded(c, recorded: [DateInterval(start: at(60) - 0.0009, end: at(80))], now: at(100)))
    }

    @Test func theOneAddedFirstKeepsTheTime() throws {
        let c = try ctx()
        for (p, when) in [(b, 95.0), (a, 90.0)] {
            let r = SessionRecord(projectID: p, firstTaskID: nil, plannedMin: 0, startedAt: at(0), allowData: Data("[]".utf8))
            r.device = Ledger.added; r.createdAt = at(when); r.endedAt = at(60); r.endKind = "stopped"
            c.insert(r)
        }
        #expect(try Ledger.trimAdded(c, recorded: [], now: at(100)))
        #expect(Ledger.addedRows(c).map(\.projectID) == [a])
    }

    @Test func adjoiningRunningStint() throws {
        let c = try ctx()
        _ = try Ledger.addTime(c, projectID: a, in: iv(0, 20), taken: [], now: at(90))
        _ = try Ledger.addTime(c, projectID: a, in: iv(20, 42), taken: [], now: at(91))
        #expect(abs(Ledger.adjoining(c, projectID: a, startedAt: at(42) + 0.001) - 2520) < 0.01)
        #expect(Ledger.adjoining(c, projectID: b, startedAt: at(42)) == 0)
        #expect(Ledger.adjoining(c, projectID: a, startedAt: at(43)) == 0)
    }

    /// The merge must not see added rows: not inside a running stint, not zero-length, not ending at midnight.
    @Test func invisibleToTheMerge() throws {
        let c = try ctx()
        _ = try PhoneLedger.act(c, .switchTo(projectID: a), now: at(0), calendar: cal)
        for (x, y) in [(-30.0, -10.0), (10.0, 20.0), (30.0, 30.0), (60.0, 15 * 60.0)] {
            let r = SessionRecord(projectID: b, firstTaskID: nil, plannedMin: 0, startedAt: at(x), allowData: Data("[]".utf8))
            r.device = Ledger.added; r.endedAt = at(y); r.endKind = "stopped"
            c.insert(r)
        }
        try c.save()
        #expect(try !PhoneLedger.settle(c, mac: [], now: at(90), calendar: cal))
        #expect(PhoneLedger.open(c)?.startedAt == at(0))
    }

    @Test func adjoiningRecoversAFractionalStart() throws {
        let c = try ctx()
        let s = at(10) + 0.4567
        _ = try Ledger.addTime(c, projectID: a, in: DateInterval(start: s, end: at(30)), taken: [], now: at(90))
        let running = at(30) + 0.001
        #expect(abs(running.addingTimeInterval(-Ledger.adjoining(c, projectID: a, startedAt: running)).timeIntervalSince(s)) < 0.01)
    }

    @Test func wireRoundingBetweenAddedRowsIsNotATrim() throws {
        let c = try ctx()
        for (x, y) in [(0.0, 30.0), (30.0, 60.0)] {
            let r = SessionRecord(projectID: a, firstTaskID: nil, plannedMin: 0, startedAt: at(x) - 0.0009, allowData: Data("[]".utf8))
            r.device = Ledger.added; r.createdAt = at(90); r.endedAt = at(y); r.endKind = "stopped"
            c.insert(r)
        }
        #expect(try !Ledger.trimAdded(c, recorded: [], now: at(100)))
        #expect(try Ledger.trimAdded(c, recorded: [iv(20, 40)], now: at(101)))
        #expect(try !Ledger.trimAdded(c, recorded: [iv(20, 40)], now: at(102)))
    }
}
