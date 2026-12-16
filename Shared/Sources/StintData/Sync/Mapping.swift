import Foundation
import SwiftData
import Core

/// Model <-> wire row conversion and last-write-wins merge. `apply` returns true only when the remote row is newer.
@MainActor
public enum Mapping {
    // MARK: local -> row
    public static func row(_ p: Project, userID: UUID) -> ProjectRow {
        ProjectRow(id: p.id, userID: userID, updatedAt: p.updatedAt, name: p.name, shareAlias: p.shareAlias, color: p.colorHex,
                   weeklyHoursGoal: p.weeklyHoursGoal, dailyHoursGoal: p.dailyHoursGoal, dailyGoalDays: p.dailyGoalDays,
                   tasksGoal: p.tasksGoal, tasksGoalPeriod: p.tasksGoalPeriod, shared: p.shared, archivedAt: p.archivedAt,
                   icon: p.icon, shortName: p.shortName, offMac: p.offMac)
    }

    /// nil when the rule has no project (orphan).
    public static func row(_ r: AllowRule, userID: UUID) -> ProjectAllowRow? {
        guard let pid = r.project?.id else { return nil }
        return ProjectAllowRow(id: r.id, userID: userID, updatedAt: r.updatedAt, projectID: pid, kind: r.kind, value: r.value, label: r.label)
    }

    /// A task needs no group (spec 2026-12-15 §2.3). Optional for `pushEditable`'s shape.
    public static func row(_ t: TaskItem, userID: UUID) -> TaskRow? {
        TaskRow(id: t.id, userID: userID, updatedAt: t.updatedAt, projectID: t.project?.id, title: t.title, estimateMin: t.estimateMin,
                       estimateGuessed: t.estimateGuessed, doneAt: t.doneAt, source: t.source, sort: t.sort,
                       activeAt: t.activeAt, currentAt: t.currentAt, deletedAt: t.deletedAt, plannedAt: t.plannedAt)
    }

    public static func row(_ d: DayPlanRecord, userID: UUID) -> DayPlanRow {
        DayPlanRow(userID: userID, day: d.day, updatedAt: d.updatedAt, startsAt: d.startsAt, endsAt: d.endsAt, breaks: d.breaks)
    }

    /// Last write wins, as for every editable row.
    public static func apply(_ r: DayPlanRow, to d: DayPlanRecord) {
        guard r.updatedAt > d.updatedAt else { return }
        d.startsAt = r.startsAt; d.endsAt = r.endsAt; d.breaks = r.breaks
        d.updatedAt = r.updatedAt; d.syncedAt = r.updatedAt
    }

    public static func insert(_ r: DayPlanRow, in ctx: ModelContext) -> DayPlanRecord {
        let d = DayPlanRecord(day: r.day, now: r.updatedAt)
        d.startsAt = r.startsAt; d.endsAt = r.endsAt; d.breaks = r.breaks; d.syncedAt = r.updatedAt
        ctx.insert(d)
        return d
    }

    public static func row(_ t: Treat, userID: UUID) -> TreatRow {
        TreatRow(id: t.id, userID: userID, updatedAt: t.updatedAt, name: t.name, cost: t.cost, archivedAt: t.archivedAt)
    }

    public static func row(_ s: SessionRecord, userID: UUID) -> SessionRow {
        SessionRow(id: s.id, userID: userID, createdAt: s.createdAt, updatedAt: s.updatedAt, projectID: s.projectID,
                   firstTaskID: s.firstTaskID, plannedMin: s.plannedMin > 0 ? s.plannedMin : nil, startedAt: s.startedAt, endedAt: s.endedAt,
                   endKind: s.endKind, earlyReason: s.earlyReason, device: s.device)
    }

    public static func row(_ e: PointEvent, userID: UUID) -> PointEventRow {
        PointEventRow(id: e.id, userID: userID, at: e.at, delta: e.delta, kind: e.kind, refID: e.refID, note: e.note)
    }

    public static func row(_ m: TimeMove, userID: UUID) -> TimeMoveRow {
        TimeMoveRow(id: m.id, userID: userID, kind: m.kind, fromProject: m.fromProject, toProject: m.toProject, taskID: m.taskID, cancels: m.cancels,
                    startedAt: m.startedAt, endedAt: m.endedAt, createdAt: m.createdAt, updatedAt: m.updatedAt)
    }

    public static func sessionChildren(_ s: SessionRecord, userID: UUID) -> (allow: [SessionAllowRow], events: [SessionEventRow]) {
        let snapshot = (try? JSONDecoder().decode([AllowEntry].self, from: s.allowData)) ?? []
        let added = (try? JSONDecoder().decode([AllowEntry].self, from: s.allowAddedData)) ?? []
        let events = (try? JSONDecoder().decode([SessionEvent].self, from: s.eventsData)) ?? []
        let entries = snapshot.enumerated().map { ($1, false, SyncIDs.derived(s.id, "snap", $0), String?.none) }
            + added.enumerated().map { ($1, true, SyncIDs.derived(s.id, "add", $0), s.allowReasons.indices.contains($0) ? s.allowReasons[$0] : nil) }
        let allow = entries.map { a, isAdded, id, reason in
            SessionAllowRow(id: id, userID: userID, sessionID: s.id, kind: a.kind.rawValue, value: a.value, label: "",
                            addedMidSession: isAdded, reason: reason)
        }
        let ev = events.enumerated().map { i, e in
            SessionEventRow(id: SyncIDs.derived(s.id, "event", i), userID: userID, sessionID: s.id, at: e.at,
                            type: e.type.rawValue, detail: e.detail ?? [:])
        }
        return (allow, ev)
    }

    // MARK: row -> existing local (last-write-wins)
    public static func apply(_ r: ProjectRow, to p: Project) -> Bool {
        guard r.updatedAt > p.updatedAt else { return false }
        fill(p, r)
        return true
    }

    private static func fill(_ p: Project, _ r: ProjectRow) {
        p.name = r.name; p.shareAlias = r.shareAlias; p.colorHex = r.color
        p.weeklyHoursGoal = r.weeklyHoursGoal; p.dailyHoursGoal = r.dailyHoursGoal; p.dailyGoalDays = r.dailyGoalDays
        p.tasksGoal = r.tasksGoal; p.tasksGoalPeriod = r.tasksGoalPeriod; p.shared = r.shared; p.archivedAt = r.archivedAt
        p.icon = r.icon; p.shortName = r.shortName; p.offMac = r.offMac
        p.updatedAt = r.updatedAt; p.syncedAt = r.updatedAt
    }

    public static func apply(_ r: ProjectAllowRow, to a: AllowRule) -> Bool {
        guard r.updatedAt > a.updatedAt else { return false }
        a.kind = r.kind; a.value = r.value; a.label = r.label
        a.updatedAt = r.updatedAt; a.syncedAt = r.updatedAt
        return true
    }

    public static func apply(_ r: TaskRow, to t: TaskItem) -> Bool {
        guard r.updatedAt > t.updatedAt else { return false }
        t.title = r.title; t.estimateMin = r.estimateMin; t.estimateGuessed = r.estimateGuessed
        t.doneAt = r.doneAt; t.source = r.source; t.sort = r.sort
        t.activeAt = r.activeAt; t.currentAt = r.currentAt; t.deletedAt = r.deletedAt; t.plannedAt = r.plannedAt
        if r.projectID != t.project?.id, let ctx = t.modelContext {
            if let id = r.projectID { if let p = project(id, ctx) { t.project = p } } else { t.project = nil }
        }
        t.updatedAt = r.updatedAt; t.syncedAt = r.updatedAt
        return true
    }

    public static func apply(_ r: TreatRow, to t: Treat) -> Bool {
        guard r.updatedAt > t.updatedAt else { return false }
        t.name = r.name; t.cost = r.cost; t.archivedAt = r.archivedAt
        t.updatedAt = r.updatedAt; t.syncedAt = r.updatedAt
        return true
    }

    /// Never overwrites a running local session: the Mac owns it. Totals and events stay local.
    public static func apply(_ r: SessionRow, to s: SessionRecord) -> Bool {
        guard s.endedAt != nil, r.updatedAt > s.updatedAt else { return false }
        s.firstTaskID = r.firstTaskID; s.plannedMin = r.plannedMin ?? 0; s.startedAt = r.startedAt
        s.endedAt = r.endedAt; s.endKind = r.endKind; s.earlyReason = r.earlyReason
        s.updatedAt = r.updatedAt; s.syncedAt = r.updatedAt
        return true
    }

    /// Another device's session, exactly as its owner last said (totals recomputed from its events).
    public static func mirror(_ r: SessionRow, events: [SessionEvent], into s: SessionRecord) {
        s.id = r.id; s.device = r.device; s.createdAt = r.createdAt
        s.projectID = r.projectID; s.firstTaskID = r.firstTaskID; s.plannedMin = r.plannedMin ?? 0
        s.startedAt = r.startedAt; s.endedAt = r.endedAt; s.endKind = r.endKind; s.earlyReason = r.earlyReason
        s.eventsData = (try? JSONEncoder().encode(events)) ?? Data("[]".utf8)
        if let end = r.endedAt { s.setTotals(sessionTotals(start: r.startedAt, end: end, events: events)) }
        s.updatedAt = r.updatedAt; s.syncedAt = r.updatedAt
    }

    // MARK: row -> new local
    private static func project(_ id: UUID, _ ctx: ModelContext) -> Project? {
        (try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.id == id })))?.first
    }

    public static func insert(_ r: ProjectRow, in ctx: ModelContext) -> Project {
        let p = Project(name: r.name, now: r.createdAt ?? r.updatedAt)
        p.id = r.id
        fill(p, r)
        ctx.insert(p)
        return p
    }

    /// nil when the parent project is not local yet.
    public static func insert(_ r: ProjectAllowRow, in ctx: ModelContext) -> AllowRule? {
        guard let p = project(r.projectID, ctx) else { return nil }
        let a = AllowRule(AllowEntry(AllowKind(rawValue: r.kind) ?? .app, r.value), label: r.label, now: r.updatedAt)
        a.id = r.id; a.kind = r.kind; a.value = r.value; a.syncedAt = r.updatedAt // raw overwrite: keep server value verbatim
        ctx.insert(a)
        a.project = p
        return a
    }

    /// nil when its group is not local yet.
    public static func insert(_ r: TaskRow, in ctx: ModelContext) -> TaskItem? {
        let p = r.projectID.flatMap { project($0, ctx) }
        guard p != nil || r.projectID == nil else { return nil }
        let t = TaskItem(title: r.title, estimateMin: r.estimateMin, estimateGuessed: r.estimateGuessed, source: r.source, sort: r.sort, now: r.updatedAt)
        t.id = r.id; t.doneAt = r.doneAt; t.syncedAt = r.updatedAt
        t.activeAt = r.activeAt; t.currentAt = r.currentAt; t.deletedAt = r.deletedAt; t.plannedAt = r.plannedAt
        ctx.insert(t)
        t.project = p
        return t
    }

    public static func insert(_ r: TreatRow, in ctx: ModelContext) -> Treat {
        let t = Treat(name: r.name, cost: r.cost, now: r.updatedAt)
        t.id = r.id; t.archivedAt = r.archivedAt; t.syncedAt = r.updatedAt
        ctx.insert(t)
        return t
    }

    /// createdAt = updatedAt = at (PointEvent init).
    public static func insert(_ r: PointEventRow, in ctx: ModelContext) -> PointEvent {
        let e = PointEvent(at: r.at, delta: r.delta, kind: r.kind, refID: r.refID, note: r.note)
        e.id = r.id; e.syncedAt = r.at
        ctx.insert(e)
        return e
    }

    /// Kept even when its projects aren't local yet: the cursor moves past it.
    public static func insert(_ r: TimeMoveRow, in ctx: ModelContext) -> TimeMove {
        let m = TimeMove(Move(id: r.id, kind: .project, start: r.startedAt, end: r.endedAt, createdAt: r.createdAt))
        m.kind = r.kind; m.fromProject = r.fromProject; m.toProject = r.toProject; m.taskID = r.taskID; m.cancels = r.cancels
        m.updatedAt = r.updatedAt; m.syncedAt = r.updatedAt
        ctx.insert(m)
        return m
    }

    /// A move this device holds already: the server's stamps (whole ms, as the wire wrote them) replace its own, so it orders as
    /// everywhere else (rule 1). It is on the server, so it isn't dirty.
    public static func apply(_ r: TimeMoveRow, to m: TimeMove) {
        m.createdAt = r.createdAt; m.startedAt = r.startedAt; m.endedAt = r.endedAt; m.syncedAt = m.updatedAt
    }

    /// `period_start` is parsed as UTC midnight.
    public static func insert(_ r: GoalResultRow, in ctx: ModelContext) -> GoalResultRecord {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate]
        f.timeZone = TimeZone(identifier: "UTC")!
        let g = GoalResultRecord(projectID: r.projectID, period: r.period, periodStart: f.date(from: r.periodStart) ?? r.createdAt,
                                 goalKind: r.goalKind, target: r.target, actual: r.actual, met: r.met, createdAt: r.createdAt)
        g.id = r.id
        ctx.insert(g)
        return g
    }
}
