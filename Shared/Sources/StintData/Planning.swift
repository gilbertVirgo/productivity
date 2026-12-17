import Foundation
import SwiftData
import Core

/// Planned blocks and day plans in the store (spec 2026-12-15 §4): what dragging and the conversation both save.
/// A block is a task's `plannedAt` and `estimateMin` (30 when nil); hours and breaks are the day's `DayPlanRecord`.
@MainActor
public enum Planning {
    public nonisolated static let defaultMinutes = 30

    /// Local `yyyy-MM-dd`.
    public static func key(_ day: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    public static func record(_ ctx: ModelContext, day: Date) -> DayPlanRecord? {
        let k = key(day)
        return try? ctx.fetch(FetchDescriptor<DayPlanRecord>(predicate: #Predicate { $0.day == k })).first
    }

    /// Open tasks planned on `day`.
    public static func planned(_ ctx: ModelContext, day: Date) -> [TaskItem] {
        let d = Calendar.current.dateInterval(of: .day, for: day)!, a = d.start, b = d.end
        return ((try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.plannedAt != nil && $0.deletedAt == nil && $0.doneAt == nil }))) ?? [])
            .filter { $0.plannedAt! >= a && $0.plannedAt! < b && $0.project?.archivedAt == nil }
    }

    /// `day`'s plan. `workday`: the Setting, in minutes from midnight.
    public static func plan(_ ctx: ModelContext, day: Date, workday: (start: Int, end: Int)) -> Plan {
        let r = record(ctx, day: day)
        return Plan(start: r?.startsAt.map { Planned.minute($0) } ?? workday.start, end: r?.endsAt.map { Planned.minute($0) } ?? workday.end,
                    breaks: (r?.breaks ?? []).map { PlanBreak(name: $0.name, start: Planned.minute($0.start), minutes: $0.minutes) },
                    blocks: planned(ctx, day: day).map { PlanBlock(task: $0.id.uuidString, start: Planned.minute($0.plannedAt!), minutes: $0.estimateMin ?? defaultMinutes) })
    }

    /// Saves `plan` as `day`'s: blocks it no longer holds go back to Not planned. Only what changed is stamped.
    public static func write(_ plan: Plan, _ ctx: ModelContext, day: Date, workday: (start: Int, end: Int), now: Date) {
        let kept = Set(plan.blocks.map(\.task))
        for t in planned(ctx, day: day) where !kept.contains(t.id.uuidString) { t.plannedAt = nil; t.updatedAt = now }
        for b in plan.blocks {
            guard let id = UUID(uuidString: b.task), let t = Ledger.task(ctx, id) else { continue }
            let at = Planned.date(b.start, day: day)
            if t.plannedAt != at || (t.estimateMin ?? defaultMinutes) != b.minutes {
                t.plannedAt = at; t.estimateMin = b.minutes; t.estimateGuessed = false; t.updatedAt = now
            }
        }
        let starts = plan.start == workday.start ? nil : Planned.date(plan.start, day: day)
        let ends = plan.end == workday.end ? nil : Planned.date(plan.end, day: day)
        let breaks = plan.breaks.map { StoredBreak(name: $0.name, start: Planned.date($0.start, day: day), minutes: $0.minutes) }
        let r = record(ctx, day: day)
        guard r?.startsAt != starts || r?.endsAt != ends || (r?.breaks ?? []) != breaks else { return }
        let d = r ?? { let d = DayPlanRecord(day: key(day), now: now); ctx.insert(d); return d }()
        d.startsAt = starts; d.endsAt = ends; d.breaks = breaks; d.updatedAt = now
    }

    /// Plans `task` at `start` for its length, or takes it off the day (nil). Dragging.
    public static func place(_ t: TaskItem, at start: Date?, minutes: Int? = nil, now: Date) {
        t.plannedAt = start
        if let minutes { t.estimateMin = minutes; t.estimateGuessed = false }
        t.updatedAt = now
    }

    /// Blocks whose time has passed go back to Not planned, except the running task's (decision 21). True if any did.
    public static func clearMissed(_ ctx: ModelContext, running: UUID?, now: Date) -> Bool {
        let all = ((try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.plannedAt != nil }))) ?? [])
        let gone = Set(Planned.missed(all.map { ($0.id, $0.plannedAt!, $0.estimateMin ?? defaultMinutes) }, running: running, now: now))
        for t in all where gone.contains(t.id) { t.plannedAt = nil; t.updatedAt = now }
        return !gone.isEmpty
    }

    /// Nudges and the running block's check-in still to come (spec §5), for every open planned task on any day. A running task
    /// that isn't planned but has an estimate checks in that long after it `started`.
    public static func alerts(_ ctx: ModelContext, running: UUID?, started: Date? = nil, now: Date) -> [PlanAlert] {
        let all = (try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.plannedAt != nil && $0.deletedAt == nil && $0.doneAt == nil }))) ?? []
        var blocks = all.filter { $0.project?.archivedAt == nil }.map { ($0.id, $0.shownTitle, $0.plannedAt!, $0.estimateMin ?? defaultMinutes) }
        if let started, let t = Ledger.task(ctx, running), t.plannedAt == nil, t.deletedAt == nil, let m = t.estimateMin {
            blocks.append((t.id, t.shownTitle, started, m))
        }
        return CheckIn.alerts(blocks.map { (task: $0.0, title: $0.1, start: $0.2, minutes: $0.3) }, running: running, now: now, clock: clock)
    }

    /// The running task's end, once its check-in has gone unanswered for `CheckIn.grace`: it should have stopped then.
    public static func overdue(_ ctx: ModelContext, running: UUID?, started: Date, now: Date) -> Date? {
        guard let end = alerts(ctx, running: running, started: started, now: started).first(where: { $0.kind == .checkIn && $0.task == running })?.at,
              now >= end.addingTimeInterval(CheckIn.grace) else { return nil }
        return end
    }

    /// A check-in answered: Done marks the task done and gives the next block's task to start; 15 more stretches only its block.
    @discardableResult
    public static func answer(_ a: CheckIn.Answer, task: UUID, _ ctx: ModelContext, now: Date, workday: (start: Int, end: Int)) -> TaskItem? {
        guard let t = Ledger.task(ctx, task) else { return nil }
        guard let at = t.plannedAt else {
            // Not planned: its estimate is its end.
            if a == .done { Board.complete(t, now: now) } else { t.estimateMin = (t.estimateMin ?? defaultMinutes) + CheckIn.more; t.updatedAt = now }
            return nil
        }
        let day = Calendar.current.startOfDay(for: at)
        let r = CheckIn.answer(a, task: task.uuidString, plan: plan(ctx, day: day, workday: workday))
        if a == .done { Board.complete(t, now: now) }
        write(r.plan, ctx, day: day, workday: workday, now: now)
        return r.next.flatMap { UUID(uuidString: $0.task) }.flatMap { Ledger.task(ctx, $0) }
    }

    /// Talk's first words at `task`'s check-in.
    public static func opener(_ ctx: ModelContext, task: UUID, now: Date, workday: (start: Int, end: Int)) -> String {
        let at = Ledger.task(ctx, task)?.plannedAt ?? now, day = Calendar.current.startOfDay(for: at), p = plan(ctx, day: day, workday: workday)
        let me = p.blocks.first { $0.task == task.uuidString }
        let next = p.blocks.filter { $0.task != task.uuidString && $0.start >= me?.start ?? Planned.minute(now) }.min { $0.start < $1.start }
        var named: (title: String, start: Date)?
        if let next, let t = UUID(uuidString: next.task).flatMap({ Ledger.task(ctx, $0) }) { named = (t.shownTitle, Planned.date(next.start, day: day)) }
        return CheckIn.opener(next: named, now: now, clock: clock)
    }

    private static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    /// What one reply did, for Cancel and for the panel.
    public struct Applied: Equatable, Sendable {
        public var created: [UUID] = [], edits: [TimelineEdit] = [], offerStart: UUID?, picture = false
        public init() {}
    }

    /// Applies a `plan-day` reply to `day`: new tasks first (their refs then name them), done, spoken past time, then the plan.
    /// `usual`: minutes by lowercased title, for a block whose length the reply doesn't say.
    public static func apply(_ reply: PlanReply, _ ctx: ModelContext, day: Date, now: Date, workday: (start: Int, end: Int),
                             usual: [String: Int], recorded: [DateInterval], device: String) throws -> Applied {
        var out = Applied(), refs: [String: String] = [:]
        let groups = (try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.archivedAt == nil }))) ?? []
        for case let .addTask(ref, title, groupID, newGroup) in reply.changes {
            var g = groups.first { $0.id == groupID }
            if g == nil, let n = newGroup?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
                g = groups.first { $0.name.localizedCaseInsensitiveCompare(n) == .orderedSame }
                    ?? { let p = Project(name: n, now: now); ctx.insert(p); return p }()
            }
            guard let t = Board.add(title: title, project: g, in: ctx, now: now) else { continue }
            t.source = "voice"
            refs[ref] = t.id.uuidString; out.created.append(t.id)
        }
        func task(_ s: String) -> TaskItem? { UUID(uuidString: refs[s] ?? s).flatMap { Ledger.task(ctx, $0) }.flatMap { $0.deletedAt == nil ? $0 : nil } }
        func id(_ s: String) -> String? { task(s)?.id.uuidString }
        var changes: [PlanChange] = []
        for c in reply.changes {
            switch c {
            case .addTask: break
            case let .place(t, s, m): if let t = id(t) { changes.append(.place(task: t, start: s, minutes: m)) }
            case let .setLength(t, m): if let t = id(t) { changes.append(.setLength(task: t, minutes: m)) }
            case let .remove(t): if let t = id(t) { changes.append(.remove(task: t)) }
            case let .done(t):
                if let x = task(t) { Board.complete(x, now: now); changes.append(.done(task: x.id.uuidString)) }
            case let .addPast(t, from, to):
                // The range counts for the task, recorded or not: it also puts back time deleted from the timeline.
                guard let x = task(t), let r = Planned.past(from, to), r.start < now else { continue }
                let span = DateInterval(start: r.start, end: min(r.end, now))
                out.edits.append(try Ledger.claim(ctx, [span], taskID: x.id, recorded: recorded, device: device, now: now))
                if out.created.contains(x.id) { x.doneAt = span.end; x.updatedAt = now }
            case let .removePast(from, to):
                // Only what was recorded: never a running stint.
                guard let r = Planned.past(from, to) else { continue }
                let cut = recorded.compactMap { $0.intersection(with: DateInterval(start: r.start, end: max(r.start, min(r.end, now)))) }.filter { $0.duration > 0 }
                if !cut.isEmpty { out.edits.append(try Ledger.remove(ctx, cut, device: device, now: now)) }
            case let .offerStart(t): out.offerStart = task(t)?.id
            case .offerPicture: out.picture = true
            case .addBreak, .removeBreak, .setDay: changes.append(c)
            }
        }
        let p = plan(ctx, day: day, workday: workday)
        let from = Calendar.current.isDate(day, inSameDayAs: now) ? Plan.firstStart(now: Planned.minute(now), dayStart: p.start) : p.start
        let next = p.applying(changes, from: from) { s in
            let t = task(s)
            return t?.estimateMin ?? t.flatMap { usual[$0.title.lowercased()] } ?? defaultMinutes
        }
        write(next, ctx, day: day, workday: workday, now: now)
        try ctx.save()
        return out
    }

    /// The day as it was when the conversation opened: Cancel puts it back (spec §4.2).
    @MainActor public struct Opening {
        let day: Date
        let tasks: [UUID: (plannedAt: Date?, estimateMin: Int?, doneAt: Date?)]
        let record: (startsAt: Date?, endsAt: Date?, breaks: [StoredBreak])?

        public static func take(_ ctx: ModelContext, day: Date) -> Opening {
            let all = (try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.deletedAt == nil }))) ?? []
            let r = Planning.record(ctx, day: day)
            return Opening(day: day, tasks: Dictionary(all.map { ($0.id, ($0.plannedAt, $0.estimateMin, $0.doneAt)) }, uniquingKeysWith: { a, _ in a }),
                           record: r.map { ($0.startsAt, $0.endsAt, $0.breaks) })
        }

        public func restore(_ ctx: ModelContext, applied: [Applied], device: String, now: Date) throws {
            for e in applied.flatMap(\.edits).reversed() { try Ledger.undo(ctx, e, device: device, now: now) }
            for id in applied.flatMap(\.created) { if let t = Ledger.task(ctx, id) { Board.delete(t, now: now) } }
            let all = (try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.deletedAt == nil }))) ?? []
            for t in all {
                guard let was = tasks[t.id], t.plannedAt != was.plannedAt || t.estimateMin != was.estimateMin || t.doneAt != was.doneAt else { continue }
                t.plannedAt = was.plannedAt; t.estimateMin = was.estimateMin; t.doneAt = was.doneAt; t.updatedAt = now
            }
            if let d = Planning.record(ctx, day: day) {
                let was = record ?? (nil, nil, [])
                if d.startsAt != was.startsAt || d.endsAt != was.endsAt || d.breaks != was.breaks {
                    d.startsAt = was.startsAt; d.endsAt = was.endsAt; d.breaks = was.breaks; d.updatedAt = now
                }
            }
            try ctx.save()
        }
    }

    /// Each title's usual length: the median focused minutes of its past stints (spec §4.2), and Lunch's from past day plans.
    /// `stints`: each finished stint's task and focused seconds.
    public static func usual(_ ctx: ModelContext, stints: [(taskID: UUID?, sec: Int)]) -> [String: Int] {
        let titles = Dictionary(((try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? []).map { ($0.id, $0.title.lowercased()) }, uniquingKeysWith: { a, _ in a })
        var mins: [String: [Int]] = [:]
        for s in stints where s.sec >= 60 { if let id = s.taskID, let t = titles[id], !t.isEmpty { mins[t, default: []].append(s.sec / 60) } }
        let lunches = ((try? ctx.fetch(FetchDescriptor<DayPlanRecord>())) ?? []).flatMap(\.breaks).filter { $0.name.lowercased() == "lunch" }.map(\.minutes)
        if !lunches.isEmpty { mins["lunch break"] = lunches }
        return mins.mapValues { $0.sorted()[$0.count / 2] }
    }
}
