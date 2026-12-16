import Foundation
import Testing
import SwiftData
import Core
@testable import StintData

@MainActor @Suite struct DayPlanningTests {
    let cal = PeriodCalendar(timeZone: TimeZone(identifier: "UTC")!)
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func setup() throws -> (ModelContext, Project, Project) {
        let ctx = ModelContext(try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        let a = Project(name: "A"), b = Project(name: "B")
        ctx.insert(a); ctx.insert(b)
        return (ctx, a, b)
    }
    func card(_ ctx: ModelContext, _ p: Project, _ title: String, sort: Int = 0) -> TaskItem {
        let t = TaskItem(title: title, sort: sort, now: t0); ctx.insert(t); t.project = p; return t
    }
    func parsed(_ title: String, _ task: UUID?, project: UUID? = nil) -> ParsedTask {
        ParsedTask(title: title, projectID: project, estimateMin: nil, estimateGuessed: false, taskID: task)
    }
    func all(_ ctx: ModelContext) throws -> [TaskItem] { try ctx.fetch(FetchDescriptor<TaskItem>()) }

    @Test func matchKeepsCardTitleDropsRepeatsAndUnknown() throws {
        let (ctx, a, _) = try setup()
        let c = card(ctx, a, "Card")
        let out = DayPlanning.match([parsed("said", c.id), parsed("again", c.id), parsed("x", UUID())], open: [c])
        #expect(out.map(\.title) == ["Card", "x"])
        #expect(out[0].projectID == a.id && out[0].taskID == c.id && out[1].taskID == nil)
    }

    @Test func saveOrdersPlanOnTopWithoutDuplicates() throws {
        let (ctx, a, b) = try setup()
        let first = card(ctx, a, "unplanned", sort: -5), matched = card(ctx, a, "matched", sort: 9), extra = card(ctx, b, "extra", sort: 3)
        let active = card(ctx, b, "active", sort: 7); Board.makeCurrent(active, now: t0)
        let gone = card(ctx, b, "gone"); Board.delete(gone, now: t0)
        var skip = DraftTask(title: "unticked", projectID: a.id, estimateMin: nil, estimateGuessed: false); skip.checked = false
        let rows = [DraftTask(title: " new ", projectID: b.id, estimateMin: nil, estimateGuessed: false), skip,
                    DraftTask(title: "matched", projectID: a.id, estimateMin: nil, estimateGuessed: false, taskID: matched.id),
                    DraftTask(title: "active", projectID: b.id, estimateMin: nil, estimateGuessed: false, taskID: active.id),
                    DraftTask(title: "gone", projectID: b.id, estimateMin: nil, estimateGuessed: false, taskID: gone.id)]
        let ids = try DayPlanning.save(rows, added: [extra.id, matched.id], projects: [a, b], in: ctx, now: t0 + 60)
        let titles = DayPlanning.tasks(DayPlan(day: "d", taskIDs: ids), in: try all(ctx)).map(\.title)
        #expect(titles == ["new", "matched", "active", "extra"])
        #expect(try all(ctx).count == 6)
        let board = Board.make(tasks: try all(ctx), trackedTaskID: nil, now: t0, calendar: cal)
        #expect(board.pending.map(\.title) == ["new", "matched", "extra", "unplanned"])
        #expect(active.sort == 7 && first.sort == -5 && matched.updatedAt == t0 + 60)
    }

    @Test func leftoversSkipPlannedAndAdded() throws {
        let (ctx, a, _) = try setup()
        let x = card(ctx, a, "x"), y = card(ctx, a, "y"), z = card(ctx, a, "z")
        var row = DraftTask(title: "x", projectID: a.id, estimateMin: nil, estimateGuessed: false, taskID: x.id)
        #expect(DayPlanning.leftovers([x, y, z], rows: [row], added: [z.id]).map(\.title) == ["y"])
        row.checked = false
        #expect(DayPlanning.leftovers([x, y], rows: [row], added: []).map(\.title) == ["x", "y"])
    }

    @Test func countsPlanPlusAnythingElseDone() throws {
        let (ctx, a, _) = try setup()
        let p1 = card(ctx, a, "p1"), p2 = card(ctx, a, "p2"), extra = card(ctx, a, "extra"), gone = card(ctx, a, "gone")
        let active = card(ctx, a, "active"); Board.makeCurrent(active, now: t0)
        Board.complete(p1, now: t0); Board.complete(extra, now: t0); Board.delete(gone, now: t0)
        let tasks = try all(ctx), board = Board.make(tasks: tasks, trackedTaskID: nil, now: t0, calendar: cal)
        let plan = DayPlan(day: "x", taskIDs: [p1.id, p2.id, gone.id])
        #expect(DayPlanning.counts(plan, tasks: tasks, board: board) == (2, 3))
        #expect(DayPlanning.counts(DayPlan(day: "x"), tasks: tasks, board: board) == (2, 3)) // Active + completed
    }

    @Test func runningStretchStopsWhenTheMacGoesQuiet() {
        let r = RunningSession(id: UUID(), projectID: UUID(), firstTaskID: nil, startedAt: t0, lastSeen: t0.addingTimeInterval(600), events: [])
        #expect(r.stretches(at: t0.addingTimeInterval(660), colorHex: "#FFFFFF").map(\.end) == [t0.addingTimeInterval(660)])
        #expect(r.stretches(at: t0.addingTimeInterval(3600), colorHex: "#FFFFFF").map(\.end) == [t0.addingTimeInterval(600)])
    }

    @Test func pastRowsAreDoneAndStayOutOfThePlan() throws {
        let (ctx, a, _) = try setup()
        let c = card(ctx, a, "Invoice")
        let span = DateInterval(start: t0 - 3600, duration: 2400)
        var rows = VoiceTasks.drafts([parsed("Gazebo", nil, project: a.id), parsed("Invoice", c.id), parsed("Plan", nil, project: a.id)], projectIDs: [a.id])
        rows[0].past = span; rows[1].past = span
        let plan = try DayPlanning.save(rows, added: [], projects: [a], in: ctx, now: t0)
        #expect(try all(ctx).filter { plan.contains($0.id) }.map(\.title) == ["Plan"])
        let past = try DayPlanning.savePast(rows, projects: [a], in: ctx, now: t0)
        let gazebo = try #require(try all(ctx).first { $0.title == "Gazebo" })
        #expect(past == [PastTime(taskID: gazebo.id, projectID: a.id, span: span), PastTime(taskID: c.id, projectID: a.id, span: span)])
        #expect(gazebo.doneAt == span.end && c.doneAt == span.end && gazebo.source == "voice" && c.updatedAt == t0)
        #expect(try DayPlanning.savePast(rows.map { var r = $0; r.past = nil; return r }, projects: [a], in: ctx, now: t0).isEmpty)
    }
}
