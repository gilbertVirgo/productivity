import Foundation
import SwiftData
import Core

/// What pressing a project or Move comes to. `gone`: the row isn't there as it was shown (a pull or another move came first).
public enum MoveResult: Equatable, Sendable { case moved, nothing, gone }

public extension SessionRecord {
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
        let moves = moves ?? Self.moves(ctx, since: since)
        return rows.flatMap { r -> [Part] in
            guard let end = r.endedAt, end > r.startedAt else { return [] }
            let split = Credit.segments(project: r.projectID, start: r.startedAt, end: end, moves: moves).count > 1
            return Credit.parts(Recorded(id: r.id, projectID: r.projectID, start: r.startedAt, end: end, events: split ? r.events : [], totals: r.totals), moves: moves)
        }
    }

    /// A move's `createdAt` (R3): not before `now`, and 1 ms after the newest move it lies over, so moves made one after another
    /// always win whatever the clocks; whole ms, even for the Mac and odd for the phone, like `Ledger.set`.
    static func stamp(_ known: [Move], from: UUID, range: DateInterval, device: String, now: Date) -> Date {
        let a = Credit.ms(range.start), b = Credit.ms(range.end)
        let newest = known.filter { $0.fromProject == from && Credit.ms($0.start) < b && Credit.ms($0.end) > a }.map { Credit.ms($0.createdAt) }.max()
        var m = max(Credit.ms(now), newest.map { $0 + 1 } ?? 0)
        if m & 1 != (device == mac ? 0 : 1) { m += 1 }
        return Credit.date(m)
    }

    /// Moves `range` of a shown row to `project`. `fresh`: the rows as they are now, looked up again at the press (R14 4.34).
    /// Run it in `whole`, so one that can't be saved changes nothing.
    static func move(_ ctx: ModelContext, shown: Part, range: DateInterval, to project: UUID, fresh: [Part], device: String, now: Date) throws -> MoveResult {
        func near(_ a: Date, _ b: Date) -> Bool { abs(a.timeIntervalSince(b)) <= Stint.tie }
        guard fresh.contains(where: { $0.sessionID == shown.sessionID && $0.projectID == shown.projectID && near($0.start, shown.start) && near($0.end, shown.end) })
        else { return .gone }
        // R14 4.35; a row shown whole without its events may hide a part on another project (review M1): the check below decides.
        guard !shown.exact || project != shown.projectID || range.start > shown.start || range.end < shown.end else { return .nothing }
        let a = max(range.start, shown.start), b = min(range.end, shown.end)
        let known = moves(ctx)
        // `snap` ms or less: at a stint edge it snaps to nothing, and elsewhere it is too small to keep (review M1).
        guard Credit.ms(b) - Credit.ms(a) > Credit.snap, Credit.segments(project: shown.recordedProject, start: a, end: b, moves: known).contains(where: { $0.project != project }) else { return .nothing }
        let span = DateInterval(start: Credit.date(Credit.ms(a)), end: Credit.date(Credit.ms(b)))
        ctx.insert(TimeMove(fromProject: shown.recordedProject, toProject: project, startedAt: span.start, endedAt: span.end,
                            createdAt: stamp(known, from: shown.recordedProject, range: span, device: device, now: now)))
        try ctx.save()
        return .moved
    }

    /// The same spans cut where moves give them to another project, for words only (R12). Never for what is free or trimmed.
    static func credited(_ taken: [Taken], moves: [Move]) -> [Taken] {
        taken.flatMap { t -> [Taken] in
            let segs = Credit.segments(project: t.projectID, start: t.span.start, end: t.span.end, moves: moves)
            guard t.seen == nil, segs.count > 1 || segs.first.map({ $0.project != t.projectID }) == true else { return [t] }
            return segs.enumerated().map { i, s in
                Taken(projectID: s.project, span: DateInterval(start: i == 0 ? t.span.start : Credit.date(s.start),
                                                               end: i == segs.count - 1 ? t.span.end : Credit.date(s.end)))
            }
        }
    }

    /// The projects a row's time counts for, in order (the Added list's words, R12).
    static func creditedProjects(_ r: SessionRecord, moves: [Move]) -> [UUID] {
        let segs = Credit.segments(project: r.projectID, start: r.startedAt, end: r.endedAt ?? r.startedAt, moves: moves).map(\.project)
        return segs.isEmpty ? [r.projectID] : segs
    }
}
