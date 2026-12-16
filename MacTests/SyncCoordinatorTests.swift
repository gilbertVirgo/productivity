import Foundation
import Testing
import SwiftData
import StintData
@testable import Stint

@MainActor @Suite struct SyncCoordinatorTests {
    func make() throws -> (AppState, Project, ModelContainer) {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let p = Project(name: "Northwind")
        c.mainContext.insert(p)
        try c.mainContext.save()
        return (AppState(context: c.mainContext), p, c)
    }

    /// The test host's own coordinator would resume a stored sign-in and pull into the app's store mid-run.
    @Test func theTestHostDoesNotSync() throws {
        let (app, _, keep) = try make(); defer { withExtendedLifetime(keep) {} }
        #expect(!SyncCoordinator(app: app, context: keep.mainContext).configured)
        #expect(SyncCoordinator.syncs(env: [:]) && !SyncCoordinator.syncs(env: ["XCTestConfigurationFilePath": "/x"]))
    }

    @Test func switchStopAndBreakCommands() throws {
        let (app, p, keep) = try make(); defer { withExtendedLifetime(keep) {} }
        #expect(!SyncCoordinator.perform(.stop, on: app))
        #expect(!SyncCoordinator.perform(.breakStart, on: app))
        #expect(SyncCoordinator.perform(.switchTo(taskID: app.groupTask(p).id), on: app))
        #expect(app.isTracking && app.tracker.currentID == p.id)
        #expect(SyncCoordinator.perform(.switchTo(taskID: app.groupTask(p).id), on: app)) // already current: accepted, no-op
        #expect(SyncCoordinator.perform(.breakStart, on: app) && app.tracker.onBreak)
        #expect(!SyncCoordinator.perform(.breakEnd, on: app, attended: false) && app.tracker.onBreak) // nobody here: the phone records
        #expect(!SyncCoordinator.perform(.switchTo(taskID: app.groupTask(p).id), on: app, attended: false) && app.tracker.currentID == p.id)
        #expect(SyncCoordinator.perform(.breakEnd, on: app) && !app.tracker.onBreak)
        let record = try #require(app.record)
        #expect(SyncCoordinator.perform(.stop, on: app))
        #expect(!app.isTracking && record.endKind == "stopped")
        #expect(!SyncCoordinator.perform(.switchTo(taskID: UUID()), on: app))
        #expect(!SyncCoordinator.perform(.legacy, on: app))
        p.archivedAt = .now
        #expect(!SyncCoordinator.perform(.switchTo(taskID: app.groupTask(p).id), on: app))
    }

    @Test func dispositionProtocol() {
        #expect(SyncCoordinator.disposition(age: 2, rejected: false) == .act)
        #expect(SyncCoordinator.disposition(age: 10, rejected: false) == .act)
        #expect(SyncCoordinator.disposition(age: 11, rejected: false) == .rejectTooLate)
        #expect(SyncCoordinator.disposition(age: 30, rejected: true) == .leave)
        #expect(SyncCoordinator.disposition(age: 86401, rejected: true) == .cleanup)
    }

    @Test func ownerCheckCases() {
        let id = UUID()
        #expect(ownerCheck(stored: nil, current: id) == .claim)
        #expect(ownerCheck(stored: id.uuidString, current: id) == .ok)
        #expect(ownerCheck(stored: UUID().uuidString, current: id) == .mismatch)
    }

    @Test func resetSyncStateMakesEverythingDirty() throws {
        let (_, p, keep) = try make()
        let ctx = keep.mainContext
        p.syncedAt = .now.addingTimeInterval(60)
        let t = Treat(name: "Coffee", cost: 5); t.syncedAt = .now.addingTimeInterval(60); ctx.insert(t)
        ctx.insert(Tombstone(table: "task", rowID: UUID()))
        let m = TimeMove(fromProject: p.id, toProject: UUID(), startedAt: .now - 60, endedAt: .now, createdAt: .now)
        m.syncedAt = .now.addingTimeInterval(60); ctx.insert(m)
        try ctx.save()
        let d = UserDefaults(suiteName: "reset-\(UUID())")!
        d.set(1.0, forKey: "sync.watermark.project"); d.set(2.0, forKey: "profileUpdatedAt")
        #expect(!p.isDirty && !m.isDirty)
        try SyncCoordinator.resetSyncState(ctx, defaults: d)
        #expect(p.isDirty && t.isDirty && m.isDirty)
        #expect(d.object(forKey: "sync.watermark.project") == nil && d.object(forKey: "profileUpdatedAt") == nil)
        #expect(try ctx.fetch(FetchDescriptor<Tombstone>()).isEmpty)
    }

    @Test func rejectionReasons() {
        #expect(SyncCoordinator.rejectionReason(.legacy, isTracking: false) == "Update Stint on your phone.")
        #expect(SyncCoordinator.rejectionReason(.switchTo(taskID: UUID()), isTracking: false) == "Your Mac doesn't have that task, or its group is archived. If you just created it, try again in a minute.")
        #expect(SyncCoordinator.rejectionReason(.stop, isTracking: false) == "Your Mac isn't tracking anything.")
        #expect(SyncCoordinator.rejectionReason(nil, isTracking: false) == "Your Mac couldn't read that request. Update Stint on both devices.")
    }
}
