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

    func row(_ c: ModelContext, _ device: String, _ from: Double, _ to: Double?, seen: Double? = nil, _ events: [SessionEvent] = []) throws {
        let r = SessionRecord(projectID: device == Ledger.mac ? b : a, firstTaskID: nil, plannedMin: 0, startedAt: at(from), allowData: Data("[]".utf8))
        r.device = device; r.endedAt = to.map(at); r.eventsData = try JSONEncoder().encode(events)
        r.updatedAt = at(seen ?? to ?? from)
        c.insert(r); try c.save()
    }
    func minutes(_ taken: [Taken], _ project: UUID) -> [[Double]] {
        taken.filter { $0.projectID == project }.map { [$0.span.start, $0.span.end].map { $0.timeIntervalSince(t0) / 60 } }
    }

    /// The phone's stints as the Mac counts them (900 is midnight): to trim, and to say what is free.
    @Test func whatThePhoneRecordedOnTheMac() throws {
        func check(_ sure: [[Double]], _ free: [[Double]], now: Double = 800, _ line: Int = #line, _ make: (ModelContext) throws -> Void) throws {
            let c = try ctx(); try make(c)
            #expect(minutes(Ledger.recordedOnMac(c, sure: true, now: at(now), calendar: cal), a) == sure, "line \(line), sure")
            #expect(minutes(Ledger.recordedOnMac(c, sure: false, now: at(now), calendar: cal), a) == free, "line \(line), free")
        }
        // Runs: it may have been stopped since it was last heard of.
        try check([[0, 30]], [[0, 800]]) { try row($0, "ios", 0, nil, [SessionEvent(.breakStart, at: at(30))]) }
        // Ended here, at what took over or at midnight, not by the phone.
        try check([[60, 70]], [[0, 60], [60, 70]]) { try row($0, "ios", 0, 60, seen: 0); try row($0, "ios", 60, 70, seen: 70) }
        try check([], [[0, 900]], now: 1000) { try row($0, "ios", 0, 900, seen: 0) }
        // Ended by the phone, while this Mac's own stint still runs: the phone waits, and cuts it when that ends.
        try check([[0, 30]], [[0, 60]]) { try row($0, "ios", 0, 60); try row($0, "mac", 30, nil) }
        // Around a stint of this Mac's: the rest comes as a row of its own.
        try check([[0, 30]], [[0, 30], [40, 60]]) { try row($0, "ios", 0, 60); try row($0, "mac", 30, 40) }
        // After a Stop pressed here, or a start in the same second: the rest goes.
        try check([[0, 30]], [[0, 30]]) { try row($0, "ios", 0, 60); try row($0, "mac", 30, 30) }
        try check([], [[10, 60]]) { try row($0, "ios", 0, 60); try row($0, "mac", 0, 10) }
        // Ended at midnight, by the phone: nothing after this Mac's stint is kept.
        try check([[0, 30]], [[0, 30]], now: 1000) { try row($0, "ios", 0, 900, seen: 901); try row($0, "mac", 30, 40) }
        // Split off at midnight: this Mac's stint is newer than where it was begun, so it goes as well.
        try check([[0, 30]], [[0, 30]], now: 2400) {
            try row($0, "ios", 0, 900, seen: 901); try row($0, "ios", 900, 2340, seen: 2341); try row($0, "mac", 30, 40)
        }
    }

    /// The Mac's stints as the phone counts them.
    @Test func whatTheMacRecordedOnThePhone() throws {
        func check(_ sure: [[Double]], _ free: [[Double]], mac: [(Double, Double?)], seen: Double = 0, now: Double = 800, _ line: Int = #line, own: (Double, Double?)...) throws {
            let c = try ctx(); var feed = SessionFeed()
            for (x, y) in own { try row(c, "ios", x, y) }
            for (x, y) in mac {
                if let y { feed.rows.append(SessionTotalsRow(sessionID: UUID(), projectID: b, startedAt: at(x), endedAt: at(y), focusedSec: 0, breakSec: 0)) }
                else { feed.running = RunningSession(id: UUID(), projectID: b, firstTaskID: nil, startedAt: at(x), lastSeen: at(seen), events: []) }
            }
            #expect(minutes(Ledger.recordedOnPhone(c, feed: feed, mine: [], sure: true, now: at(now), calendar: cal), b) == sure, "line \(line), sure")
            #expect(minutes(Ledger.recordedOnPhone(c, feed: feed, mine: [], sure: false, now: at(now), calendar: cal), b) == free, "line \(line), free")
        }
        try check([[0, 799]], [[0, 800]], mac: [(0, nil)], seen: 799) // runs: it may have been stopped since it was last heard of
        try check([[0, 600]], [[0, 800]], mac: [(0, nil)], seen: 600) // gone quiet: when it wakes, it covers the sleep too
        // Gone quiet, then ended here, by a stint or a Stop: up to that, which is where the merge ends it.
        try check([[0, 600]], [[0, 700]], mac: [(0, nil)], seen: 600, own: (700, nil))
        try check([[0, 600]], [[0, 700]], mac: [(0, nil)], seen: 600, own: (700, 700))
        try check([[0, 29]], [[0, 30]], mac: [(0, nil)], seen: 29, own: (30, nil)) // taken over here
        // Ended by hand, while a stint of the phone's still runs over it: the Mac cuts it when that ends.
        try check([[0, 30]], [[0, 60]], mac: [(0, 60)], own: (30, nil))
        // Around a stint of the phone's: the rest comes as a row of its own.
        try check([[0, 30]], [[0, 30], [40, 60]], mac: [(0, 60)], own: (30, 40))
        // Closed by midnight: whether the Mac was used enough to keep the rest can't be told from here.
        try check([[0, 30]], [[0, 30]], mac: [(0, 900)], now: 1000, own: (30, 40))
        // Split off at midnight: the phone's stint is newer than where it was begun.
        try check([[0, 30]], [[0, 30]], mac: [(0, 900), (900, 2340)], now: 2400, own: (30, 40))
        try check([[0, 30]], [[0, 30]], mac: [(0, 900), (900, nil)], seen: 1190, now: 1191, own: (30, 40))
    }

    /// Only a quiet Mac stint that nothing here has ended says when it was last seen: no time after that can be added.
    @Test func aQuietMacSaysWhenItWasLastSeen() throws {
        func seen(_ seen: Double, now: Double = 800, own: (Double, Double?)? = nil, sure: Bool = false) throws -> [Double?] {
            let c = try ctx(); var feed = SessionFeed()
            if let own { try row(c, "ios", own.0, own.1) }
            feed.running = RunningSession(id: UUID(), projectID: b, firstTaskID: nil, startedAt: at(0), lastSeen: at(seen), events: [])
            return Ledger.recordedOnPhone(c, feed: feed, mine: [], sure: sure, now: at(now), calendar: cal).filter { $0.projectID == b }
                .map { $0.seen.map { $0.timeIntervalSince(t0) / 60 } }
        }
        #expect(try seen(600) == [600])
        #expect(try seen(799) == [nil]) // heard of 1 minute ago
        #expect(try seen(600, own: (700, nil)) == [nil] && seen(600, own: (700, 700)) == [nil]) // superseded
        #expect(try seen(600, sure: true) == [nil]) // to trim, it ends there anyway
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
        #expect(abs(Ledger.adjoining(c, taskID: nil, projectID: a, startedAt: at(42) + 0.001) - 2520) < 0.01)
        #expect(Ledger.adjoining(c, taskID: nil, projectID: b, startedAt: at(42)) == 0)
        #expect(Ledger.adjoining(c, taskID: nil, projectID: a, startedAt: at(43)) == 0)
    }

    /// The merge must not see added rows: not inside a running stint, not zero-length, not ending at midnight.
    @Test func invisibleToTheMerge() throws {
        let c = try ctx()
        _ = try PhoneLedger.act(c, .switchTo(taskID: a), now: at(0), calendar: cal)
        for (x, y) in [(-30.0, -10.0), (10.0, 20.0), (30.0, 30.0), (60.0, 15 * 60.0)] {
            let r = SessionRecord(projectID: b, firstTaskID: nil, plannedMin: 0, startedAt: at(x), allowData: Data("[]".utf8))
            r.device = Ledger.added; r.endedAt = at(y); r.endKind = "stopped"
            c.insert(r)
        }
        try c.save()
        #expect(try !PhoneLedger.settle(c, mac: [], now: at(90), calendar: cal))
        #expect(PhoneLedger.open(c)?.startedAt == at(0))
        // Stints over them: were they either device's, these would cut them or (as the other's) cut the running one.
        let macs = [iv(-20, -15), iv(-40, -35)].map { Stint(id: UUID(), startedAt: $0.start, endedAt: $0.end) }
        let added = Ledger.records(c, device: Ledger.added, since: .distantPast), were = added.map(\.endedAt)
        #expect(try !PhoneLedger.settle(c, mac: macs, now: at(90), calendar: cal))
        for d in [Ledger.mac, Ledger.phone] {
            let others = Ledger.records(c, device: d == Ledger.mac ? Ledger.phone : Ledger.mac, since: .distantPast).map { $0.stint(asOf: at(90), cal) }
            #expect(try !Ledger.settleClosed(c, device: d, others: others + macs + [Stint(id: UUID(), startedAt: at(15), endedAt: at(16))], now: at(90), calendar: cal) { _ in true })
        }
        #expect(PhoneLedger.open(c)?.startedAt == at(0) && added.map(\.endedAt) == were)
        #expect(Ledger.recordedOnMac(c, sure: false, now: at(90), calendar: cal).map(\.span) == [iv(0, 90)])
        #expect(Ledger.recordedOnPhone(c, feed: SessionFeed(), mine: [], sure: false, now: at(90), calendar: cal).map(\.span) == [iv(0, 90)])
    }

    @Test func adjoiningRecoversAFractionalStart() throws {
        let c = try ctx()
        let s = at(10) + 0.4567
        _ = try Ledger.addTime(c, projectID: a, in: DateInterval(start: s, end: at(30)), taken: [], device: Ledger.mac, now: at(90))
        let running = at(30) + 0.001
        #expect(abs(running.addingTimeInterval(-Ledger.adjoining(c, taskID: nil, projectID: a, startedAt: running)).timeIntervalSince(s)) < 0.01)
    }

    /// Stint plus lead is the true span from where the added time begins, by Core's whole-second rule, whatever the fractions.
    @Test(arguments: [0.4, 0.6, 0.999, 0.0, 0.001]) func leadAndStintAddUpToTheWholeSpan(frac: Double) throws {
        func whole(_ d: Date) -> Int { Int(floor(d.timeIntervalSince1970)) }
        for other in [0.4, 0.6, 0.999, 0.0, 0.001] {
            let c = try ctx()
            let from = at(10) + frac, mid = at(20) + other, start = at(30) + other.squareRoot() // two rows, then the stint
            _ = try Ledger.addTime(c, projectID: a, in: DateInterval(start: from, end: mid), taken: [], device: Ledger.mac, now: at(90))
            _ = try Ledger.addTime(c, projectID: a, in: DateInterval(start: mid, end: start), taken: [], device: Ledger.mac, now: at(91))
            #expect(Ledger.chainStart(c, taskID: nil, projectID: a, startedAt: start) == from)
            for now in [start + 100, start + 100.5, at(40) + frac] {
                let stint = sessionTotals(start: start, end: now, events: []).focusedSec
                #expect(stint + Ledger.leadSec(c, taskID: nil, projectID: a, startedAt: start) == whole(now) - whole(from), "\(frac) \(other) \(now)")
            }
            #expect(Ledger.leadSec(c, taskID: nil, projectID: b, startedAt: start) == 0)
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

    /// Copies every added row of `from` into `to` the way a push and a pull do: through Mapping and the wire's JSON, newer `updatedAt` wins.
    func exchange(_ from: ModelContext, _ to: ModelContext) throws {
        for m in Ledger.records(from, device: Ledger.added, since: .distantPast) {
            let r = try SyncCoding.decoder.decode(SessionRow.self, from: SyncCoding.encoder.encode(Mapping.row(m, userID: a))), id = r.id
            let mine = try to.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })).first
            if let mine, mine.updatedAt >= r.updatedAt { continue } // as SyncEngine.pull
            let c = mine ?? SessionRecord(projectID: r.projectID, firstTaskID: nil, plannedMin: 0, startedAt: r.startedAt, allowData: Data("[]".utf8))
            if mine == nil { to.insert(c) }
            Mapping.mirror(r, events: [], into: c)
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

    /// A person's edit beats a trim, however much later the trim is made: one made from a copy that hasn't heard of the removal
    /// doesn't bring the row back. A piece it splits off does appear: it is a row nobody has removed (see the next test).
    @Test(arguments: [(60.0, 240.0), (60, 90)], [true, false]) func aRemovalBeatsALaterTrim(stint: (Double, Double), trimmedByMac: Bool) throws {
        let one = try ctx(), two = try ctx(), dev = trimmedByMac ? [Ledger.mac, Ledger.phone] : [Ledger.phone, Ledger.mac]
        let r = try Ledger.addTime(one, projectID: a, in: iv(0, 180), taken: [], device: dev[0], now: at(190))[0]
        try exchange(one, two)
        let copy = try #require(Ledger.addedRows(two).first)
        try Ledger.removeAdded(two, copy, device: dev[1], now: at(300))
        #expect(try Ledger.trimAdded(one, recorded: [iv(stint.0, stint.1)], device: dev[0], now: at(305))) // later, not having heard
        let piece = Ledger.addedRows(one).first { $0.id != r.id }
        #expect((piece != nil) == (stint.1 < 180))
        try exchange(one, two); try exchange(two, one)
        for (c, d) in [(one, dev[0]), (two, dev[1])] {
            #expect(try !Ledger.trimAdded(c, recorded: [iv(stint.0, stint.1)], device: d, now: at(306)))
            #expect(spans(c) == (piece == nil ? [] : [[90, 180]]))
        }
        same(one, two)
        // Removing the piece as well is final, whatever either device trims afterwards.
        if let p = Ledger.addedRows(two).first { try Ledger.removeAdded(two, p, device: dev[1], now: at(310)) }
        try Ledger.trimAdded(one, recorded: [iv(stint.0, stint.1), iv(100, 110)], device: dev[0], now: at(315))
        try exchange(one, two); try exchange(two, one)
        #expect(Ledger.addedRows(one).allSatisfy { $0.startedAt > at(109) } && Ledger.addedRows(two).count == Ledger.addedRows(one).count)
        same(one, two)
    }

    /// Trimmed into two first, and removed on a device that still had it whole: what it knew is gone, the piece it didn't know stays.
    @Test(arguments: [true, false]) func aRemovalAfterATrimLeavesTheDerivedPiece(trimmedByMac: Bool) throws {
        let one = try ctx(), two = try ctx(), dev = trimmedByMac ? [Ledger.mac, Ledger.phone] : [Ledger.phone, Ledger.mac]
        let r = try Ledger.addTime(one, projectID: a, in: iv(0, 180), taken: [], device: dev[0], now: at(190))[0]
        try exchange(one, two)
        #expect(try Ledger.trimAdded(one, recorded: [iv(60, 90)], device: dev[0], now: at(300)))
        try Ledger.removeAdded(two, try #require(Ledger.addedRows(two).first), device: dev[1], now: at(305))
        try exchange(one, two); try exchange(two, one)
        for (c, d) in [(one, dev[0]), (two, dev[1])] {
            #expect(try !Ledger.trimAdded(c, recorded: [iv(60, 90)], device: d, now: at(306)))
            #expect(spans(c) == [[90, 180]] && !Ledger.addedRows(c).contains { $0.id == r.id })
        }
        same(one, two)
    }

    /// A removal beats trims made without having heard of it, whatever the two clocks say: made before them or after,
    /// on either device, with the remover's clock a minute behind or ahead. A second above the row, not the one or two ms of a trim.
    @Test(arguments: [Ledger.mac, Ledger.phone], [-60.0, 60]) func aRemovalBeatsTrimsWhateverTheClocksSay(remover: String, skew: Double) throws {
        let trimmer = remover == Ledger.mac ? Ledger.phone : Ledger.mac
        func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }
        for removalFirst in [true, false] {
            let one = try ctx(), two = try ctx()
            let r = try Ledger.addTime(one, projectID: a, in: iv(0, 60), taken: [], device: trimmer, now: at(90))[0]
            try exchange(one, two)
            let copy = try #require(Ledger.addedRows(two).first), was = ms(r.updatedAt)
            func remove() throws {
                let now = at(90) + 5 + skew + 0.0004
                try Ledger.removeAdded(two, copy, device: remover, now: now)
                #expect(ms(copy.updatedAt) >= max(was + 1000, ms(now)) && abs(ms(copy.updatedAt)) % 2 == (remover == Ledger.mac ? 0 : 1), "removal first \(removalFirst)")
            }
            if removalFirst { try remove() }
            for x in [50.0, 40, 30] { #expect(try Ledger.trimAdded(one, recorded: [iv(x, 90)], device: trimmer, now: at(91))) } // not having heard
            if !removalFirst { try remove() }
            if removalFirst { try exchange(one, two); try exchange(two, one) } else { try exchange(two, one); try exchange(one, two) }
            #expect(spans(one).isEmpty && spans(two).isEmpty, "removal first \(removalFirst)")
            same(one, two)
        }
    }

    /// An automatic trim, and what it splits off, is stamped just after the row's own stamp: by parity 1 or 2 ms, never `now`.
    @Test(arguments: [Ledger.mac, Ledger.phone]) func aTrimIsStampedJustAfterTheRow(device: String) throws {
        let c = try ctx()
        func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }
        for maker in [Ledger.mac, Ledger.phone] {
            let r = try Ledger.addTime(c, projectID: a, in: iv(maker == Ledger.mac ? 0 : 200, maker == Ledger.mac ? 180 : 380), taken: [], device: maker, now: at(400))[0]
            let was = ms(r.updatedAt)
            #expect(try Ledger.trimAdded(c, recorded: [DateInterval(start: r.startedAt + 3600, duration: 1800)], device: device, now: at(1000)))
            let piece = try #require(Ledger.addedRows(c).first { abs($0.startedAt.timeIntervalSince(r.startedAt + 5400)) < 1 })
            #expect(ms(r.updatedAt) - was == (device == maker ? 2 : 1) && piece.updatedAt == r.updatedAt)
            #expect(ms(r.updatedAt) % 2 == (device == Ledger.mac ? 0 : 1))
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
        #expect(abs(Ledger.adjoining(two, taskID: nil, projectID: a, startedAt: cut.start) - (40 * 60 + 0.1234)) < 0.01)
    }

    @Test func aCoveredRowUnderAMinuteGoesToZero() throws {
        let c = try ctx()
        let r = SessionRecord(projectID: a, firstTaskID: nil, plannedMin: 0, startedAt: at(0), allowData: Data("[]".utf8))
        r.device = Ledger.added; r.createdAt = at(90); r.endedAt = at(0) + 59.999; r.endKind = "stopped"
        c.insert(r)
        #expect(try Ledger.trimAdded(c, recorded: [iv(-1, 1)], device: Ledger.mac, now: at(100)))
        #expect(spans(c).isEmpty)
    }

    @Test func addedRowsNameTheirTaskAndPiecesKeepIt() throws {
        let c = try ctx(), task = UUID()
        let rows = try Ledger.addTime(c, projectID: a, in: iv(10, 50), taken: [iv(20, 30)], device: Ledger.phone, now: at(60), taskID: task)
        #expect(rows.count == 2 && rows.allSatisfy { $0.firstTaskID == task })
        #expect(try Ledger.trimAdded(c, recorded: [iv(35, 40)], device: Ledger.phone, now: at(70)))
        #expect(spans(c).count == 3 && Ledger.addedRows(c).allSatisfy { $0.firstTaskID == task })
        _ = try Ledger.addTime(c, projectID: a, in: iv(60, 70), taken: [], device: Ledger.phone, now: at(80))
        #expect(Ledger.addedRows(c).filter { $0.firstTaskID == nil }.count == 1)
    }
}
