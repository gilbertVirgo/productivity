import Foundation
import SwiftData
import Core

/// What pressing a project or Move comes to. `gone`: the row isn't there as it was shown (a pull or another move came first).
public enum MoveResult: Equatable, Sendable { case moved, nothing, gone }

public extension SessionRecord {
    func recorded(end: Date, events: [SessionEvent]?) -> Recorded {
        Recorded(id: id, projectID: projectID, taskID: firstTaskID, start: startedAt, end: end, events: events, totals: totals)
    }
    var totals: SessionTotals { SessionTotals(focusedSec: focusedSec, offtaskSec: offtaskSec, breakSec: breakSec, idleSec: idleSec, sleepSec: sleepSec) }
}

// MARK: change the project of recorded time (spec 2026-12-01)

public extension Ledger {
    /// Moves that end after `since`.
    static func moves(_ ctx: ModelContext, since: Date = .distantPast) -> [Move] {
        ((try? ctx.fetch(FetchDescriptor<TimeMove>(predicate: #Predicate { $0.endedAt > since }))) ?? []).map(\.move)
    }

    /// Credited parts of the finished rows in the store that started at or after `since`: on the Mac every device's, on the phone its
    /// own and added time. Events are decoded only for rows a move splits: the menu bar asks every second.
    /// ponytail: two fetches per call; cache per minute if the menu bar label shows up in a profile.
    static func parts(_ ctx: ModelContext, since: Date, moves: [Move]? = nil) -> [Part] {
        let rows = (try? ctx.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.endedAt != nil && $0.startedAt >= since }))) ?? []
        let moves = moves ?? Self.moves(ctx, since: since), group = groups(ctx)
        return rows.flatMap { r -> [Part] in
            guard let end = r.endedAt, end > r.startedAt else { return [] }
            let split = Credit.isSplit(task: r.firstTaskID, project: r.projectID, start: r.startedAt, end: end, moves: moves)
            return Credit.parts(r.recorded(end: end, events: split ? r.events : []), moves: moves, group: group)
        }
    }

    /// A move's `createdAt` (R3): not before `now`, and 1 ms after the newest move of any kind it lies over, so moves made one after
    /// another always win whatever the clocks; whole ms, even for the Mac and odd for the phone, like `Ledger.set`.
    static func stamp(_ known: [Move], range: DateInterval, device: String, now: Date) -> Date {
        let a = Credit.ms(range.start), b = Credit.ms(range.end)
        let newest = known.filter { Credit.ms($0.start) < b && Credit.ms($0.end) > a }.map { Credit.ms($0.createdAt) }.max()
        var m = max(Credit.ms(now), newest.map { $0 + 1 } ?? 0)
        if m & 1 != (device == mac ? 0 : 1) { m += 1 }
        return Credit.date(m)
    }

    /// Moves `range` of a shown row to `project`. `fresh`: the rows as they are now, looked up again at the press (R14 4.34).
    /// Run it in `whole`, so one that can't be saved changes nothing. A `project` move: only rows recorded under a project (old stints).
    static func move(_ ctx: ModelContext, shown: Part, range: DateInterval, to project: UUID, fresh: [Part], device: String, now: Date) throws -> MoveResult {
        guard let from = shown.recordedProject else { return .nothing }
        func near(_ a: Date, _ b: Date) -> Bool { abs(a.timeIntervalSince(b)) <= Stint.tie }
        guard fresh.contains(where: { $0.sessionID == shown.sessionID && $0.projectID == shown.projectID && near($0.start, shown.start) && near($0.end, shown.end) })
        else { return .gone }
        // R14 4.35; a row shown whole without its events may hide a part on another project (review M1): the check below decides.
        guard !shown.exact || project != shown.projectID || range.start > shown.start || range.end < shown.end else { return .nothing }
        let a = max(range.start, shown.start), b = min(range.end, shown.end)
        let known = moves(ctx)
        // `snap` ms or less: at a stint edge it snaps to nothing, and elsewhere it is too small to keep (review M1).
        let segs = Credit.segments(task: shown.taskID, project: from, start: a, end: b, moves: known, group: groups(ctx))
        guard Credit.ms(b) - Credit.ms(a) > Credit.snap, segs.contains(where: { $0.project != project }) || segs.isEmpty else { return .nothing }
        let span = DateInterval(start: Credit.date(Credit.ms(a)), end: Credit.date(Credit.ms(b)))
        ctx.insert(TimeMove(fromProject: from, toProject: project, startedAt: span.start, endedAt: span.end,
                            createdAt: stamp(known, range: span, device: device, now: now)))
        try ctx.save()
        return .moved
    }

    /// The same spans cut where moves give them to another task or group, for words only (R12). Never for what is free or trimmed.
    static func credited(_ taken: [Taken], moves: [Move], group: (UUID) -> UUID?) -> [Taken] {
        taken.flatMap { t -> [Taken] in
            let segs = Credit.segments(task: t.taskID, project: t.projectID, start: t.span.start, end: t.span.end, moves: moves, group: group)
            guard t.seen == nil, segs.count > 1 || segs.first.map({ $0.project != t.projectID || $0.task != t.taskID }) == true else { return [t] }
            return segs.enumerated().map { i, s in
                Taken(projectID: s.project, taskID: s.task, span: DateInterval(start: i == 0 ? t.span.start : Credit.date(s.start),
                                                                                end: i == segs.count - 1 ? t.span.end : Credit.date(s.end)))
            }
        }
    }

    /// What a row's time counts for, in order: each part's task, or its group with no task (the Added list's words, R12).
    static func creditedProjects(_ r: SessionRecord, moves: [Move], group: (UUID) -> UUID?) -> [UUID] {
        let segs = Credit.segments(task: r.firstTaskID, project: r.projectID, start: r.startedAt, end: r.endedAt ?? r.startedAt, moves: moves, group: group)
            .compactMap { $0.task ?? $0.project }
        return segs.isEmpty ? [r.firstTaskID ?? r.projectID].compactMap { $0 } : segs
    }
}
