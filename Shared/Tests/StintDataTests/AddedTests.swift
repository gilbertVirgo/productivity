import Foundation
import Testing
import SwiftData
import Core
@testable import StintData

@MainActor @Suite struct AddedTests {
    static var keep: [ModelContainer] = []
    static let fuzzCases = 200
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
        let rows = try Ledger.addTime(c, projectID: a, in: iv(0, 60), taken: [iv(20, 30)], device: Ledger.mac, now: at(90))
        #expect(spans(c) == [[0, 20], [30, 60]])
        #expect(rows.allSatisfy { $0.device == "added" && $0.endKind == "stopped" && $0.isDirty && $0.createdAt == at(90) })
        #expect(rows.map(\.focusedSec) == [1200, 1800])
        #expect(try c.fetchCount(FetchDescriptor<PointEvent>()) == 0)
        // Added time is occupied too.
        #expect(try Ledger.addTime(c, projectID: b, in: iv(0, 20), taken: [], device: Ledger.mac, now: at(91)).isEmpty)
    }

    @Test func removing() throws {
        let c = try ctx()
        let r = try Ledger.addTime(c, projectID: a, in: iv(0, 60), taken: [], device: Ledger.mac, now: at(90))[0]
        r.syncedAt = r.updatedAt
        try Ledger.removeAdded(c, r, device: Ledger.mac, now: at(90)) // same instant: still newer
        #expect(spans(c).isEmpty && r.endedAt == r.startedAt && r.focusedSec == 0 && r.isDirty)
    }

    @Test func trimsTheSameOnBothDevices() throws {
        let one = try ctx(), two = try ctx()
        let r = try Ledger.addTime(one, projectID: a, in: iv(0, 60), taken: [], device: Ledger.mac, now: at(90))[0]
        let copy = SessionRecord(projectID: a, firstTaskID: nil, plannedMin: 0, startedAt: r.startedAt, allowData: Data("[]".utf8))
        copy.id = r.id; copy.device = r.device; copy.createdAt = r.createdAt; copy.updatedAt = r.updatedAt
        copy.endedAt = r.endedAt; copy.endKind = r.endKind
        two.insert(copy)
        for c in [one, two] {
            #expect(try Ledger.trimAdded(c, recorded: [iv(20, 30)], device: Ledger.mac, now: at(100)))
            #expect(spans(c) == [[0, 20], [30, 60]])
            #expect(try !Ledger.trimAdded(c, recorded: [iv(20, 30)], device: Ledger.mac, now: at(101)))
        }
        #expect(Ledger.addedRows(one).map(\.id) == Ledger.addedRows(two).map(\.id))
        #expect(try Ledger.trimAdded(one, recorded: [iv(-5, 90)], device: Ledger.mac, now: at(110)))
        #expect(spans(one).isEmpty)
    }

    /// Times lose their fractions of a millisecond on the wire: that is not an overlap to trim, again and again.
    @Test func ignoresRoundingOnTheWire() throws {
        let c = try ctx()
        _ = try Ledger.addTime(c, projectID: a, in: iv(0, 60), taken: [], device: Ledger.mac, now: at(90))
        #expect(try !Ledger.trimAdded(c, recorded: [DateInterval(start: at(60) - 0.0009, end: at(80))], device: Ledger.mac, now: at(100)))
    }

    @Test func theOneAddedFirstKeepsTheTime() throws {
        let c = try ctx()
        for (p, when) in [(b, 95.0), (a, 90.0)] {
            let r = SessionRecord(projectID: p, firstTaskID: nil, plannedMin: 0, startedAt: at(0), allowData: Data("[]".utf8))
            r.device = Ledger.added; r.createdAt = at(when); r.endedAt = at(60); r.endKind = "stopped"
            c.insert(r)
        }
        #expect(try Ledger.trimAdded(c, recorded: [], device: Ledger.mac, now: at(100)))
        #expect(Ledger.addedRows(c).map(\.projectID) == [a])
    }

    @Test func adjoiningRunningStint() throws {
        let c = try ctx()
        _ = try Ledger.addTime(c, projectID: a, in: iv(0, 20), taken: [], device: Ledger.mac, now: at(90))
        _ = try Ledger.addTime(c, projectID: a, in: iv(20, 42), taken: [], device: Ledger.mac, now: at(91))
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
        _ = try Ledger.addTime(c, projectID: a, in: DateInterval(start: s, end: at(30)), taken: [], device: Ledger.mac, now: at(90))
        let running = at(30) + 0.001
        #expect(abs(running.addingTimeInterval(-Ledger.adjoining(c, projectID: a, startedAt: running)).timeIntervalSince(s)) < 0.01)
    }

    /// Stint plus lead is the true span from where the added time begins, by Core's whole-second rule, whatever the fractions.
    @Test(arguments: [0.4, 0.6, 0.999, 0.0, 0.001]) func leadAndStintAddUpToTheWholeSpan(frac: Double) throws {
        func whole(_ d: Date) -> Int { Int(floor(d.timeIntervalSince1970)) }
        for other in [0.4, 0.6, 0.999, 0.0, 0.001] {
            let c = try ctx()
            let from = at(10) + frac, mid = at(20) + other, start = at(30) + other.squareRoot() // two rows, then the stint
            _ = try Ledger.addTime(c, projectID: a, in: DateInterval(start: from, end: mid), taken: [], device: Ledger.mac, now: at(90))
            _ = try Ledger.addTime(c, projectID: a, in: DateInterval(start: mid, end: start), taken: [], device: Ledger.mac, now: at(91))
            #expect(Ledger.chainStart(c, projectID: a, startedAt: start) == from)
            for now in [start + 100, start + 100.5, at(40) + frac] {
                let stint = sessionTotals(start: start, end: now, events: []).focusedSec
                #expect(stint + Ledger.leadSec(c, projectID: a, startedAt: start) == whole(now) - whole(from), "\(frac) \(other) \(now)")
            }
            #expect(Ledger.leadSec(c, projectID: b, startedAt: start) == 0)
        }
    }

    @Test func wireRoundingBetweenAddedRowsIsNotATrim() throws {
        let c = try ctx()
        for (x, y) in [(0.0, 30.0), (30.0, 60.0)] {
            let r = SessionRecord(projectID: a, firstTaskID: nil, plannedMin: 0, startedAt: at(x) - 0.0009, allowData: Data("[]".utf8))
            r.device = Ledger.added; r.createdAt = at(90); r.endedAt = at(y); r.endKind = "stopped"
            c.insert(r)
        }
        #expect(try !Ledger.trimAdded(c, recorded: [], device: Ledger.mac, now: at(100)))
        #expect(try Ledger.trimAdded(c, recorded: [iv(20, 40)], device: Ledger.mac, now: at(101)))
        #expect(try !Ledger.trimAdded(c, recorded: [iv(20, 40)], device: Ledger.mac, now: at(102)))
    }

    // MARK: convergence between two devices (times pass through the wire's millisecond rounding)

    func wire(_ d: Date) -> Date { (try! SyncCoding.decoder.decode([Date].self, from: SyncCoding.encoder.encode([d])))[0] }

    /// Copies every added row of `from` into `to` the way a pull would: rounded times, newer `updatedAt` wins.
    func exchange(_ from: ModelContext, _ to: ModelContext) throws {
        for r in Ledger.records(from, device: Ledger.added, since: .distantPast) {
            let id = r.id
            let mine = try to.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })).first
            let c = mine ?? SessionRecord(projectID: r.projectID, firstTaskID: nil, plannedMin: 0, startedAt: wire(r.startedAt), allowData: Data("[]".utf8))
            if mine == nil { c.id = id; to.insert(c) } else if wire(r.updatedAt) <= c.updatedAt { continue }
            c.device = r.device; c.projectID = r.projectID; c.endKind = r.endKind
            c.createdAt = wire(r.createdAt); c.updatedAt = wire(r.updatedAt)
            c.startedAt = wire(r.startedAt); c.endedAt = r.endedAt.map(wire)
            c.focusedSec = r.focusedSec
        }
        try to.save()
    }

    func same(_ x: ModelContext, _ y: ModelContext) {
        let p = Ledger.records(x, device: Ledger.added, since: .distantPast), q = Ledger.records(y, device: Ledger.added, since: .distantPast)
        let ids: ([UUID]) -> [UUID] = { $0.sorted { $0.uuidString < $1.uuidString } }
        #expect(ids(p.map(\.id)) == ids(q.map(\.id))) // rows tied on startedAt come back in either order
        for (m, n) in zip(p.sorted { $0.id.uuidString < $1.id.uuidString }, q.sorted { $0.id.uuidString < $1.id.uuidString }) {
            #expect(abs(m.startedAt.timeIntervalSince(n.startedAt)) <= 0.001 && abs(m.endedAt!.timeIntervalSince(n.endedAt!)) <= 0.001)
            #expect(m.focusedSec == n.focusedSec && m.projectID == n.projectID && abs(m.createdAt.timeIntervalSince(n.createdAt)) <= 0.001)
            #expect(m.device == n.device && m.endKind == n.endKind && abs(m.updatedAt.timeIntervalSince(n.updatedAt)) <= 0.001)
        }
    }

    func wire(_ i: DateInterval) -> DateInterval { DateInterval(start: wire(i.start), end: wire(i.end)) }
    func seconds(_ c: ModelContext) -> Double { Ledger.addedRows(c).reduce(0) { $0 + $1.endedAt!.timeIntervalSince($1.startedAt) } }

    /// Twin derived rows for one piece (made on two devices from different parents) must not zero each other.
    @Test func twinDerivedRowsLeaveOne() throws {
        var seed: UInt64 = 7
        func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33) / Double(1 << 31) }
        for i in 0..<120 {
            let one = try ctx(), two = try ctx()
            _ = try Ledger.addTime(one, projectID: a, in: iv(0, 60), taken: [], device: Ledger.mac, now: at(90))
            try exchange(one, two)
            let x = iv(20, 30), y = DateInterval(start: at(40), end: at(45) + (i % 4 == 0 ? 0.4995 + rnd() * 0.001 : rnd()))
            _ = try Ledger.trimAdded(one, recorded: [x], device: Ledger.mac, now: at(91))
            _ = try Ledger.trimAdded(one, recorded: [x, y], device: Ledger.mac, now: at(92))
            _ = try Ledger.trimAdded(two, recorded: [x, wire(y)], device: Ledger.phone, now: at(92))
            try exchange(one, two); try exchange(two, one)
            _ = try Ledger.trimAdded(one, recorded: [x, y], device: Ledger.mac, now: at(93)); _ = try Ledger.trimAdded(two, recorded: [x, wire(y)], device: Ledger.phone, now: at(93))
            try exchange(one, two); try exchange(two, one)
            for c in [one, two] {
                #expect(abs(c === one ? seconds(one) - seconds(two) : 0) < 0.01)
                #expect(Ledger.addedRows(c).contains { abs($0.startedAt.timeIntervalSince(y.end)) < 0.002 && abs($0.endedAt!.timeIntervalSince(at(60))) < 0.002 }, "case \(i)")
            }
            #expect(try !Ledger.trimAdded(one, recorded: [x, y], device: Ledger.mac, now: at(94)) && !Ledger.trimAdded(two, recorded: [x, wire(y)], device: Ledger.phone, now: at(94)), "case \(i)")
        }
    }

    @Test func manyFractionalCutsSettle() throws {
        var seed: UInt64 = 42
        func rnd(_ n: Double) -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33) / Double(1 << 31) * n }
        func edge(_ minute: Double) -> Date { // sometimes within 0.5 ms of a half second
            at(minute) + (rnd(1) < 0.4 ? 0.5 + (rnd(1) - 0.5) * 0.001 : rnd(1))
        }
        for i in 0..<Self.fuzzCases {
            let one = try ctx(), two = try ctx()
            let row = DateInterval(start: edge(0), end: edge(60))
            let base = at(100) + rnd(1) // both devices share the same fractional clock
            func now(_ round: Double) -> Date { base + round }
            _ = try Ledger.addTime(one, projectID: a, in: row, taken: [], device: Ledger.mac, now: at(90) + rnd(1))
            try exchange(one, two)
            var cuts: [DateInterval] = []
            for _ in 0..<(1 + i % 4) {
                let s = rnd(70) - 5, e = s + 2 + rnd(15)
                cuts.append(DateInterval(start: edge(0) + (s * 60).rounded(), end: edge(0) + (e * 60).rounded()))
            }
            let expected = freeTime(in: row, occupied: cuts).reduce(0) { $0 + $1.duration }
            // each device first trims with a partial view (the Mac in two steps); the other one sees wire-rounded edges
            let seen1 = cuts.filter { _ in rnd(1) < 0.6 }, seen1b = cuts.filter { c in seen1.contains(c) || rnd(1) < 0.5 }
            let seen2 = cuts.filter { _ in rnd(1) < 0.6 }.map(wire)
            _ = try Ledger.trimAdded(one, recorded: seen1, device: Ledger.mac, now: now(0))
            _ = try Ledger.trimAdded(one, recorded: seen1b, device: Ledger.mac, now: now(0))
            _ = try Ledger.trimAdded(two, recorded: seen2, device: Ledger.phone, now: now(0))
            try exchange(one, two); try exchange(two, one)
            _ = try Ledger.trimAdded(one, recorded: cuts, device: Ledger.mac, now: now(1)); _ = try Ledger.trimAdded(two, recorded: cuts.map(wire), device: Ledger.phone, now: now(1))
            try exchange(one, two); try exchange(two, one)
            #expect(try !Ledger.trimAdded(one, recorded: cuts, device: Ledger.mac, now: now(2)) && !Ledger.trimAdded(two, recorded: cuts.map(wire), device: Ledger.phone, now: now(2)), "cut \(i)")
            same(one, two)
            #expect(abs(seconds(one) - expected) < 0.01 * Double(cuts.count + 1) + 0.01 && abs(seconds(two) - expected) < 0.01 * Double(cuts.count + 1) + 0.01, "cut \(i)")
        }
    }

    /// Two devices editing one row at the same instant never share a stamp, and repeated edits only go up.
    @Test func updatedAtNeverTiesAcrossDevices() throws {
        let c = try ctx()
        let r = try Ledger.addTime(c, projectID: a, in: iv(0, 60), taken: [], device: Ledger.mac, now: at(90))[0]
        var last = r.updatedAt
        for i in 0..<50 {
            let now = at(100 + Double(i / 5)) + Double(i % 7) * 0.00049 // repeats and sub-ms steps
            let dev = i % 2 == 0 ? Ledger.phone : Ledger.mac
            try Ledger.removeAdded(c, r, device: dev, now: now)
            let ms = (r.updatedAt.timeIntervalSince1970 * 1000)
            #expect(ms == ms.rounded() && Int64(ms) % 2 == (dev == Ledger.mac ? 0 : 1) && r.updatedAt > last && r.updatedAt >= now - 0.0005)
            last = r.updatedAt
        }
        for i in 0..<20 { // the same row, the same now, both devices
            let now = at(200) + Double(i) * 0.00031
            try Ledger.removeAdded(c, r, device: Ledger.mac, now: now); let m = r.updatedAt
            try Ledger.removeAdded(c, r, device: Ledger.phone, now: now)
            #expect(r.updatedAt != m)
            try Ledger.removeAdded(c, r, device: Ledger.phone, now: now); let p = r.updatedAt
            try Ledger.removeAdded(c, r, device: Ledger.mac, now: now)
            #expect(r.updatedAt != p)
        }
    }

    @Test(arguments: [true, false]) func aParentStretchedBackYieldsToItsDerivedRow(derivedBelow: Bool) throws {
        let c = try ctx()
        var r: SessionRecord
        var d: SessionRecord
        repeat {
            r = try Ledger.addTime(c, projectID: a, in: iv(0, 60), taken: [], device: Ledger.mac, now: at(90))[0]
            _ = try Ledger.trimAdded(c, recorded: [iv(20, 30)], device: Ledger.mac, now: at(91))
            d = Ledger.addedRows(c).first { $0.id != r.id }!
            if (d.id.uuidString < r.id.uuidString) == derivedBelow { break }
            c.delete(r); c.delete(d); try c.save()
        } while true
        r.endedAt = at(60); r.updatedAt = at(95) // a stale copy wins again
        #expect(try Ledger.trimAdded(c, recorded: [iv(20, 30)], device: Ledger.mac, now: at(100)))
        #expect(spans(c) == [[0, 20], [30, 60]])
        #expect(try !Ledger.trimAdded(c, recorded: [iv(20, 30)], device: Ledger.mac, now: at(101)))
    }

    @Test func aRemovedDerivedRowStaysRemoved() throws {
        let c = try ctx()
        let r = try Ledger.addTime(c, projectID: a, in: iv(0, 60), taken: [], device: Ledger.mac, now: at(90))[0]
        _ = try Ledger.trimAdded(c, recorded: [iv(20, 30)], device: Ledger.mac, now: at(91))
        try Ledger.removeAdded(c, Ledger.addedRows(c).first { $0.id != r.id }!, device: Ledger.mac, now: at(92))
        let later = try Ledger.addTime(c, projectID: b, in: iv(25, 70), taken: [], device: Ledger.mac, now: at(96))
        #expect(later.count == 1)
        r.endedAt = at(60); r.updatedAt = at(97)
        #expect(try Ledger.trimAdded(c, recorded: [iv(20, 30)], device: Ledger.mac, now: at(100)))
        #expect(spans(c) == [[0, 20], [30, 70]])
        #expect(try !Ledger.trimAdded(c, recorded: [iv(20, 30)], device: Ledger.mac, now: at(101)))
    }

    @Test func adjoiningAfterATrimAndRounding() throws {
        let one = try ctx(), two = try ctx()
        _ = try Ledger.addTime(one, projectID: a, in: iv(0, 60), taken: [], device: Ledger.mac, now: at(90))
        let cut = DateInterval(start: at(40) + 0.1234, end: at(50) + 0.4321)
        _ = try Ledger.trimAdded(one, recorded: [cut], device: Ledger.mac, now: at(91))
        try exchange(one, two)
        #expect(abs(Ledger.adjoining(two, projectID: a, startedAt: cut.start) - (40 * 60 + 0.1234)) < 0.01)
    }

    @Test func aCoveredRowUnderAMinuteGoesToZero() throws {
        let c = try ctx()
        let r = SessionRecord(projectID: a, firstTaskID: nil, plannedMin: 0, startedAt: at(0), allowData: Data("[]".utf8))
        r.device = Ledger.added; r.createdAt = at(90); r.endedAt = at(0) + 59.999; r.endKind = "stopped"
        c.insert(r)
        #expect(try Ledger.trimAdded(c, recorded: [iv(-1, 1)], device: Ledger.mac, now: at(100)))
        #expect(spans(c).isEmpty)
    }
}
