import Testing
import Foundation
import SwiftData
import Core
@testable import StintData

@MainActor
@Suite struct LedgerTests {
    func makeCtx() throws -> ModelContext {
        let c = try ModelContainer(
            for: Schema(StintSchema.models),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return ModelContext(c)
    }

    func project(_ ctx: ModelContext) -> Project {
        let p = Project(name: "Northwind")
        ctx.insert(p)
        return p
    }

    @Test func redeemGuardsBalance() throws {
        let ctx = try makeCtx()
        ctx.insert(PointEvent(at: .now, delta: 100, kind: "focus", refID: nil, note: ""))
        let big = Treat(name: "Big", cost: 150), small = Treat(name: "Small", cost: 100)
        ctx.insert(big); ctx.insert(small)
        #expect(throws: LedgerError.insufficientPoints) { try Ledger.redeem(ctx, treat: big, at: .now) }
        #expect(Ledger.balance(ctx) == 100)
        try Ledger.redeem(ctx, treat: small, at: .now)
        #expect(Ledger.balance(ctx) == 0)
    }

    @Test func recoverOrphansClosesOpenSessionsEarly() throws {
        let ctx = try makeCtx()
        let p = project(ctx)
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let rec = try Ledger.openStretch(ctx, projectID: p.id, startedAt: t0)
        try Ledger.checkpoint(ctx, record: rec,
                          events: [SessionEvent(.offtaskStart, at: t0 + 600), SessionEvent(.offtaskEnd, at: t0 + 900)],
                          allowAdded: [], at: t0 + 1200)
        let recovered = try Ledger.recoverOrphans(ctx, now: t0 + 99999)
        #expect(recovered == [rec.id]) // the caller ends the phone's Live Activity for these
        #expect(try Ledger.recoverOrphans(ctx, now: t0 + 99999).isEmpty)
        #expect(rec.endKind == "stopped")
        #expect(rec.earlyReason == nil)
        #expect(rec.endedAt == t0 + 1200)
        #expect(rec.focusedSec == 900)
        #expect(rec.offtaskSec == 300)
        let pts = try ctx.fetch(FetchDescriptor<PointEvent>(sortBy: [SortDescriptor(\.delta, order: .reverse)]))
        #expect(pts.map(\.delta) == [15, -10])
        #expect(pts.map(\.kind) == ["focus", "offtask"])
    }

    @Test func shortStretchesScorePointsOnTheDayTotal() throws {
        let ctx = try makeCtx()
        let p = project(ctx); try ctx.save()
        let day = PeriodCalendar(timeZone: .current).dayInterval(containing: .now)
        var t = day.start.addingTimeInterval(3600)
        var lines: [PointLine] = []
        for _ in 0..<3 {
            let r = try Ledger.openStretch(ctx, projectID: p.id, startedAt: t)
            #expect(r.plannedMin == 0)
            let res = StretchResult(projectID: p.id, startedAt: t, endedAt: t + 90, end: .switched, events: [],
                                    totals: SessionTotals(focusedSec: 90))
            lines += try Ledger.closeStretch(ctx, record: r, result: res, day: day, allowanceSec: 3600, now: t + 90)
            #expect(r.endKind == "switched")
            t += 90
        }
        #expect(lines.map(\.delta) == [1, 2, 1]) // 90 s, 180 s, 270 s → 1, 3, 4 minutes
        #expect(Ledger.balance(ctx) == 4)
    }

    @Test func recoveredOrphanIsDirty() throws {
        let ctx = try makeCtx()
        let p = project(ctx)
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let rec = try Ledger.openStretch(ctx, projectID: p.id, startedAt: t0)
        try Ledger.checkpoint(ctx, record: rec, events: [], allowAdded: [], at: t0 + 1200)
        rec.syncedAt = rec.updatedAt
        #expect(!rec.isDirty)
        try Ledger.recoverOrphans(ctx, now: t0 + 99999)
        #expect(rec.endedAt != nil)
        #expect(rec.isDirty)
    }

    @Test func recoveryPreservesAllowAdded() throws {
        let ctx = try makeCtx()
        let p = project(ctx)
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let added = AllowEntry(.app, "com.spotify.client")
        let rec = try Ledger.openStretch(ctx, projectID: p.id, startedAt: t0)
        rec.allowReasons.append("focus music")
        try Ledger.checkpoint(ctx, record: rec, events: [], allowAdded: [added], at: t0 + 100)
        try Ledger.recoverOrphans(ctx, now: t0 + 999)
        #expect(try JSONDecoder().decode([AllowEntry].self, from: rec.allowAddedData) == [added])
        #expect(rec.allowReasons == ["focus music"])
    }

    @Test func summariesOnlyClosedSince() throws {
        let ctx = try makeCtx()
        let p = project(ctx)
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let day = DateInterval(start: t0 - 3600, end: t0 + 86_400)
        let a = try Ledger.openStretch(ctx, projectID: p.id, startedAt: t0)
        let r = StretchResult(projectID: p.id, startedAt: t0, endedAt: t0 + 600, end: .switched, events: [],
                              totals: SessionTotals(focusedSec: 600))
        try Ledger.closeStretch(ctx, record: a, result: r, day: day, allowanceSec: 3600, now: t0 + 600)
        _ = try Ledger.openStretch(ctx, projectID: p.id, startedAt: t0 + 1000)
        let s = Ledger.summaries(ctx, since: t0 - 1)
        #expect(s.count == 1)
        #expect(s[0].focusedSec == 600)
        #expect(Ledger.summaries(ctx, since: t0 + 1).isEmpty)
    }

    @Test func closeIsIdempotent() throws {
        let ctx = try makeCtx()
        let p = project(ctx)
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let day = DateInterval(start: t0 - 3600, end: t0 + 86_400)
        let rec = try Ledger.openStretch(ctx, projectID: p.id, startedAt: t0)
        let r = StretchResult(projectID: p.id, startedAt: t0, endedAt: t0 + 600, end: .switched, events: [],
                              totals: SessionTotals(focusedSec: 600))
        try Ledger.closeStretch(ctx, record: rec, result: r, day: day, allowanceSec: 3600, now: t0 + 600)
        try Ledger.closeStretch(ctx, record: rec, result: r, day: day, allowanceSec: 3600, now: t0 + 700)
        #expect(try ctx.fetch(FetchDescriptor<PointEvent>()).count == 1)
    }

    /// Spec 2026-11-30 add time §3: no points for added time, though it counts in every total.
    @Test(arguments: [false, true]) func addedTimeEarnsNoPoints(recovered: Bool) throws {
        let ctx = try makeCtx(), p = project(ctx), cal = PeriodCalendar(timeZone: .current)
        let day = cal.dayInterval(containing: Date(timeIntervalSinceReferenceDate: 1_000_000)), t = day.start + 43200
        try Ledger.addTime(ctx, projectID: p.id, in: DateInterval(start: t - 3600, duration: 3600), taken: [], device: Ledger.mac, now: t)
        let r = try Ledger.openStretch(ctx, projectID: p.id, startedAt: t)
        if recovered {
            try Ledger.checkpoint(ctx, record: r, events: [], allowAdded: [], at: t + 60)
            #expect(try Ledger.recoverOrphans(ctx, now: t + 90) == [r.id])
        } else {
            let res = StretchResult(projectID: p.id, startedAt: t, endedAt: t + 60, end: .stopped, events: [], totals: sessionTotals(start: t, end: t + 60, events: []))
            try Ledger.closeStretch(ctx, record: r, result: res, day: day, allowanceSec: 3600, now: t + 60)
        }
        let points = try ctx.fetch(FetchDescriptor<PointEvent>())
        #expect(points.map(\.kind) == ["focus"] && points.map(\.delta) == [1])
        #expect(Ledger.summaries(ctx, since: day.start).reduce(0) { $0 + $1.focusedSec } == 3660)
    }

    @Test func anEditOfAddedTimeIsWholeOrNotAtAll() throws {
        struct Full: Error {}
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stint-\(UUID()).store"), t = Date(timeIntervalSinceReferenceDate: 1_000_000)
        func box(_ saves: Bool) throws -> ModelContainer {
            try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(url: url, allowsSave: saves))
        }
        let k = try box(true), ctx = ModelContext(k), p = project(ctx)
        ctx.autosaveEnabled = false
        let r = try #require(try Ledger.addTime(ctx, projectID: p.id, in: DateInterval(start: t, duration: 3600), taken: [], device: Ledger.mac, now: t).first)
        p.name = "Halden" // unsaved, and not the edit's to undo
        #expect(throws: Full.self) {
            try Ledger.whole(ctx) { c in
                #expect(try c.fetch(FetchDescriptor<Project>()).map(\.name) == ["Halden"]) // saved before the edit begins
                c.insert(Project(name: "New"))
                for r in Ledger.addedRows(c) { r.endedAt = r.startedAt }
                throw Full()
            }
        }
        #expect(p.name == "Halden" && r.endedAt == t + 3600 && !ctx.hasChanges)
        #expect(try ctx.fetchCount(FetchDescriptor<Project>()) == 1)
        try Ledger.whole(ctx) { try Ledger.removeAdded($0, r, device: Ledger.mac, now: t) } // `r` is held in another context
        #expect(r.endedAt == t && r.focusedSec == 0) // brought up to date
        let full = try box(false), stuck = ModelContext(full)
        stuck.autosaveEnabled = false
        stuck.insert(Project(name: "Pending"))
        var begun = false
        #expect(throws: (any Error).self) { try Ledger.whole(stuck) { _ in begun = true } }
        #expect(!begun && stuck.insertedModelsArray.count == 1)
        withExtendedLifetime((k, full)) {}
    }
}
