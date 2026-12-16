import Foundation
import Testing
import SwiftData
import Core
@testable import StintData

@MainActor @Suite struct PlanningTests {
    static var keep: [ModelContainer] = []
    let day = Calendar.current.startOfDay(for: ISO8601DateFormatter().date(from: "2026-12-16T12:00:00Z")!)
    let workday = (start: 540, end: 1020)
    func at(_ minute: Int) -> Date { Planned.date(minute, day: day) }
    func ctx() throws -> ModelContext {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(c); return c.mainContext
    }
    func task(_ c: ModelContext, _ title: String, planned: Int? = nil, minutes: Int? = nil) -> TaskItem {
        let t = TaskItem(title: title, estimateMin: minutes, now: at(0)); t.plannedAt = planned.map(at); c.insert(t); return t
    }
    func apply(_ c: ModelContext, _ changes: [PlanChange], now: Int = 480, usual: [String: Int] = [:]) throws -> Planning.Applied {
        try Planning.apply(PlanReply(say: "", changes: changes), c, day: day, now: at(now), workday: workday, usual: usual, recorded: [], device: Ledger.mac)
    }

    @Test func aNewTaskIsPlacedByItsRefAndGrouped() throws {
        let c = try ctx(), g = Project(name: "Personal"); c.insert(g)
        let a = try apply(c, [.addTask(ref: "n1", title: "Invoice December", groupID: g.id, newGroup: nil),
                              .addTask(ref: "n2", title: "Email Ana", groupID: nil, newGroup: "Acme"),
                              .place(task: "n1", start: nil, minutes: nil), .place(task: "n2", start: nil, minutes: 20)],
                          usual: ["invoice december": 50])
        let tasks = try c.fetch(FetchDescriptor<TaskItem>()), inv = try #require(tasks.first { $0.title == "Invoice December" })
        let ana = try #require(tasks.first { $0.title == "Email Ana" })
        #expect(a.created.count == 2 && inv.project?.id == g.id && ana.project?.name == "Acme")
        #expect(inv.plannedAt == at(540) && inv.estimateMin == 50) // its usual, from the day's start (before 09:00)
        #expect(ana.plannedAt == at(590) && ana.estimateMin == 20)  // back to back
        #expect(Planning.plan(c, day: day, workday: workday).blocks.count == 2)
    }

    @Test func midMorningStartsAtTheNextFiveMinutes() throws {
        let c = try ctx(), t = task(c, "Write")
        _ = try apply(c, [.place(task: t.id.uuidString, start: nil, minutes: nil)], now: 10 * 60 + 2)
        #expect(t.plannedAt == at(605) && t.estimateMin == 30)
    }

    @Test func unknownTasksAndRefsAreIgnored() throws {
        let c = try ctx()
        _ = try apply(c, [.place(task: UUID().uuidString, start: 600, minutes: 30), .place(task: "n9", start: 600, minutes: 30), .done(task: "x")])
        #expect(Planning.plan(c, day: day, workday: workday).blocks.isEmpty)
    }

    @Test func breaksHoursAndRemoveAreSaved() throws {
        let c = try ctx(), t = task(c, "Write", planned: 600, minutes: 60)
        _ = try apply(c, [.addBreak(name: "Lunch", start: 750, minutes: 45), .setDay(start: 540, end: 1080), .remove(task: t.id.uuidString)])
        let p = Planning.plan(c, day: day, workday: workday)
        #expect(p.breaks == [PlanBreak(name: "Lunch", start: 750, minutes: 45)] && p.end == 1080 && p.blocks.isEmpty && t.plannedAt == nil)
        #expect(Planning.record(c, day: day)?.endsAt == at(1080) && Planning.record(c, day: day)?.startsAt == nil) // the Setting's start stays the Setting
    }

    @Test func doneAndPastTime() throws {
        let c = try ctx(), t = task(c, "Gazebo"), u = task(c, "Write", planned: 600)
        let a = try apply(c, [.addPast(task: t.id.uuidString, from: Planned.wireNow(at(570)), to: Planned.wireNow(at(610))), .done(task: u.id.uuidString)], now: 630)
        #expect(t.doneAt == at(610) && a.edits.count == 1 && Ledger.addedRows(c).count == 1)
        #expect(u.doneAt == at(630) && u.plannedAt == at(600)) // done: off the timeline's blocks, its time stays where it was
        #expect(Planning.plan(c, day: day, workday: workday).blocks.isEmpty)
    }

    @Test func cancelRestoresTheOpeningDay() throws {
        let c = try ctx(), t = task(c, "Write", planned: 600, minutes: 60), u = task(c, "Gazebo")
        _ = try apply(c, [.addBreak(name: "Lunch", start: 720, minutes: 30)])
        try c.save()
        let opening = Planning.Opening.take(c, day: day), before = Planning.plan(c, day: day, workday: workday)
        let a1 = try apply(c, [.addTask(ref: "n1", title: "New", groupID: nil, newGroup: nil), .place(task: "n1", start: 540, minutes: nil),
                               .setLength(task: t.id.uuidString, minutes: 90), .removeBreak(name: "Lunch"), .setDay(start: 600, end: 1100)])
        let a2 = try apply(c, [.addPast(task: u.id.uuidString, from: Planned.wireNow(at(480)), to: Planned.wireNow(at(500))), .done(task: t.id.uuidString)], now: 620)
        try opening.restore(c, applied: [a1, a2], device: Ledger.mac, now: at(630))
        #expect(Planning.plan(c, day: day, workday: workday) == before)
        #expect(t.doneAt == nil && u.doneAt == nil && Ledger.addedRows(c).isEmpty)
        #expect(try c.fetch(FetchDescriptor<TaskItem>()).filter { $0.title == "New" && $0.deletedAt == nil }.isEmpty)
    }

    @Test func missedBlocksGoBackToNotPlanned() throws {
        let c = try ctx(), a = task(c, "A", planned: 540, minutes: 30), b = task(c, "B", planned: 540, minutes: 30), d = task(c, "D", planned: 600)
        #expect(Planning.clearMissed(c, running: b.id, now: at(580)))
        #expect(a.plannedAt == nil && b.plannedAt != nil && d.plannedAt != nil)
        #expect(!Planning.clearMissed(c, running: b.id, now: at(580)))
    }

    @Test func dayPlanAndPlannedAtMapBothWays() throws {
        let c = try ctx(), uid = UUID(), t = task(c, "Write", planned: 600)
        let tr = try #require(Mapping.row(t, userID: uid))
        #expect(tr.plannedAt == at(600))
        let back = try SyncCoding.decoder.decode(TaskRow.self, from: SyncCoding.encoder.encode(tr))
        #expect(back.plannedAt == at(600))
        let d = DayPlanRecord(day: "2026-12-16", now: at(0)); d.breaks = [StoredBreak(name: "Lunch", start: at(750), minutes: 45)]; c.insert(d)
        let row = Mapping.row(d, userID: uid)
        let json = try #require(JSONSerialization.jsonObject(with: SyncCoding.encoder.encode(row)) as? [String: Any])
        #expect(Set(json.keys) == ["user_id", "day", "updated_at", "starts_at", "ends_at", "breaks"])
        var newer = try SyncCoding.decoder.decode(DayPlanRow.self, from: SyncCoding.encoder.encode(row))
        newer.updatedAt = at(5); newer.breaks = []
        Mapping.apply(newer, to: d)
        #expect(d.breaks.isEmpty && !d.isDirty)
        let c2 = try ctx(), made = Mapping.insert(newer, in: c2)
        #expect(made.day == "2026-12-16" && !made.isDirty)
    }

    @Test func doneStartsTheNextAndFifteenMoreStretchesOnlyThisBlock() throws {
        let c = try ctx(), a = task(c, "A", planned: 540, minutes: 45), b = task(c, "B", planned: 585, minutes: 30)
        let gone = task(c, "Gone", planned: 600); gone.deletedAt = at(0)
        _ = Planning.answer(.more, task: a.id, c, now: at(585), workday: workday)
        #expect(a.estimateMin == 60 && b.plannedAt == at(585) && b.estimateMin == 30)
        #expect(Planning.alerts(c, running: a.id, now: at(590)).map(\.task) == [a.id]) // b began; the deleted one never nudges
        #expect(Planning.answer(.done, task: a.id, c, now: at(600), workday: workday)?.id == b.id)
        #expect(a.doneAt == at(600) && Planning.alerts(c, running: a.id, now: at(500)).map(\.task) == [b.id])
        #expect(Planning.opener(c, task: b.id, now: at(615), workday: workday) == "How much longer?")
    }
}
