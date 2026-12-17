import Foundation
import SwiftData
import Core

/// What one timeline gesture saved, so Undo can take all of it back (spec 2026-12-15 §2.4, §3).
public struct TimelineEdit: Equatable, Sendable {
    public var moves: [UUID] = [], added: [UUID] = [], tasks: [UUID] = []
    public init() {}
    public var isEmpty: Bool { moves.isEmpty && added.isEmpty && tasks.isEmpty }
    static func + (l: TimelineEdit, r: TimelineEdit) -> TimelineEdit {
        var e = l; e.moves += r.moves; e.added += r.added; e.tasks += r.tasks; return e
    }
}

/// Timeline gestures, saved as moves laid over recorded time (never editing it) and added time where nothing was recorded.
/// Run each in `whole`, so one that can't be saved changes nothing.
public extension Ledger {
    private static func onMs(_ d: DateInterval) -> DateInterval { DateInterval(start: Credit.date(Credit.ms(d.start)), end: Credit.date(Credit.ms(d.end))) }

    /// Finished stints and added time in the store that started in `day`, with their events: what the timeline draws.
    static func recorded(_ ctx: ModelContext, day: DateInterval) -> [Recorded] {
        let a = day.start, b = day.end
        return ((try? ctx.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.endedAt != nil && $0.startedAt >= a && $0.startedAt < b }))) ?? [])
            .compactMap { r in r.endedAt.flatMap { $0 > r.startedAt ? r.recorded(end: $0, events: r.events) : nil } }
    }

    /// Inserts `m`, stamped newer than every move it lies over.
    private static func lay(_ ctx: ModelContext, _ m: Move, known: inout [Move], device: String, now: Date) -> UUID {
        var m = m
        m.createdAt = stamp(known, range: DateInterval(start: m.start, end: m.end), device: device, now: now)
        ctx.insert(TimeMove(m)); known.append(m)
        return m.id
    }

    private static func moveIDs(_ ctx: ModelContext) -> Set<UUID> { Set(((try? ctx.fetch(FetchDescriptor<TimeMove>())) ?? []).map(\.id)) }

    /// `spans` count for `taskID`, all of them focused (idle and sleep too): a `task` and a `focus` move over what was recorded,
    /// and added time for the task where nothing was. `recorded`: what either device recorded, as Add time takes it.
    static func claim(_ ctx: ModelContext, _ spans: [DateInterval], taskID: UUID, recorded: [DateInterval], device: String, now: Date) throws -> TimelineEdit {
        var e = TimelineEdit(), known = moves(ctx)
        for s in spans.map(onMs) where s.duration > 0 {
            e.moves.append(lay(ctx, Move(kind: .task, taskID: taskID, start: s.start, end: s.end, createdAt: now), known: &known, device: device, now: now))
            e.moves.append(lay(ctx, Move(kind: .focus, start: s.start, end: s.end, createdAt: now), known: &known, device: device, now: now))
            try ctx.save()
            let before = moveIDs(ctx)
            e.added += try addTime(ctx, projectID: nil, in: s, taken: recorded, device: device, now: now, taskID: taskID).map(\.id)
            e.moves += moveIDs(ctx).subtracting(before)
            known = moves(ctx)
        }
        try ctx.save()
        return e
    }

    /// `spans` count for nothing (shrink, Delete).
    static func remove(_ ctx: ModelContext, _ spans: [DateInterval], device: String, now: Date) throws -> TimelineEdit {
        var e = TimelineEdit(), known = moves(ctx)
        for s in spans.map(onMs) where s.duration > 0 {
            e.moves.append(lay(ctx, Move(kind: .remove, start: s.start, end: s.end, createdAt: now), known: &known, device: device, now: now))
        }
        try ctx.save()
        return e
    }

    /// Count it: idle and sleep in `span` count as focused, for whatever the time counts for.
    static func countIt(_ ctx: ModelContext, _ span: DateInterval, device: String, now: Date) throws -> TimelineEdit {
        var e = TimelineEdit(), known = moves(ctx), s = onMs(span)
        e.moves.append(lay(ctx, Move(kind: .focus, start: s.start, end: s.end, createdAt: now), known: &known, device: device, now: now))
        try ctx.save()
        return e
    }

    /// A bar's edges dragged from `old` to `new`: what it took counts for its task, what it gave up for nothing. A bar with no
    /// task (an old stint) only gives up time.
    static func resize(_ ctx: ModelContext, from old: DateInterval, to new: DateInterval, taskID: UUID?, recorded: [DateInterval],
                       device: String, now: Date) throws -> TimelineEdit {
        let s = Timeline.saves(from: old, to: new)
        let gone = try remove(ctx, s.remove, device: device, now: now)
        guard let taskID else { return gone }
        return gone + (try claim(ctx, s.claim, taskID: taskID, recorded: recorded, device: device, now: now))
    }

    /// A block drawn on past time, on what the timeline shows empty there (`span` less what's `shown`): it counts for a new
    /// Untitled task (or `task`) that is done when the block ends. Added time where nothing was recorded; laid over recorded time
    /// a move took away (a deleted stint). nil when none of it looks empty: then nothing is saved, no task either.
    static func addBlock(_ ctx: ModelContext, _ span: DateInterval, task: TaskItem? = nil, recorded: [DateInterval], shown: [DateInterval],
                         device: String, now: Date) throws -> (task: UUID, edit: TimelineEdit)? {
        let free = freeTime(in: span, occupied: shown).filter { $0.duration > 0 }
        guard !free.isEmpty else { return nil }
        let t = task ?? TaskItem(title: "", now: now)
        if task == nil { ctx.insert(t) }
        var e = try claim(ctx, free, taskID: t.id, recorded: recorded, device: device, now: now)
        t.doneAt = min(span.end, now); t.updatedAt = now
        if task == nil { e.tasks = [t.id] }
        try ctx.save()
        return (t.id, e)
    }

    /// The bar's task for naming or grouping it. A bar with no task (an old stint) gets a new one in its group, laid over it
    /// with a `task` move (decision 4).
    static func taskFor(_ ctx: ModelContext, bar: Part, device: String, now: Date) throws -> (task: TaskItem, edit: TimelineEdit) {
        if let t = task(ctx, bar.taskID) { return (t, TimelineEdit()) }
        let t = TaskItem(title: "", now: now)
        t.doneAt = min(bar.end, now)
        ctx.insert(t)
        if let g = bar.projectID { t.project = try ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.id == g })).first }
        var known = moves(ctx), e = TimelineEdit(), s = onMs(DateInterval(start: bar.start, end: bar.end))
        e.moves.append(lay(ctx, Move(kind: .task, taskID: t.id, start: s.start, end: s.end, createdAt: now), known: &known, device: device, now: now))
        e.tasks.append(t.id)
        try ctx.save()
        return (t, e)
    }

    /// Undo: each move cancelled (laid over its own range, so it syncs with it), added rows removed, tasks it made deleted.
    static func undo(_ ctx: ModelContext, _ edit: TimelineEdit, device: String, now: Date) throws {
        var known = moves(ctx)
        for id in edit.moves {
            guard let m = known.first(where: { $0.id == id }) else { continue }
            _ = lay(ctx, Move(kind: .cancel, cancels: id, start: m.start, end: m.end, createdAt: now), known: &known, device: device, now: now)
        }
        try ctx.save()
        for id in edit.added {
            if let r = try ctx.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })).first { try removeAdded(ctx, r, device: device, now: now) }
        }
        for id in edit.tasks { if let t = task(ctx, id) { Board.delete(t, now: now) } }
        try ctx.save()
    }
}
