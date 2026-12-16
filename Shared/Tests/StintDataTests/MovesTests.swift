import Foundation
import Testing
import SwiftData
import Core
@testable import StintData

/// Old stints and moves, recorded under a project with no task: groups are never asked.
extension Ledger {
    static func openStretch(_ ctx: ModelContext, projectID: UUID, startedAt: Date) throws -> SessionRecord {
        try openStretch(ctx, taskID: nil, projectID: projectID, startedAt: startedAt)
    }
    static func credited(_ taken: [Taken], moves: [Move]) -> [Taken] { credited(taken, moves: moves, group: { _ in nil }) }
    static func creditedProjects(_ r: SessionRecord, moves: [Move]) -> [UUID] { creditedProjects(r, moves: moves, group: { _ in nil }) }
}
extension Credit {
    static func parts(_ r: Recorded, moves: [Move]) -> [Part] { parts(r, moves: moves, group: { _ in nil }) }
    static func segments(project: UUID, start: Date, end: Date, moves: [Move]) -> [Segment] {
        segments(task: nil, project: project, start: start, end: end, moves: moves, group: { _ in nil })
    }
}

@MainActor @Suite struct LedgerMovesTests {
    static var keep: [ModelContainer] = []
    let t0 = ISO8601DateFormatter().date(from: "2026-11-30T09:00:00Z")!
    let P = UUID(), F = UUID(), Q = UUID()
    func at(_ m: Double) -> Date { t0 + m * 60 }
    func ctx() throws -> ModelContext {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(c); return c.mainContext
    }
    @discardableResult
    func stint(_ c: ModelContext, _ p: UUID, _ a: Double, _ b: Double, device: String = Ledger.mac, events: [SessionEvent] = []) throws -> SessionRecord {
        let r = SessionRecord(projectID: p, firstTaskID: nil, plannedMin: 0, startedAt: at(a), allowData: Data("[]".utf8))
        r.device = device; r.endedAt = at(b); r.endKind = "stopped"; r.eventsData = try JSONEncoder().encode(events)
        r.setTotals(sessionTotals(start: at(a), end: at(b), events: events)); c.insert(r); try c.save(); return r
    }
    func rows(_ c: ModelContext) -> [Part] { Credit.rows(Ledger.parts(c, since: at(-600))) }
    func move(_ c: ModelContext, _ row: Part, _ a: Double, _ b: Double, to p: UUID, device: String = Ledger.mac, now: Double = 600) throws -> MoveResult {
        try Ledger.whole(c) { try Ledger.move($0, shown: row, range: DateInterval(start: at(a), end: at(b)), to: p, fresh: rows(c), device: device, now: at(now)) }
    }

    @Test func summariesAreCredited() throws {
        let c = try ctx(); try stint(c, P, 0, 60)
        #expect(try move(c, rows(c)[0], 0, 60, to: F) == .moved)
        #expect(Ledger.summaries(c, since: at(-60)).map(\.projectID) == [F])
        #expect(try move(c, rows(c)[0], 20, 40, to: Q) == .moved) // from stays P (rule 2)
        #expect(try c.fetch(FetchDescriptor<TimeMove>()).allSatisfy { $0.fromProject == P })
        #expect(rows(c).map(\.projectID) == [F, Q, F] && rows(c).map(\.totals.focusedSec) == [1200, 1200, 1200])
        #expect(Ledger.breakUsedSec(c, in: DateInterval(start: at(-60), end: at(600))) == 0)
    }

    @Test func pressCases() throws { // R14 4.34, 4.35
        let c = try ctx(); try stint(c, P, 0, 60)
        let row = rows(c)[0]
        #expect(try move(c, row, 0, 60, to: P) == .nothing) // the shown project
        #expect(try move(c, row, 0, 60, to: F) == .moved)
        #expect(try move(c, row, 0, 60, to: Q) == .gone) // drawn before the first move: it isn't there as shown
        #expect(try c.fetchCount(FetchDescriptor<TimeMove>()) == 1)
    }

    @Test func theShownProjectMakesNoMoveEvenOverAFoldedPart() throws { // R14 4.35: the row shows F, its break part is still P
        let c = try ctx(); try stint(c, P, 0, 60, events: [SessionEvent(.breakStart, at: at(40))])
        #expect(try move(c, rows(c)[0], 0, 40, to: F) == .moved)
        let row = rows(c)[0]
        #expect(rows(c).count == 1 && row.projectID == F && row.end == at(60))
        #expect(try move(c, row, 0, 60, to: F) == .nothing)
        #expect(try c.fetchCount(FetchDescriptor<TimeMove>()) == 1)
    }

    @Test func stampsBeatWhatTheyFollow() { // R3: a fast clock elsewhere can't make this device's tap do nothing
        let fast = Move(fromProject: P, toProject: F, start: at(0), end: at(60), createdAt: at(10))
        let s = Ledger.stamp([fast], range: DateInterval(start: at(0), end: at(60)), device: Ledger.phone, now: at(5))
        #expect(Credit.ms(s) > Credit.ms(at(10)) && Credit.ms(s) % 2 == 1)
        let mac = Ledger.stamp([fast], range: DateInterval(start: at(0), end: at(60)), device: Ledger.mac, now: at(5))
        #expect(Credit.ms(mac) == Credit.ms(at(10)) + 2) // 1 ms after, then even
        #expect(Credit.ms(Ledger.stamp([], range: DateInterval(start: at(0), end: at(60)), device: Ledger.mac, now: at(5))) % 2 == 0)
        #expect(Ledger.stamp([fast], range: DateInterval(start: at(60), end: at(90)), device: Ledger.mac, now: at(5)) < at(10)) // elsewhere: unrelated
    }

    @Test func addedAgainStaysWhereItWasAdded() throws { // R2, B2, final review (a)
        let c = try ctx()
        let r = try Ledger.addTime(c, projectID: P, in: DateInterval(start: at(0), end: at(60)), taken: [], device: Ledger.mac, now: at(70))[0]
        #expect(try move(c, rows(c)[0], 0, 60, to: F, now: 80) == .moved)
        try Ledger.removeAdded(c, r, device: Ledger.mac, now: at(90))
        let again = try Ledger.addTime(c, projectID: P, in: DateInterval(start: at(0), end: at(60)), taken: [], device: Ledger.mac, now: at(100))
        #expect(rows(c).map(\.projectID) == [P])
        #expect(Ledger.summaries(c, since: at(-60)).map(\.projectID) == [P])
        #expect(again.map { Ledger.creditedProjects($0, moves: Ledger.moves(c)) } == [[P]]) // the Added line names P
        #expect(try c.fetch(FetchDescriptor<TimeMove>()).contains { $0.fromProject == P && $0.toProject == P })
        // Nothing laid over it: no move back.
        try Ledger.addTime(c, projectID: P, in: DateInterval(start: at(200), end: at(260)), taken: [], device: Ledger.mac, now: at(300))
        #expect(try c.fetchCount(FetchDescriptor<TimeMove>()) == 2)
    }

    @Test func addedAgainBeatsAMoveFromAFastClock() throws { // R2 with R3: the move back is stamped after the move it lies over
        let c = try ctx()
        c.insert(TimeMove(fromProject: P, toProject: F, startedAt: at(0), endedAt: at(60), createdAt: at(900))); try c.save()
        try Ledger.addTime(c, projectID: P, in: DateInterval(start: at(0), end: at(60)), taken: [], device: Ledger.phone, now: at(100))
        #expect(rows(c).map(\.projectID) == [P])
    }

    @Test func timeAddedToATaskStaysOnIt() throws { // spec 2026-12-15 §2.4: a removal and a task move laid over it before
        let c = try ctx(), T = UUID()
        c.insert(TimeMove(Move(kind: .remove, start: at(0), end: at(20), createdAt: at(50))))
        c.insert(TimeMove(Move(kind: .task, taskID: UUID(), start: at(20), end: at(30), createdAt: at(50)))); try c.save()
        let r = try Ledger.addTime(c, projectID: P, in: DateInterval(start: at(0), end: at(60)), taken: [], device: Ledger.mac, now: at(100), taskID: T)
        #expect(r.count == 1 && r[0].projectID == nil && r[0].firstTaskID == T)
        let back = try c.fetch(FetchDescriptor<TimeMove>()).filter { $0.createdAt > at(60) }
        #expect(back.count == 1 && back[0].taskID == T && back[0].kind == "task" && back[0].startedAt == at(0) && back[0].endedAt == at(30))
        #expect(Ledger.creditedProjects(r[0], moves: Ledger.moves(c)) == [T])
    }

    @Test func theWireKeepsWholeMilliseconds() throws { // review M4: a stamp 1 ms after another must reach the server 1 ms after
        var rnd = Rand(s: 4), off: [Int64] = []
        for _ in 0..<20000 {
            let m = 1_700_000_000_000 + Int64(rnd.next() % 200_000_000_000)
            let sent = try JSONDecoder().decode(String.self, from: SyncCoding.encoder.encode(Credit.date(m)))
            // As Postgres writes it back: +00:00, trailing zeros dropped.
            var text = String(sent.dropLast()) // "Z"
            while text.hasSuffix("0") && text.contains(".") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
            let back = try SyncCoding.decoder.decode(Date.self, from: JSONEncoder().encode(text + "+00:00"))
            if Credit.ms(back) != m || back != Credit.date(m) { off.append(m) }
        }
        #expect(off.isEmpty, "\(off.count) off, e.g. \(off.prefix(3))")
    }

    @Test func theMoveBackCoversOnlyWhatWasCaught() throws { // review I1
        let c = try ctx()
        c.insert(TimeMove(fromProject: P, toProject: F, startedAt: at(0), endedAt: at(20), createdAt: at(50))); try c.save()
        try Ledger.addTime(c, projectID: P, in: DateInterval(start: at(0), end: at(60)), taken: [], device: Ledger.mac, now: at(100))
        let back = try c.fetch(FetchDescriptor<TimeMove>()).filter { $0.toProject == P }
        #expect(back.map { [$0.startedAt, $0.endedAt] } == [[at(0), at(20)]])
    }

    @Test func aWiderReAddDoesNotUndoAMoveNotYetHeardOf() throws { // review I1: the phone, offline, moved its stint at T1
        let c = try ctx()
        c.insert(TimeMove(fromProject: P, toProject: F, startedAt: at(0), endedAt: at(10), createdAt: at(20))); try c.save() // an old added row, moved then removed
        try Ledger.addTime(c, projectID: P, in: DateInterval(start: at(0), end: at(60)), taken: [], device: Ledger.mac, now: at(100)) // T2
        // The phone comes online: its stint P 30-60, moved to F at T1 < T2; the merge gives its time back from the added row.
        let phone = try stint(c, P, 30, 60, device: Ledger.phone)
        c.insert(TimeMove(fromProject: P, toProject: F, startedAt: at(30), endedAt: at(60), createdAt: at(70))); try c.save()
        try Ledger.whole(c) { try Ledger.trimAdded($0, recorded: [DateInterval(start: at(30), end: at(60))], device: Ledger.mac, now: at(110)) }
        #expect(Ledger.parts(c, since: at(-60)).filter { $0.sessionID == phone.id }.map(\.projectID) == [F])
    }

    @Test func leadCountsOnlyAddedTimeCreditedToTheRunningProject() throws { // B12, user: "From 09:52"
        let c = try ctx()
        try Ledger.addTime(c, projectID: P, in: DateInterval(start: at(0), end: at(60)), taken: [], device: Ledger.mac, now: at(70))
        #expect(Ledger.chainStart(c, taskID: nil, projectID: P, startedAt: at(60)) == at(0))
        _ = try move(c, rows(c)[0], 0, 60, to: F)
        #expect(Ledger.chainStart(c, taskID: nil, projectID: P, startedAt: at(60)) == at(60) && Ledger.leadSec(c, taskID: nil, projectID: P, startedAt: at(60)) == 0)
        #expect(Ledger.chainStart(c, taskID: nil, projectID: F, startedAt: at(60)) == at(0)) // moved onto F: it leads into a stint of F
        #expect(Ledger.leadSec(c, taskID: nil, projectID: F, startedAt: at(60)) == 3600 && Ledger.adjoining(c, taskID: nil, projectID: F, startedAt: at(60)) == 3600)
    }

    @Test func aPartlyMovedAddedRowLeadsIntoNothing() throws { // B12: only rows wholly credited to the running project
        let c = try ctx()
        try Ledger.addTime(c, projectID: P, in: DateInterval(start: at(0), end: at(60)), taken: [], device: Ledger.mac, now: at(70))
        _ = try move(c, rows(c)[0], 0, 20, to: F)
        #expect(Ledger.chainStart(c, taskID: nil, projectID: P, startedAt: at(60)) == at(60))
        #expect(Ledger.chainStart(c, taskID: nil, projectID: F, startedAt: at(60)) == at(60))
    }

    @Test func movedTimeStillCountsAsRecorded() throws { // spec §8 Add time
        let c = try ctx(); try stint(c, P, 0, 60)
        _ = try move(c, rows(c)[0], 0, 60, to: F)
        let taken = Ledger.recordedOnMac(c, sure: false, now: at(120), calendar: PeriodCalendar(timeZone: .gmt)).map(\.span)
        #expect(try Ledger.addTime(c, projectID: P, in: DateInterval(start: at(0), end: at(60)), taken: taken, device: Ledger.mac, now: at(120)).isEmpty)
    }

    @Test func wordsNameTheCreditedProject() throws { // R12
        let c = try ctx(); try stint(c, P, 0, 60)
        _ = try move(c, rows(c)[0], 30, 60, to: F)
        let said = Ledger.credited([Taken(projectID: P, span: DateInterval(start: at(0), end: at(60)))], moves: Ledger.moves(c))
        #expect(said.map(\.projectID) == [P, F] && said.first?.span.start == at(0) && said.last?.span.end == at(60))
    }

    @Test func anOldStoreOpensWithMoves() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "old-\(UUID()).store")
        do {
            let old = StintSchema.models.filter { ObjectIdentifier($0) != ObjectIdentifier(TimeMove.self) }
            let c = try ModelContainer(for: Schema(old), configurations: ModelConfiguration(url: url))
            c.mainContext.insert(Project(name: "Northwind")); try c.mainContext.save()
        }
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(url: url))
        #expect(try c.mainContext.fetchCount(FetchDescriptor<Project>()) == 1)
        c.mainContext.insert(TimeMove(fromProject: P, toProject: F, startedAt: at(0), endedAt: at(1), createdAt: at(2)))
        try c.mainContext.save()
    }

    /// Seeded, so a failing case comes back.
    struct Rand {
        var s: UInt64
        mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s >> 33 }
        mutating func unit() -> Double { Double(next() % 1_000_000) / 1_000_000 }
        mutating func upTo(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    }

    @Test func theMergeNeverSeesMoves() throws { // spec §8 Merge
        // Overlapping Mac and phone stints (as MergeFuzzTests' devices leave them, here drawn straight), settled in two stores alike
        // but for 0-5 random moves in one: every row must come out the same.
        let cal = PeriodCalendar(timeZone: .gmt), now = at(14 * 60), projects = [P, F, Q]
        var rnd = Rand(s: 20261203), cut = 0
        for i in 0..<200 {
            struct Row { var id: UUID, device: String, project: UUID, start: Double, end: Double?, events: [SessionEvent] }
            var drawn: [Row] = []
            for _ in 0..<(2 + rnd.upTo(6)) {
                let a = Double(rnd.upTo(600 * 60)) / 60, b = a + 5 + Double(rnd.upTo(175 * 60)) / 60
                var ev: [SessionEvent] = []
                if rnd.upTo(10) < 4 { let x = a + (b - a) * rnd.unit(); ev = [SessionEvent(.breakStart, at: at(x)), SessionEvent(.breakEnd, at: at(x + (b - x) * rnd.unit()))] }
                drawn.append(Row(id: UUID(), device: rnd.upTo(2) == 0 ? Ledger.mac : Ledger.phone, project: projects[rnd.upTo(3)], start: a, end: b, events: ev))
            }
            if rnd.upTo(4) == 0, let k = drawn.lastIndex(where: { $0.device == Ledger.phone }) { drawn[k].end = nil } // the phone's still runs
            let moves = (0..<rnd.upTo(6)).map { _ in
                let a = Double(rnd.upTo(780 * 60)) / 60
                return TimeMove(fromProject: projects[rnd.upTo(3)], toProject: projects[rnd.upTo(3)], startedAt: at(a), endedAt: at(a + Double(rnd.upTo(240 * 60)) / 60),
                                createdAt: at(Double(rnd.upTo(840))))
            }
            func settled(_ withMoves: Bool, settle: Bool = true) throws -> [String] {
                let c = try ctx()
                for d in drawn {
                    let r = SessionRecord(projectID: d.project, firstTaskID: nil, plannedMin: 0, startedAt: at(d.start), allowData: Data("[]".utf8))
                    r.id = d.id; r.device = d.device; r.endedAt = d.end.map(at); r.endKind = d.end == nil ? nil : "stopped"
                    r.eventsData = try JSONEncoder().encode(d.events); r.updatedAt = at(d.end ?? d.start)
                    if let e = d.end { r.setTotals(sessionTotals(start: at(d.start), end: at(e), events: d.events)) }
                    c.insert(r)
                }
                if withMoves { moves.forEach { c.insert(TimeMove($0.move)) } }
                try c.save()
                if settle {
                let phones = Ledger.records(c, device: Ledger.phone, since: .distantPast).map { $0.stint(asOf: now, cal) }
                try Ledger.settleClosed(c, device: Ledger.mac, others: phones, now: now, calendar: cal) { _ in true }
                try PhoneLedger.settle(c, mac: Ledger.records(c, device: Ledger.mac, since: .distantPast).map { $0.stint(asOf: now, cal) }, now: now, calendar: cal)
                }
                return try c.fetch(FetchDescriptor<SessionRecord>()).map {
                    "\($0.id) \($0.device) \($0.projectID) \($0.startedAt.timeIntervalSince1970) \($0.endedAt?.timeIntervalSince1970 ?? -1) \($0.totals) \($0.events)"
                }.sorted()
            }
            let plain = try settled(false), moved = try settled(true)
            if try plain != settled(false, settle: false) { cut += 1 }
            #expect(plain == moved, "case \(i)")
            Self.keep.removeLast(3)
        }
        #expect(cut > 20) // the merge did cut, so there was something for moves to change
    }
    @Test func aRangeThatSnapsToNothingMakesNoMove() throws { // review M1: 2 ms at the stint's start is the start itself
        let c = try ctx(); try stint(c, P, 0, 60)
        let row = rows(c)[0]
        let r = try Ledger.whole(c) { try Ledger.move($0, shown: row, range: DateInterval(start: at(0), end: at(0) + 0.002), to: F, fresh: rows(c), device: Ledger.mac, now: at(600)) }
        #expect(r == .nothing)
        #expect(try c.fetchCount(FetchDescriptor<TimeMove>()) == 0)
    }

    @Test func aMoveStartingBeforeSinceStillCounts() throws { // review M2: a move from last week over a stint of this week
        let c = try ctx(); try stint(c, P, 0, 60)
        c.insert(TimeMove(fromProject: P, toProject: F, startedAt: at(-30), endedAt: at(60), createdAt: at(600))); try c.save()
        #expect(Ledger.parts(c, since: at(-5)).map(\.projectID) == [F])
    }

    @Test func aRowCutShortSinceItWasShownIsGone() throws { // review M3, R14 4.34: only its end changed
        let c = try ctx(); let s = try stint(c, P, 0, 60)
        let row = rows(c)[0]
        s.endedAt = at(40); s.setTotals(sessionTotals(start: at(0), end: at(40), events: [])); try c.save()
        #expect(try move(c, row, 0, 60, to: F) == .gone)
        #expect(try c.fetchCount(FetchDescriptor<TimeMove>()) == 0)
    }
    @Test func theShownProjectMovesTheHiddenPartBack() throws { // review M1: shown whole on P (events unknown), a part is F
        let c = try ctx(); let s = try stint(c, P, 0, 60)
        c.insert(TimeMove(fromProject: P, toProject: F, startedAt: at(20), endedAt: at(40), createdAt: at(600))); try c.save()
        let shown = Credit.parts(Recorded(id: s.id, projectID: P, start: at(0), end: at(60), events: nil, totals: s.totals), moves: Ledger.moves(c))
        #expect(shown.map(\.projectID) == [P] && shown.map(\.exact) == [false])
        let r = try Ledger.whole(c) { try Ledger.move($0, shown: shown[0], range: DateInterval(start: at(0), end: at(60)), to: P, fresh: shown, device: Ledger.mac, now: at(700)) }
        #expect(r == .moved)
        #expect(rows(c).map(\.projectID) == [P])
    }
}
