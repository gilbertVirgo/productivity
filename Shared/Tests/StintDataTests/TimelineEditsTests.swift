import Foundation
import Testing
import SwiftData
import Core
@testable import StintData

@MainActor @Suite struct TimelineEditsTests {
    static var keep: [ModelContainer] = []
    let t0 = ISO8601DateFormatter().date(from: "2026-12-15T09:00:00Z")!
    func at(_ m: Double) -> Date { t0 + m * 60 }
    func iv(_ a: Double, _ b: Double) -> DateInterval { DateInterval(start: at(a), end: at(b)) }
    func ctx() throws -> ModelContext {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(c); return c.mainContext
    }
    func task(_ c: ModelContext, _ title: String) -> TaskItem { let t = TaskItem(title: title, now: t0); c.insert(t); return t }
    @discardableResult
    func stint(_ c: ModelContext, _ t: TaskItem?, _ a: Double, _ b: Double, project: UUID? = nil, events: [SessionEvent] = []) throws -> SessionRecord {
        let r = SessionRecord(projectID: project, firstTaskID: t?.id, plannedMin: 0, startedAt: at(a), allowData: Data("[]".utf8))
        r.endedAt = at(b); r.endKind = "stopped"; r.eventsData = try JSONEncoder().encode(events)
        r.setTotals(sessionTotals(start: at(a), end: at(b), events: events)); c.insert(r); try c.save(); return r
    }
    /// Focused seconds per task (nil: no task), as credited.
    func credited(_ c: ModelContext) -> [String: Int] {
        Dictionary(Ledger.parts(c, since: at(-600)).map { ($0.taskID.flatMap { Ledger.task(c, $0)?.title } ?? "-", $0.totals.focusedSec) }, uniquingKeysWith: +)
    }
    func recorded(_ c: ModelContext) -> [DateInterval] {
        ((try? c.fetch(FetchDescriptor<SessionRecord>())) ?? []).filter { $0.device != Ledger.added }.map { DateInterval(start: $0.startedAt, end: $0.endedAt!) }
    }
    func edit(_ c: ModelContext, now: Double = 600, _ f: (ModelContext) throws -> TimelineEdit) throws -> TimelineEdit { try Ledger.whole(c, f) }
    func undo(_ c: ModelContext, _ e: TimelineEdit, now: Double = 700) throws { try Ledger.whole(c) { try Ledger.undo($0, e, device: Ledger.mac, now: at(now)) } }

    @Test func stretchingIntoANeighbourTakesItsTime() throws {
        let c = try ctx(), a = task(c, "Planning"), b = task(c, "Inbox")
        try stint(c, a, 0, 10); try stint(c, b, 10, 20)
        let before = credited(c)
        let e = try edit(c) { try Ledger.resize($0, from: iv(0, 10), to: iv(0, 15), taskID: a.id, recorded: recorded(c), device: Ledger.mac, now: at(600)) }
        #expect(credited(c) == ["Planning": 900, "Inbox": 300])
        try undo(c, e)
        #expect(credited(c) == before)
    }

    @Test func coveringIdleCountsItFocusedAndEmptyTimeIsAdded() throws { // the morning of 2026-12-15
        let c = try ctx(), a = task(c, "Planning"), u = task(c, "")
        try stint(c, a, 0, 10)
        try stint(c, u, 20, 87, events: [SessionEvent(.idleStart, at: at(20)), SessionEvent(.idleEnd, at: at(87))])
        let before = credited(c)
        #expect(before == ["Planning": 600, "": 0])
        let e = try edit(c) { try Ledger.resize($0, from: iv(0, 10), to: iv(0, 87), taskID: a.id, recorded: recorded(c), device: Ledger.mac, now: at(600)) }
        #expect(credited(c)["Planning"] == 87 * 60)
        #expect(e.added.count == 1) // 10 to 20 was empty
        try undo(c, e)
        #expect(credited(c) == before)
        #expect(Ledger.addedRows(c).isEmpty)
    }

    @Test func shrinkAndDeleteRemove() throws {
        let c = try ctx(), a = task(c, "Planning")
        try stint(c, a, 0, 60)
        let shrink = try edit(c) { try Ledger.resize($0, from: iv(0, 60), to: iv(10, 50), taskID: a.id, recorded: recorded(c), device: Ledger.mac, now: at(600)) }
        #expect(credited(c) == ["Planning": 2400])
        let delete = try edit(c) { try Ledger.remove($0, [iv(10, 50)], device: Ledger.mac, now: at(601)) }
        #expect(credited(c).isEmpty)
        try undo(c, delete)
        #expect(credited(c) == ["Planning": 2400])
        try undo(c, shrink, now: 701)
        #expect(credited(c) == ["Planning": 3600])
    }

    @Test func countItCountsIdle() throws {
        let c = try ctx(), a = task(c, "Write")
        try stint(c, a, 0, 60, events: [SessionEvent(.idleStart, at: at(20)), SessionEvent(.idleEnd, at: at(40))])
        let e = try edit(c) { try Ledger.countIt($0, iv(20, 40), device: Ledger.mac, now: at(600)) }
        #expect(credited(c) == ["Write": 3600])
        try undo(c, e)
        #expect(credited(c) == ["Write": 2400])
    }

    @Test func aBlockOnEmptyTimeIsAddedTimeForANewTask() throws {
        let c = try ctx()
        let a = task(c, "Inbox"); try stint(c, a, 20, 40)
        #expect(try Ledger.whole(c) { try Ledger.addBlock($0, iv(20, 40), recorded: recorded(c), shown: recorded(c), device: Ledger.phone, now: at(600)) } == nil)
        let made = try #require(try Ledger.whole(c) { try Ledger.addBlock($0, iv(0, 30), recorded: recorded(c), shown: recorded(c), device: Ledger.phone, now: at(600)) })
        let t = try #require(Ledger.task(c, made.task))
        #expect(t.title == "" && t.doneAt == at(30) && credited(c) == ["": 1200, "Inbox": 1200]) // recorded time stays the stint's
        try Ledger.whole(c) { try Ledger.undo($0, made.edit, device: Ledger.phone, now: at(601)) }
        #expect(credited(c) == ["Inbox": 1200] && Ledger.task(c, made.task)?.deletedAt != nil)
    }

    /// Pressed on time a deleted stint left looking empty: it's taken. On none that looks empty: no Untitled task is left behind.
    @Test func aBlockOnDeletedTimeTakesItAndLeavesNoEmptyTask() throws {
        let c = try ctx(), a = task(c, "Mouse perimeter"); try stint(c, a, 0, 60)
        #expect(try Ledger.whole(c) { try Ledger.addBlock($0, iv(0, 30), recorded: recorded(c), shown: [iv(0, 60)], device: Ledger.phone, now: at(600)) } == nil)
        #expect(try c.fetch(FetchDescriptor<TaskItem>()).count == 1)
        _ = try edit(c) { try Ledger.remove($0, [iv(0, 60)], device: Ledger.mac, now: at(600)) }
        #expect(credited(c).isEmpty)
        let made = try #require(try Ledger.whole(c) { try Ledger.addBlock($0, iv(0, 30), recorded: recorded(c), shown: [], device: Ledger.phone, now: at(601)) })
        #expect(credited(c) == ["": 1800] && Ledger.task(c, made.task)?.doneAt == at(30))
        try Ledger.whole(c) { try Ledger.undo($0, made.edit, device: Ledger.phone, now: at(602)) }
        #expect(credited(c).isEmpty)
    }

    @Test func aBarWithNoTaskGetsOne() throws {
        let c = try ctx(), P = UUID()
        let p = Project(name: "CHL"); p.id = P; c.insert(p)
        try stint(c, nil, 0, 30, project: P)
        let bar = try #require(Credit.rows(Ledger.parts(c, since: at(-60))).first)
        let made = try Ledger.whole(c) { own in // named in the same context, saved whole
            let m = try Ledger.taskFor(own, bar: bar, device: Ledger.mac, now: at(600)); Board.retitle(m.task, "Invoice", now: at(600)); try own.save(); return m
        }
        let rows = Credit.rows(Ledger.parts(c, since: at(-60)))
        #expect(rows.count == 1 && rows[0].taskID == made.task.id && rows[0].projectID == P && Ledger.task(c, rows[0].taskID)?.title == "Invoice")
        let again = try Ledger.whole(c) { try Ledger.taskFor($0, bar: rows[0], device: Ledger.mac, now: at(601)) }
        #expect(again.task.id == rows[0].taskID && again.edit.isEmpty)
    }
}
