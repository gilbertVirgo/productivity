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
        let a = try apply(c, [.addPast(task: t.id.uuidString, from: Planned.wireNow(at(570)), to: Planned.wireNow(at(610))), .done(task: u.id.uuidString),
                              .addTask(ref: "n1", title: "Bins", groupID: nil, newGroup: nil), .addPast(task: "n1", from: Planned.wireNow(at(500)), to: Planned.wireNow(at(510)))], now: 630)
        // An old task keeps going; one new in this reply was done then.
        let bins = try #require(try c.fetch(FetchDescriptor<TaskItem>()).first { $0.title == "Bins" })
        #expect(t.doneAt == nil && bins.doneAt == at(510) && a.edits.count == 2 && Ledger.addedRows(c).count == 2)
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

    /// 11:30 to 13:34 recorded for Mouse perimeter, then deleted from the timeline.
    func stint(_ c: ModelContext, _ t: TaskItem, _ from: Int, _ to: Int) throws -> DateInterval {
        let r = SessionRecord(projectID: nil, firstTaskID: t.id, plannedMin: 0, startedAt: at(from), allowData: Data("[]".utf8))
        r.endedAt = at(to); c.insert(r); try c.save()
        return DateInterval(start: at(from), end: at(to))
    }
    func counted(_ c: ModelContext, _ t: TaskItem, _ s: DateInterval) -> [Credit.Segment] {
        Credit.segments(task: t.id, project: nil, start: s.start, end: s.end, moves: Ledger.moves(c), group: { _ in nil })
    }

    @Test func spokenPastTakesDeletedTimeBackAndRemovePastTrimsIt() throws {
        let c = try ctx(), t = task(c, "Mouse perimeter"), s = try stint(c, t, 690, 814)
        _ = try Ledger.remove(c, [s], device: Ledger.mac, now: at(815))
        #expect(counted(c, t, s).isEmpty)
        let opening = Planning.Opening.take(c, day: day)
        let a = try Planning.apply(PlanReply(say: "", changes: [.addPast(task: t.id.uuidString, from: Planned.wireNow(at(690)), to: Planned.wireNow(at(780)))]),
                                   c, day: day, now: at(816), workday: workday, usual: [:], recorded: [s], device: Ledger.mac)
        #expect(counted(c, t, s).map { [$0.start, $0.end] } == [[Credit.ms(at(690)), Credit.ms(at(780))]] && Ledger.addedRows(c).isEmpty && t.doneAt == nil)
        try opening.restore(c, applied: [a], device: Ledger.mac, now: at(817))
        #expect(counted(c, t, s).isEmpty) // Cancel undoes it
        // Not deleted, only run on: remove_past trims the end, and never reaches past what was recorded.
        let c2 = try ctx(), t2 = task(c2, "Mouse perimeter"), s2 = try stint(c2, t2, 690, 814)
        _ = try Planning.apply(PlanReply(say: "", changes: [.removePast(from: Planned.wireNow(at(780)), to: Planned.wireNow(at(816)))]),
                               c2, day: day, now: at(816), workday: workday, usual: [:], recorded: [s2], device: Ledger.mac)
        #expect(counted(c2, t2, s2).map { [$0.start, $0.end] } == [[Credit.ms(at(690)), Credit.ms(at(780))]])
        #expect(Ledger.moves(c2).allSatisfy { $0.end <= at(814) })
    }

    @Test func anUnplannedTaskWithAnEstimateChecksInAndStopsUnanswered() throws {
        let c = try ctx(), t = task(c, "Mouse perimeter", minutes: 90), next = task(c, "Reading", planned: 840, minutes: 75)
        let x = Planning.alerts(c, running: t.id, started: at(690), now: at(700))
        #expect(x.first { $0.kind == .checkIn }.map { ($0.task, $0.at) } ?? (UUID(), .distantPast) == (t.id, at(780)))
        #expect(x.contains { $0.kind == .nudge && $0.task == next.id })
        #expect(Planning.overdue(c, running: t.id, started: at(690), now: at(789)) == nil)
        #expect(Planning.overdue(c, running: t.id, started: at(690), now: at(790)) == at(780))
        // 15 more moves the end; no estimate, no check-in.
        Planning.answer(.more, task: t.id, c, now: at(781), workday: workday)
        #expect(t.estimateMin == 105 && Planning.overdue(c, running: t.id, started: at(690), now: at(790)) == nil)
        let u = task(c, "Open ended")
        #expect(Planning.alerts(c, running: u.id, started: at(690), now: at(700)).allSatisfy { $0.task != u.id })
        #expect(Planning.answer(.done, task: t.id, c, now: at(800), workday: workday) == nil && t.doneAt == at(800))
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
