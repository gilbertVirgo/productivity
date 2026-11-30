import Foundation
import Testing
import AuthenticationServices
import SwiftData
import Core
import StintData
@testable import Stint

@MainActor @Suite struct PhoneSyncTests {
    static var containers: [ModelContainer] = [] // a context doesn't retain its container; a freed one falls back to the host app's on-disk store
    func ctx() throws -> ModelContext {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.containers.append(c)
        return c.mainContext
    }
    func defaults() -> UserDefaults { UserDefaults(suiteName: "phone-\(UUID())")! }

    @Test func unconfiguredStaysSignedOut() throws {
        let s = PhoneSync(context: try ctx(), defaults: defaults(), info: [:])
        #expect(!s.configured && s.state == .signedOut)
    }

    @Test func wipeEmptiesStoreAndSyncKeys() throws {
        let c = try ctx(), d = defaults()
        let p = Project(name: "Northwind"); c.insert(p)
        let t = TaskItem(title: "Ship"); c.insert(t); t.project = p
        c.insert(PointEvent(at: .now, delta: 5, kind: "focus", refID: nil, note: ""))
        try c.save()
        d.set(1.0, forKey: "sync.watermark.project"); d.set(1.0, forKey: "profileUpdatedAt")
        d.set(UUID().uuidString, forKey: PhoneSync.deviceIDKey) // the next account gets its own device row
        try PhoneSync.wipe(c, defaults: d)
        #expect(try c.fetchCount(FetchDescriptor<Project>()) == 0)
        #expect(try c.fetchCount(FetchDescriptor<TaskItem>()) == 0)
        #expect(try c.fetchCount(FetchDescriptor<PointEvent>()) == 0)
        #expect(d.object(forKey: "sync.watermark.project") == nil && d.object(forKey: "profileUpdatedAt") == nil)
        #expect(d.object(forKey: PhoneSync.deviceIDKey) == nil)
    }

    @Test func applyCountsLiveSessionAndPoints() throws {
        let c = try ctx()
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: .now)!
        let p = Project(name: "Northwind"); p.dailyHoursGoal = 1; p.dailyGoalDays = [1, 2, 3, 4, 5, 6, 7]; c.insert(p)
        c.insert(PointEvent(at: noon.addingTimeInterval(-60), delta: 5, kind: "focus", refID: nil, note: ""))
        try c.save()
        let s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let closed = SessionTotalsRow(sessionID: UUID(), projectID: p.id, startedAt: noon.addingTimeInterval(-7200),
                                      endedAt: noon.addingTimeInterval(-6000), focusedSec: 1200, breakSec: 0)
        let run = RunningSession(id: UUID(), projectID: p.id, firstTaskID: nil,
                                 startedAt: noon.addingTimeInterval(-600), lastSeen: noon, events: [])
        s.apply(week: [closed], running: run, now: noon)
        let line = try #require(s.snapshot?.lines.first)
        #expect(line.todayFocusedSec == 1800 && line.dailyGoalSec == 3600)
        #expect(s.snapshot?.pointsToday == 5 + 10) // ledger + 10 provisional focused minutes
        #expect(s.running == run)
        let day = s.dayLine([], now: noon)
        #expect(day.focusedSec == 1800 && day.stretches.map(\.colorHex) == [p.colorHex, p.colorHex])
        // A break event in a closed session cuts its stretch.
        s.apply(week: [closed], running: nil, events: [SessionEventRow(id: UUID(), userID: UUID(), sessionID: closed.sessionID,
                                                                       at: noon.addingTimeInterval(-6600), type: "break_start")], now: noon)
        #expect(s.dayLine([], now: noon).focusedSec == 600)
        #expect(PhoneSync.rev(day) != PhoneSync.rev(s.dayLine([], now: noon)))
    }

    @Test func unsyncedCountsDirtyTasksAndPointsOnly() throws {
        let c = try ctx()
        let p = Project(name: "Northwind"); c.insert(p) // dirty, but not the phone's to edit
        let dirty = TaskItem(title: "A"); c.insert(dirty); dirty.project = p
        let clean = TaskItem(title: "B"); c.insert(clean); clean.project = p; clean.syncedAt = clean.updatedAt
        let pe = PointEvent(at: .now, delta: 5, kind: "focus", refID: nil, note: ""); c.insert(pe)
        let pc = PointEvent(at: .now, delta: 5, kind: "focus", refID: nil, note: ""); c.insert(pc); pc.syncedAt = pc.updatedAt
        try c.save()
        #expect(PhoneSync.unsyncedCount(c) == 2)
    }

    // MARK: recording without the Mac

    /// Today at noon, so nothing crosses midnight.
    var noon: Date { Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: .now)! }
    func mac(_ pid: UUID, _ from: Date, seen: Date, _ events: [SessionEvent] = []) -> RunningSession {
        RunningSession(id: UUID(), projectID: pid, firstTaskID: nil, startedAt: from, lastSeen: seen, events: events)
    }

    @Test func recordsWithNoServerAtAll() async throws {
        let c = try ctx(), d = defaults(), p = Project(name: "Northwind"), q = Project(name: "Halden")
        c.insert(p); c.insert(q); try c.save()
        let s = PhoneSync(context: c, defaults: d, info: [:])
        await s.record(.switchTo(projectID: p.id), at: noon)
        #expect(s.running?.projectID == p.id && s.running?.onPhone == true && s.isRecording && s.running?.isStale(at: noon + 80000) == false)
        await s.record(.breakStart, at: noon + 600); #expect(s.running?.onBreak == true)
        await s.record(.breakEnd, at: noon + 900); #expect(s.running?.onBreak == false)
        await s.record(.switchTo(projectID: q.id), at: noon + 1200)
        // Killed and started again: the store is all there is.
        let again = PhoneSync(context: c, defaults: d, info: [:])
        again.rebuild(now: noon + 1800)
        #expect(again.running?.projectID == q.id && again.dayLine([], now: noon + 1800).focusedSec == 900 + 600)
        let week = again.snapshot?.lines.reduce(into: [:]) { $0[$1.name] = $1.weekFocusedSec }
        #expect(week == ["Northwind": 900, "Halden": 600])
        await again.record(.stop, at: noon + 1800)
        #expect(again.running == nil && PhoneSync.unsyncedCount(c) >= 2)
    }

    @Test func theFeedSurvivesARelaunch() throws {
        let c = try ctx(), d = defaults(), p = Project(name: "Northwind"); c.insert(p); try c.save()
        let row = SessionTotalsRow(sessionID: UUID(), projectID: p.id, startedAt: noon - 3600, endedAt: noon - 1800, focusedSec: 1800, breakSec: 0)
        PhoneSync(context: c, defaults: d, info: [:]).apply(week: [row], running: nil, now: noon)
        let again = PhoneSync(context: c, defaults: d, info: [:])
        again.rebuild(now: noon)
        #expect(again.snapshot?.todayFocusedSec == 1800 && again.dayLine([], now: noon).focusedSec == 1800)
    }

    @Test func anOwnStintTakesOverFromAQuietMac() async throws {
        let c = try ctx(), p = Project(name: "Northwind"), q = Project(name: "Halden"); c.insert(p); c.insert(q); try c.save()
        let s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let m = mac(p.id, noon - 3600, seen: noon - 1800) // last heard of half an hour ago
        s.apply(week: [], running: m, now: noon)
        #expect(s.running?.id == m.id && !PhoneSync.macAnswers(m, now: noon))
        await s.record(.switchTo(projectID: q.id), at: noon)
        s.rebuild(now: noon + 600)
        #expect(s.running?.projectID == q.id)
        #expect(s.dayLine([], now: noon + 600).focusedSec == 1800 + 600) // the Mac's up to its last word, then ours
        await s.record(.stop, at: noon + 600)
        s.rebuild(now: noon + 1200)
        #expect(s.running == nil && s.dayLine([], now: noon + 1200).focusedSec == 2400) // the Mac's doesn't come back
    }

    @Test func stoppingAMacThatIsAsleep() async throws {
        let c = try ctx(), p = Project(name: "Northwind"); c.insert(p); try c.save()
        let s = PhoneSync(context: c, defaults: defaults(), info: [:])
        s.apply(week: [], running: mac(p.id, noon - 3600, seen: noon - 1800), now: noon)
        await s.record(.stop, at: noon)
        s.rebuild(now: noon + 60)
        #expect(s.running == nil && !s.isRecording)
        let marker = try #require(Ledger.records(c, device: Ledger.phone, since: .distantPast).first)
        #expect(marker.startedAt == noon && marker.endedAt == noon && marker.isDirty)
    }

    @Test func onlyAMacThatIsInUseIsAsked() {
        let t = noon, p = UUID()
        #expect(PhoneSync.macAnswers(mac(p, t - 60, seen: t - 5), now: t))
        #expect(!PhoneSync.macAnswers(mac(p, t - 600, seen: t - 300), now: t))
        #expect(!PhoneSync.macAnswers(mac(p, t - 600, seen: t, [SessionEvent(.idleStart, at: t - 300)]), now: t))
        #expect(!PhoneSync.macAnswers(mac(p, t - 600, seen: t, [SessionEvent(.breakStart, at: t - 400), SessionEvent(.idleStart, at: t - 300)]), now: t))
    }

    @Test func anActionTheAppDiedOn() throws {
        let c = try ctx(), p = Project(name: "Northwind"); c.insert(p); try c.save()
        let s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let m = mac(p.id, noon - 3600, seen: noon)
        func act(_ kind: String, sent: Bool) -> PhoneSync.Pending { .init(id: UUID(), kind: kind, payload: [:], at: noon, mac: m, sent: sent) }
        // The Mac may have done this one and more since: it mustn't be done again here.
        s.pending = act("break_start", sent: true)
        s.replayUnsent(); #expect(s.pending != nil && PhoneLedger.open(c) == nil)
        s.dropPending(); #expect(s.pending == nil && PhoneLedger.open(c) == nil)
        // This one never left the phone.
        s.pending = act("break_start", sent: false)
        s.replayUnsent(); #expect(s.pending == nil && PhoneLedger.open(c)?.startedAt == noon)
    }

    @Test func midnightEndsItOnScreenToo() async throws {
        let c = try ctx(), p = Project(name: "Northwind"); c.insert(p); try c.save()
        let s = PhoneSync(context: c, defaults: defaults(), info: [:])
        await s.record(.switchTo(projectID: p.id), at: noon)
        s.rebuild(now: noon + 86400)
        #expect(s.running == nil && Ledger.records(c, device: Ledger.phone, since: .distantPast).first?.focusedSec == 43200)
    }

    @Test func remindsAfterTwoHoursOfOwnWork() {
        let t = noon, r = RunningSession(id: UUID(), projectID: UUID(), firstTaskID: nil, startedAt: t, lastSeen: t, events: [], device: Ledger.phone)
        #expect(StintReminder.due(r, still: nil) == t + 7200)
        #expect(StintReminder.due(r, still: t + 7300) == t + 14500)
        #expect(StintReminder.due(r, still: t - 9000) == t + 7200) // from an earlier stint
        var b = r; b.events = [SessionEvent(.breakStart, at: t + 60)]
        #expect(StintReminder.due(b, still: nil) == nil)
        b.events.append(SessionEvent(.breakEnd, at: t + 120))
        #expect(StintReminder.due(b, still: nil) == t + 7320)
        #expect(StintReminder.due(mac(UUID(), t, seen: t), still: nil) == nil && StintReminder.due(nil, still: nil) == nil)
    }
}
