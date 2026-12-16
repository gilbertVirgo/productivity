import Foundation
import Testing
import AuthenticationServices
import SwiftData
import SwiftUI
import Core
import StintData
import Supabase
@testable import Stint

/// It is between 14:00 and 15:00 in the tests' own time zone, whenever they run: hours of today are always behind.
private let afternoon: Void = {
    let h = 14 - Int(Date.now.timeIntervalSince1970) % 86400 / 3600
    setenv("TZ", "Etc/GMT\(h > 0 ? "-" : "+")\(abs(h))", 1); tzset(); NSTimeZone.resetSystemTimeZone()
}()

@MainActor @Suite struct PhoneSyncTests {
    static var containers: [ModelContainer] = [] // a context doesn't retain its container; a freed one falls back to the host app's on-disk store
    func ctx() throws -> ModelContext {
        _ = afternoon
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
        let tp = TaskItem(title: "Draft"), tq = TaskItem(title: "")
        c.insert(p); c.insert(q); c.insert(tp); c.insert(tq); tp.project = p; tq.project = q; try c.save()
        let s = PhoneSync(context: c, defaults: d, info: [:])
        await s.record(.switchTo(taskID: tp.id), at: noon)
        #expect(s.running?.firstTaskID == tp.id && s.running?.projectID == nil && s.running?.onPhone == true && s.isRecording && s.running?.isStale(at: noon + 80000) == false)
        await s.record(.breakStart, at: noon + 600); #expect(s.running?.onBreak == true)
        await s.record(.breakEnd, at: noon + 900); #expect(s.running?.onBreak == false)
        await s.record(.switchTo(taskID: tq.id), at: noon + 1200)
        // Killed and started again: the store is all there is.
        let again = PhoneSync(context: c, defaults: d, info: [:])
        again.rebuild(now: noon + 1800)
        #expect(again.running?.firstTaskID == tq.id && again.dayLine([], now: noon + 1800).focusedSec == 900 + 600)
        let week = again.snapshot?.lines.reduce(into: [:]) { $0[$1.name] = $1.weekFocusedSec }
        #expect(week == ["Northwind": 900, "Halden": 600]) // counted for each task's group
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
        await s.record(.switchTo(taskID: q.id), at: noon)
        s.rebuild(now: noon + 600)
        #expect(s.running?.firstTaskID == q.id)
        #expect(s.dayLine([], now: noon + 600).focusedSec == 3600 + 600) // the Mac's up to ours, as the merge ends it (spec §4), then ours
        await s.record(.stop, at: noon + 600)
        s.rebuild(now: noon + 1200)
        #expect(s.running == nil && s.dayLine([], now: noon + 1200).focusedSec == 4200) // the Mac's doesn't come back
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
        await s.record(.switchTo(taskID: p.id), at: noon)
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

    // MARK: added time (spec 2026-11-30 add time)

    func row(_ r: SessionRecord, _ end: Date? = nil) -> SessionTotalsRow {
        let e = end ?? r.endedAt!
        return SessionTotalsRow(sessionID: r.id, projectID: r.projectID, startedAt: r.startedAt, endedAt: e,
                                focusedSec: Int(e.timeIntervalSince(r.startedAt)), breakSec: 0)
    }
    func macRow(_ pid: UUID, _ from: Date, _ to: Date) -> SessionTotalsRow {
        SessionTotalsRow(sessionID: UUID(), projectID: pid, startedAt: from, endedAt: to, focusedSec: Int(to.timeIntervalSince(from)), breakSec: 0)
    }
    @discardableResult
    func added(_ c: ModelContext, _ pid: UUID, _ from: Date, _ to: Date, device: String = Ledger.phone) throws -> SessionRecord {
        try #require(try Ledger.addTime(c, projectID: pid, in: DateInterval(start: from, end: to), taken: [], device: device, now: noon).first)
    }
    @discardableResult
    func own(_ c: ModelContext, _ pid: UUID, _ from: Date, _ to: Date?) throws -> SessionRecord {
        let r = SessionRecord(projectID: pid, firstTaskID: nil, plannedMin: 0, startedAt: from, allowData: Data("[]".utf8))
        r.device = Ledger.phone; r.endedAt = to
        if let to { r.endKind = StretchEnd.stopped.rawValue; r.setTotals(sessionTotals(start: from, end: to, events: [])) }
        c.insert(r); try c.save()
        return r
    }
    func project(_ c: ModelContext) throws -> Project {
        let p = Project(name: "Northwind"); p.dailyHoursGoal = 1; p.dailyGoalDays = [1, 2, 3, 4, 5, 6, 7]; c.insert(p)
        try c.save()
        return p
    }
    /// A store that can be read and edited but never saved.
    func unsavable(_ seed: (ModelContext) throws -> Void) throws -> ModelContext {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stint-\(UUID()).store")
        let w = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(url: url))
        try seed(w.mainContext); try w.mainContext.save()
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(url: url, allowsSave: false))
        Self.containers += [w, c]
        c.mainContext.autosaveEnabled = false
        return c.mainContext
    }

    @Test(arguments: [Ledger.phone, Ledger.mac]) func addedTimeCountsOnceAndTakesNothing(madeOn: String) throws {
        let c = try ctx(), p = try project(c)
        let s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let r = try added(c, p.id, noon - 7200, noon - 3600, device: madeOn)
        // The server's totals list the row as well: it must not count twice.
        let run = mac(p.id, noon - 3600, seen: noon)
        s.apply(week: [row(r)], running: run, now: noon)
        #expect(s.snapshot?.lines.first?.todayFocusedSec == 7200)
        #expect(s.dayLine([], now: noon).focusedSec == 7200)
        #expect(s.lead == 3600)
        #expect(s.settleOthers.map(\.id) == [run.id]) // the row is never a Mac stint to yield to
        #expect(PhoneSync.unsyncedCount(c) == 1)
        #expect(s.taken(now: noon).map(\.span) == [DateInterval(start: noon - 3600, end: noon), DateInterval(start: noon - 7200, end: noon - 3600)])
    }

    @Test func unsyncedCountsAddedTimeUntilItIsPushed() throws {
        let c = try ctx(), p = try project(c)
        let r = try added(c, p.id, noon - 7200, noon - 3600), q = try added(c, p.id, noon - 10800, noon - 7200)
        #expect(PhoneSync.unsyncedCount(c) == 2)
        r.syncedAt = r.updatedAt; q.syncedAt = q.updatedAt
        #expect(PhoneSync.unsyncedCount(c) == 0)
        try Ledger.removeAdded(c, r, device: Ledger.phone, now: noon) // a removal still has to reach the server
        #expect(PhoneSync.unsyncedCount(c) == 1)
    }

    @Test func aQuietMacOccupiesUpToNow() throws {
        let s = PhoneSync(context: try ctx(), defaults: defaults(), info: [:]), now = Date.now, p = UUID()
        s.apply(week: [], running: mac(p, now - 7200, seen: now - 3600), now: now)
        #expect(s.taken(now: now) == [Taken(projectID: p, span: DateInterval(start: now - 7200, end: now), seen: now - 3600)])
    }

    /// Lid closed at 11:00, not stopped (spec §2, §4): the form says to stop it first, and nothing after its start is added until
    /// the phone has stopped it. Then what comes after the Stop is free.
    @Test func aQuietMacIsStoppedFirst() throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:]), run = mac(p.id, noon - 7200, seen: noon - 3600)
        s.apply(week: [], running: run, now: noon)
        func check(_ a: TimeInterval, _ b: TimeInterval, at now: Date = noon) -> AddTimeCheck {
            .make(from: noon + a, to: noon + b, taken: s.taken(now: now), now: now) { _ in p.name }
        }
        let stop = "\(p.name) is still running on your Mac. Stop it first."
        #expect(check(-9000, -7200).sec == 1800 && check(-9000, -7200).problem == nil) // before it began
        #expect(check(-7200, -3600).problem == "All of this time is already recorded.")
        #expect(check(-9000, -1800).problem == stop && check(-1800, -600).problem == stop)
        // The prefill: not after its start, and before it only between stints.
        func gap(_ more: [DateInterval]) -> DateInterval? { latestGap(in: AddTimeForm.span(of: noon), occupied: s.taken(now: noon).map(\.span) + more, now: noon) }
        #expect(gap([]) == nil && gap([DateInterval(start: noon - 10800, end: noon - 9000)]) == DateInterval(start: noon - 9000, end: noon - 7200))
        #expect(s.addTime(p.id, DateInterval(start: noon - 1800, end: noon - 600)) && Ledger.addedRows(c).isEmpty)
        // Stopped here at 12:00.
        #expect(try PhoneLedger.act(c, .stop, over: run, now: noon, calendar: PeriodCalendar(timeZone: .current)))
        s.rebuild(now: noon + 1800)
        #expect(check(-1800, -600, at: noon + 1800).problem == "All of this time is already recorded.") // the Mac's, once it wakes
        #expect(check(600, 1200, at: noon + 1800).problem == nil && check(600, 1200, at: noon + 1800).sec == 600)
    }

    @Test func aTakenOverMacOccupiesUpToTheTakeover() throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        try own(c, p.id, noon - 3600, noon - 1800)
        s.apply(week: [], running: mac(p.id, noon - 7200, seen: noon), now: noon)
        #expect(s.taken(now: noon).map(\.span) == [DateInterval(start: noon - 3600, end: noon - 1800), DateInterval(start: noon - 7200, end: noon - 3600)])
    }

    @Test func addsWhatIsFreeAndRemovesIt() throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        try own(c, p.id, noon - 5400, noon - 4500)
        s.apply(week: [macRow(p.id, noon - 2700, noon - 1800)], running: nil, now: noon)
        #expect(s.addTime(p.id, DateInterval(start: noon - 7200, end: noon)))
        let free = Ledger.addedRows(c)
        #expect(free.map(\.startedAt) == [noon - 7200, noon - 4500, noon - 1800] && free.map(\.endedAt) == [noon - 5400, noon - 2700, noon])
        #expect(free.allSatisfy { Int64(($0.updatedAt.timeIntervalSince1970 * 1000).rounded()) & 1 == 1 }) // stamped as the phone's
        s.rebuild(now: noon); #expect(s.snapshot?.todayFocusedSec == 7200)
        #expect(s.removeAdded(free[0]))
        s.rebuild(now: noon); #expect(s.snapshot?.todayFocusedSec == 5400 && Ledger.addedRows(c).count == 2)
        #expect(!c.hasChanges)
    }

    /// Stale totals, or the feed kept from before, still list a row that was removed here: at its old length, or as what would read as a Stop.
    @Test(arguments: [1800.0, 0]) func removedTimeIsNeverTheMacs(listed: TimeInterval) throws {
        let c = try ctx(), d = defaults(), p = try project(c)
        let r = try added(c, p.id, noon - 5400, noon - 3600)
        let stale = row(r, r.startedAt + listed)
        let s = PhoneSync(context: c, defaults: d, info: [:])
        s.apply(week: [stale], running: nil, now: noon)
        #expect(s.removeAdded(r))
        let mine = try own(c, p.id, noon - 7200, noon - 1800), open = try own(c, p.id, noon - 1800, nil)
        func check(_ s: PhoneSync) {
            #expect(s.settleOthers.isEmpty)
            #expect(s.snapshot?.todayFocusedSec == 7200 && s.dayLine([], now: noon).focusedSec == 7200)
            #expect(s.taken(now: noon).map(\.span) == [DateInterval(start: noon - 7200, end: noon - 1800), DateInterval(start: noon - 1800, end: noon)])
        }
        s.rebuild(now: noon); check(s)
        let again = PhoneSync(context: c, defaults: d, info: [:]) // the cached feed
        again.rebuild(now: noon); check(again)
        #expect(try again.take([stale], running: nil, events: [], now: noon) == false) // and the next totals, read before the server heard
        check(again)
        #expect(mine.endedAt == noon - 1800 && open.endedAt == nil)
    }

    @Test func addedTimeInsideAPhoneStintDoesNotCutIt() throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let mine = try own(c, p.id, noon - 7200, noon - 1800)
        let r = try added(c, p.id, noon - 5400, noon - 3600) // made on the Mac before this stint reached it
        #expect(try s.take([row(r)], running: nil, events: [], now: noon))
        #expect(mine.endedAt == noon - 1800 && Ledger.addedRows(c).isEmpty) // the added row gives way, not the stint
        #expect(s.snapshot?.todayFocusedSec == 5400)
    }

    @Test func trimsAfterTheMergeAndThenSettlesDown() throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let mine = try own(c, p.id, noon - 7200, nil) // left running; the Mac took over and stopped
        let r = try added(c, p.id, noon - 2400, noon - 300)
        let rows = [macRow(p.id, noon - 3600, noon - 1800)]
        #expect(try s.take(rows, running: nil, events: [], now: noon))
        #expect(mine.endedAt == noon - 3600)
        #expect(r.startedAt == noon - 1800 && r.endedAt == noon - 300 && r.isDirty) // not taken by a stint that had already been cut
        // Pushed, listed by the next totals, and that's the end of it.
        let stamp = r.updatedAt
        r.syncedAt = stamp; try c.save()
        for i in 1...3 { #expect(try s.take(rows + [row(r)], running: nil, events: [], now: noon + Double(i)) == false) }
        #expect(r.updatedAt == stamp && !r.isDirty)
    }

    @Test func aRunningMacTrimsOnce() throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let r = try added(c, p.id, noon - 3600, noon - 600), run = mac(p.id, noon - 1800, seen: noon)
        #expect(try s.take([], running: run, events: [], now: noon))
        #expect(r.endedAt == noon - 1800 && s.lead == 1800)
        var later = run; later.lastSeen = noon + 60
        #expect(try s.take([row(r)], running: later, events: [], now: noon + 60) == false)
    }

    /// The Mac pushes before it settles, so a row it is about to cut arrives whole. Added time that only such a row touches stays
    /// (C1b): closed by midnight when it wakes, or by hand before its first sync.
    @Test(arguments: [true, false]) func aMacRowAboutToBeCutTakesNothing(byMidnight: Bool) throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let h = 3600.0, t = noon // the Mac tracks from 9, lid closed at 10; the phone 10 to 11
        let run = mac(p.id, t - 3 * h, seen: t - 2 * h)
        try own(c, p.id, t - 2 * h, t - h)
        _ = try s.take([], running: run, events: [], now: t + 2 * h)
        let x = try #require(try Ledger.addTime(c, projectID: p.id, in: DateInterval(start: t + h, end: t + 2 * h), taken: s.taken(now: t + 2 * h).map(\.span), device: Ledger.phone, now: t + 2 * h).first)
        #expect(x.focusedSec == 3600)
        // Opened again: `splitAtMidnight` (or a Stop right away) closes it and pushes it as it was.
        func macRow(to end: Date) -> SessionTotalsRow {
            SessionTotalsRow(sessionID: run.id, projectID: p.id, startedAt: run.startedAt, endedAt: end, focusedSec: 3600, breakSec: 0)
        }
        let now = byMidnight ? t + 21 * h : t + 7 * h
        _ = try s.take([macRow(to: byMidnight ? t + 12 * h : t + 6.5 * h)], running: nil, events: [], now: now)
        #expect(x.focusedSec == 3600 && x.endedAt == t + 2 * h, "taken by the row the Mac is about to cut")
        _ = try s.take([macRow(to: t - 2 * h)], running: nil, events: [], now: now + 2)
        #expect(x.focusedSec == 3600 && Ledger.addedRows(c).map(\.id) == [x.id])
        #expect(s.taken(now: now + 2).filter { $0.span.start == run.startedAt }.map(\.span.end) == [t - 2 * h])
    }

    /// Nor does what midnight split off it, which the Mac cuts by what came before: still running, or closed by the next midnight.
    @Test func aMacRowSplitAtMidnightAndAboutToBeCutTakesNothing() throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let h = 3600.0, t = noon, day = t + 12 * h
        let run = mac(p.id, t - 3 * h, seen: t - 2 * h)
        try own(c, p.id, t - 2 * h, t - h)
        _ = try s.take([], running: run, events: [], now: day + 9 * h)
        let x = try #require(try Ledger.addTime(c, projectID: p.id, in: DateInterval(start: day + 7 * h, end: day + 8 * h), taken: s.taken(now: day + 9 * h).map(\.span), device: Ledger.phone, now: day + 9 * h).first)
        #expect(x.focusedSec == 3600)
        let first = SessionTotalsRow(sessionID: run.id, projectID: p.id, startedAt: run.startedAt, endedAt: day, focusedSec: 3600, breakSec: 0)
        _ = try s.take([first], running: mac(p.id, day, seen: day + 10 * h, [SessionEvent(.sleep, at: day)]), events: [], now: day + 10 * h)
        #expect(x.focusedSec == 3600, "taken by a stint that will turn out to be empty")
        var cut = first; cut.endedAt = t - 2 * h
        let second = macRow(p.id, day, day)
        _ = try s.take([cut, second], running: nil, events: [], now: day + 10 * h + 2)
        #expect(x.focusedSec == 3600 && Ledger.addedRows(c).map(\.id) == [x.id])
    }

    @Test func leadFollowsWhatIsShownAndAddsUpToTheSpan() async throws {
        let c = try ctx(), p = try project(c), q = Project(name: "Halden"); c.insert(q); try c.save()
        let s = PhoneSync(context: c, defaults: defaults(), info: [:])
        try added(c, p.id, noon - 5400, noon - 3600.4)
        let run = mac(p.id, noon - 3600.4, seen: noon)
        s.apply(week: [], running: run, now: noon)
        #expect(s.lead == 1799) // whole seconds from noon - 5400 to noon - 3601, where Core starts the stint
        #expect(run.totals(at: noon).focusedSec == 3601) // Core's whole-second rule floors the start
        #expect(LiveActivities.focusedSec(run, lead: s.lead, now: noon) == 3600 + 1800) // the true span
        #expect(LiveActivities.focusedSec(run, lead: 0, now: noon) == 3601)
        s.running = mac(q.id, noon, seen: noon); #expect(s.lead == 0) // as a switch shows it, before any rebuild
        s.running = run; #expect(s.lead > 0)
        s.running = nil; #expect(s.lead == 0)
        let x = run
        try Ledger.removeAdded(c, Ledger.addedRows(c)[0], device: Ledger.phone, now: noon)
        s.apply(week: [], running: x, now: noon); #expect(s.lead == 0)
    }

    // MARK: what the screens show (spec 2026-11-30 add time §2)

    @Test func sinceOpensTheStintThatRuns() throws {
        let c = try ctx(), p = try project(c), d = defaults()
        let s = PhoneSync(context: c, defaults: d, info: [:])
        #expect(s.earlier(at: noon) == nil && s.shownStart == nil)
        try added(c, p.id, noon - 5400.3, noon - 3600.4)
        let run = mac(p.id, noon - 3600.4, seen: noon), form = TimeForm.earlier(run.id)
        s.apply(week: [], running: run, now: noon)
        // Exactly where the added time begins. `lead` is whole seconds, so counting it back from the start is not.
        #expect(s.earlier(at: noon) == Earlier(id: run.id, taskID: nil, projectID: p.id, start: noon - 5400.3) && s.shownStart == noon - 5400.3)
        #expect(form.stands(s.earlier(at: noon)) && s.shownStart != run.startedAt - Double(s.lead) && s.addedRows.count == 1)
        #expect(EarlierCheck.make(start: noon - 5400.3, at: nil, taken: s.taken(now: noon)).before == nil)
        // A Mac not heard of for over 2 minutes.
        #expect(form.stands(s.earlier(at: noon + 120)) && !form.stands(s.earlier(at: noon + 121)) && TimeForm.add.stands(s.earlier(at: noon + 121)))
        var r = run
        r.events = [SessionEvent(.breakStart, at: noon - 60)]; s.running = r
        #expect(s.earlier(at: noon) == nil)
        for e in [SessionEventType.idleStart, .offtaskStart, .sleep] { // the same stint
            r.events = [SessionEvent(e, at: noon - 60)]; s.running = r
            #expect(form.stands(s.earlier(at: noon)))
        }
        // Another stint, of the same project too.
        s.running = mac(p.id, noon - 60, seen: noon)
        #expect(s.earlier(at: noon) != nil && !form.stands(s.earlier(at: noon)) && s.shownStart == noon - 60)
        s.running = nil
        #expect(s.earlier(at: noon) == nil && s.shownStart == nil)
    }

    @Test func sinceOpensNothingWhileTheMacIsAsked() throws {
        let c = try ctx(), p = try project(c), d = defaults()
        let s = PhoneSync(context: c, defaults: d, info: [:]), run = mac(p.id, noon - 3600, seen: noon)
        s.apply(week: [], running: run, now: noon)
        s.waiting = true
        #expect(s.earlier(at: noon) == nil)
        s.waiting = false
        #expect(s.earlier(at: noon)?.id == run.id)
        // iOS put us to sleep while asking: the Mac may have switched, and hasn't said.
        s.pending = .init(id: UUID(), kind: "switch", payload: [:], at: noon, mac: run, sent: true)
        #expect(s.earlier(at: noon) == nil)
        s.pending = nil
        #expect(s.earlier(at: noon)?.id == run.id)
    }

    @Test func aPhoneStintOpensWhateverItsStamp() async throws {
        let c = try ctx(), p = try project(c)
        let s = PhoneSync(context: c, defaults: defaults(), info: [:])
        await s.record(.switchTo(taskID: p.id), at: noon)
        let e = try #require(s.earlier(at: noon + 7200))
        #expect(e == Earlier(id: try #require(s.running).id, taskID: p.id, projectID: nil, start: noon))
        await s.record(.breakStart, at: noon + 600); #expect(s.earlier(at: noon + 600) == nil)
        await s.record(.breakEnd, at: noon + 700); #expect(s.earlier(at: noon + 700) == e)
        await s.record(.stop, at: noon + 800); #expect(s.earlier(at: noon + 800) == nil)
    }

    /// The dial's figure and "since": the added time and the stint as one. The figure stands still once the Mac is quiet.
    @Test func theDialLeadsWithWhatWasAdded() throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        #expect(s.dial(at: noon) == nil)
        s.running = mac(p.id, noon - 600, seen: noon)
        #expect(try #require(s.dial(at: noon)) == (600, "since \(clockText(noon - 600))"))
        try added(c, p.id, noon - 1800, noon - 600)
        s.apply(week: [], running: s.running, now: noon)
        #expect(try #require(s.dial(at: noon)) == (1800, "since \(clockText(noon - 1800))"))
        #expect(s.dial(at: noon + 120)?.sec == 1920 && s.dial(at: noon + 500)?.sec == 1800) // last seen at noon
        #expect(s.running?.totals(at: noon).focusedSec == 600 && s.snapshot?.todayFocusedSec == 1800) // counted once
    }

    /// What the sheet hands the forms.
    @Test func theFormsAreFilled() throws {
        let c = try ctx(), p = try project(c), gone = Project(name: "Halden"), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        gone.archivedAt = noon; c.insert(gone); try c.save()
        let now = Date.now, run = mac(p.id, now - 3600, seen: now)
        s.apply(week: [macRow(gone.id, now - 9000, now - 7200)], running: run, now: now)
        var closed = 0
        let form = AddTimeForm(s, projects: [gone, p]) { closed += 1 }
        #expect(form.projects.map(\.id) == [p.id] && form.trackedID == p.id)
        #expect(form.name(gone.id) == "Halden" && form.name(p.id) == "Northwind" && form.name(UUID()) == "Another group")
        #expect(form.taken().map(\.projectID).contains(gone.id) && form.taken().count == s.taken(now: .now).count && form.added().isEmpty)
        #expect(form.add(p.id, DateInterval(start: now - 6000, end: now - 4800)) && form.added().map(\.projectID) == [p.id] && form.taken().count == 3)
        #expect(form.remove(form.added()[0]) && form.added().isEmpty)
        form.close(); #expect(closed == 1)
        let e = try #require(s.earlier(at: now)), early = StartedEarlierForm(s, e, projects: [gone, p]) { closed += 10 }
        #expect(early.start == run.startedAt && early.name(gone.id) == "Halden" && early.taken().count == 2)
        #expect(early.add(DateInterval(start: now - 4200, end: now - 3600)) && s.addedRows.count == 1 && s.lead == 600)
        early.close(); #expect(closed == 11)
    }

    /// A form closes itself, not a sheet that has come up in its place.
    @Test func aFormClosesOnlyItself() {
        let a = UUID(), b = UUID()
        #expect(PhoneSheet.after(.add, .time(.add)) == nil && PhoneSheet.after(.earlier(a), .time(.earlier(a))) == nil)
        for up in [PhoneSheet.settings, .newProject, .time(.add), .time(.earlier(b))] { #expect(PhoneSheet.after(.earlier(a), up) == up) }
        #expect(PhoneSheet.after(.add, nil) == nil)
    }

    /// DESIGN.md: 44 pt to press. Measured on the row itself: in the list there is nothing between it and its neighbours.
    @Test func theAddTimeRowIsTallEnough() {
        for type in [DynamicTypeSize.xSmall, .large, .accessibility3] {
            let host = UIHostingController(rootView: AddTimeRow {}.dynamicTypeSize(type))
            #expect(host.sizeThatFits(in: CGSize(width: 370, height: 4000)).height >= 44, "\(type)")
        }
    }

    /// Stints opens as a sheet: the form shows today and asks for its Mac stints' events (R1).
    @Test func theStintsSheetShowsTheForm() async throws {
        let c = try ctx(), _ = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let w = UIWindow(windowScene: scene)
        w.rootViewController = UIHostingController(rootView: TimeSheet(form: .stints) {}.environment(s).modelContainer(c.container))
        w.isHidden = false
        defer { w.isHidden = true }
        try await Task.sleep(for: .milliseconds(500))
        #expect(s.stintsDay == Calendar.current.startOfDay(for: .now))
    }

    /// The Mac has switched when asked, and the feed hasn't heard of it: adding time doesn't put the old stint back on the dial.
    @Test func anEditKeepsWhatTheMacSwitchedTo() throws {
        let c = try ctx(), p = try project(c), q = Project(name: "Halden"), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        c.insert(q); try c.save()
        let now = Date.now, old = mac(p.id, now - 3600, seen: now), new = mac(q.id, now - 10, seen: now)
        s.apply(week: [], running: old, now: now)
        s.running = new // as `ask` does once the Mac has accepted
        #expect(s.addTime(q.id, DateInterval(start: now - 7200, end: now - 5400)))
        #expect(s.running == new && s.dial(at: now)?.sec == 10)
        #expect(s.dayLine([], now: now).focusedSec == 1800 + 3590 + 10) // the stint before it is still on the line
        s.running = nil; s.stopped = (old.id, now - 300) // and the same for Stop
        #expect(s.removeAdded(s.addedRows[0]) && s.running == nil && s.lead == 0)
        #expect(s.dayLine([], now: now + 600).focusedSec == 3300) // the old stint ends at the Stop, not now
        s.apply(week: [], running: new, now: now) // the refresh decides
        #expect(s.running == new)
    }

    /// The sheet itself: its own timer closes it, with nothing redrawn from outside.
    @Test(arguments: ["break", "asked", "quiet", "switch"]) func startedEarlierCloses(_ why: String) async throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        var run = mac(p.id, .now - 3600, seen: .now)
        if why == "quiet" { run.lastSeen = .now - 116 }
        s.running = run
        var earlier = 0, add = 0
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func times(_ w: UIWindow) -> Int {
            func walk(_ v: UIView) -> Int { (v is UIDatePicker ? 1 : 0) + v.subviews.reduce(0) { $0 + walk($1) } }
            return walk(w)
        }
        let windows = [TimeSheet(form: .earlier(run.id)) { earlier += 1 }, TimeSheet(form: .add) { add += 1 }].map {
            let w = UIWindow(windowScene: scene)
            w.rootViewController = UIHostingController(rootView: $0.environment(s).modelContainer(c.container))
            w.isHidden = false
            return w
        }
        defer { windows.forEach { $0.isHidden = true } }
        try await Task.sleep(for: .milliseconds(500))
        #expect(earlier == 0 && times(windows[0]) == 1)
        switch why {
        case "break": run.events = [SessionEvent(.breakStart, at: .now - 1)]; s.running = run
        case "asked": s.waiting = true
        case "switch": s.running = mac(p.id, .now, seen: .now) // the same project
        default: break // only time passes
        }
        for _ in 0..<100 where earlier == 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(earlier == 1 && add == 0)
        #expect(times(windows[0]) == 1) // it goes away as it was, not blank
    }

    // MARK: saves that fail

    @Test func aFailedAddOrRemoveLeavesNothingBehind() throws {
        let pid = UUID()
        let c = try unsavable { try self.added($0, pid, self.noon - 7200, self.noon - 3600) }
        let s = PhoneSync(context: c, defaults: defaults(), info: [:]), r = try #require(Ledger.addedRows(c).first), stamp = r.updatedAt
        #expect(!s.addTime(pid, DateInterval(start: noon - 1800, end: noon)))
        #expect(Ledger.addedRows(c).count == 1 && !c.hasChanges)
        #expect(!s.removeAdded(r))
        #expect(!c.hasChanges && r.endedAt == noon - 3600 && r.updatedAt == stamp && Ledger.addedRows(c).count == 1)
    }

    @Test func aFailedTrimIsUndoneAndTheRefreshGoesOn() throws {
        let pid = UUID()
        let c = try unsavable { c in
            let p = Project(name: "Northwind"); p.id = pid; c.insert(p)
            try self.added(c, pid, self.noon - 7200, self.noon - 1800)
        }
        let s = PhoneSync(context: c, defaults: defaults(), info: [:]), r = try #require(Ledger.addedRows(c).first), stamp = r.updatedAt
        // Splits the row: an edit and an insert, neither of which can be saved.
        let m = macRow(pid, noon - 5400, noon - 3600), run = mac(pid, noon - 60, seen: noon)
        #expect(try s.take([m], running: run, events: [], now: noon) == false) // nothing to tell, so no loop on a full disk
        #expect(!c.hasChanges && r.endedAt == noon - 1800 && r.updatedAt == stamp && Ledger.records(c, device: Ledger.added, since: .distantPast).count == 1)
        #expect(s.running == run && s.snapshot?.todayFocusedSec == 5400 + 1800 + 60) // the rest of the refresh happened
    }

    /// A project being typed into, a pull halfway: not this edit's to undo.
    @Test func undoingAFailedEditTakesNothingElseAlong() throws {
        let pid = UUID()
        let c = try unsavable { try self.added($0, pid, self.noon - 7200, self.noon - 1800) }
        let s = PhoneSync(context: c, defaults: defaults(), info: [:]), r = try #require(Ledger.addedRows(c).first)
        c.insert(Project(name: "Halden"))
        func there() throws -> Bool { try c.fetch(FetchDescriptor<Project>()).map(\.name) == ["Halden"] }
        #expect(!s.addTime(pid, DateInterval(start: noon - 1800, end: noon))); #expect(try there())
        #expect(!s.removeAdded(r)); #expect(try there())
        _ = try s.take([macRow(pid, noon - 5400, noon - 3600)], running: nil, events: [], now: noon); #expect(try there())
        #expect(Ledger.addedRows(c).map(\.endedAt) == [noon - 1800] && Ledger.addedRows(c).map(\.isDirty) == [true])
    }

    /// The same for a stint recorded on the phone: a Track that failed to save isn't written by the next save of anything else.
    @Test func aFailedRecordIsNotWrittenByTheNextSave() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stint-\(UUID()).store")
        let k = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(url: url)), c = k.mainContext
        Self.containers.append(k); c.autosaveEnabled = false
        let pid = UUID(), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        signal(SIGXFSZ, SIG_IGN)
        var l = rlimit(); getrlimit(RLIMIT_FSIZE, &l)
        var none = l; none.rlim_cur = 1
        setrlimit(RLIMIT_FSIZE, &none)
        await s.record(.switchTo(taskID: pid), at: noon) // nothing in it waits once the save has failed
        setrlimit(RLIMIT_FSIZE, &l)
        #expect(s.commandStatus == "Couldn’t save that on your iPhone. Try again.")
        c.insert(Project(name: "Halden")); try c.save() // no fetch first: iOS 27.2 writes a failed insert unless something was fetched
        let disk = ModelContext(try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(url: url)))
        #expect(Ledger.records(disk, device: Ledger.phone, since: .distantPast).isEmpty)
        #expect(try disk.fetch(FetchDescriptor<Project>()).map(\.name) == ["Halden"] && PhoneLedger.open(c) == nil)
    }

    /// The disk fills up, then has room again: what was reported as not saved must not turn up later.
    @Test func aFailedEditIsNotWrittenByTheNextSave() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stint-\(UUID()).store")
        let k = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(url: url)), c = k.mainContext
        Self.containers.append(k); c.autosaveEnabled = false
        let pid = UUID(), s = PhoneSync(context: c, defaults: defaults(), info: [:]), r = try added(c, pid, noon - 7200, noon - 1800)
        // No file may grow, so a save fails as on a full disk. For the whole process, so nothing is awaited.
        signal(SIGXFSZ, SIG_IGN)
        var l = rlimit(); getrlimit(RLIMIT_FSIZE, &l)
        var none = l; none.rlim_cur = 1
        setrlimit(RLIMIT_FSIZE, &none)
        let add = s.addTime(pid, DateInterval(start: noon - 1800, end: noon)), remove = s.removeAdded(r)
        let again = try? s.take([macRow(pid, noon - 5400, noon - 3600)], running: nil, events: [], now: noon)
        setrlimit(RLIMIT_FSIZE, &l)
        #expect(!add && !remove && again == false)
        r.focusedSec += 1; try c.save() // the row itself is written, with everything it holds
        let disk = ModelContext(try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(url: url)))
        let rows = Ledger.records(disk, device: Ledger.added, since: .distantPast)
        #expect(rows.map(\.endedAt) == [noon - 1800] && rows.map(\.focusedSec) == [5401])
        #expect(s.removeAdded(r) && r.endedAt == r.startedAt) // and the same edit works now, also in the row held here
    }
}

private final class MemoryStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    func store(key: String, value: Data) throws { lock.withLock { items[key] = value } }
    func retrieve(key: String) throws -> Data? { lock.withLock { items[key] } }
    func remove(key: String) throws { lock.withLock { items[key] = nil } }
}

/// Spec 2026-11-30 add time §7, "phone with totals and pull interleaved", on the local stack. `refresh` can't be paused between
/// its reads, so this makes the same engine calls in its order, with the Mac's edit in between, and hands them to the same `take`.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["STINT_SUPABASE_URL"] != nil))
struct PhoneSyncIntegrationTests {
    static var containers: [ModelContainer] = []
    func ctx() throws -> ModelContext {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.containers.append(c)
        return c.mainContext
    }
    func defaults() -> UserDefaults { UserDefaults(suiteName: "phone-int-\(UUID())")! }

    @Test func timeAddedOnTheMacBetweenTotalsAndPullCountsOnceAndCutsNothing() async throws {
        let env = ProcessInfo.processInfo.environment
        let client = SupabaseClient(
            supabaseURL: URL(string: env["STINT_SUPABASE_URL"]!)!, supabaseKey: env["STINT_SUPABASE_ANON_KEY"]!,
            options: .init(db: .init(encoder: SyncCoding.encoder, decoder: SyncCoding.decoder),
                           auth: .init(storage: MemoryStorage(), emitLocalSessionAsInitialSession: true)))
        let uid = try await client.auth.signUp(email: "phone-\(UUID())@test.local", password: UUID().uuidString).user.id
        let mac = try ctx(), phone = try ctx()
        let em = SyncEngine(client: client, context: mac, defaults: defaults())
        let ep = SyncEngine(client: client, context: phone, defaults: defaults(), pushesProfile: false, device: Ledger.phone)
        let p = Project(name: "Northwind"); mac.insert(p); try mac.save()
        try await em.push(userID: uid)
        try await ep.pull()
        let t = Date.now
        let stint = SessionRecord(projectID: p.id, firstTaskID: nil, plannedMin: 0, startedAt: t - 3600, allowData: Data("[]".utf8))
        stint.device = Ledger.phone; stint.endedAt = t - 1800; stint.endKind = StretchEnd.stopped.rawValue
        stint.setTotals(sessionTotals(start: t - 3600, end: t - 1800, events: []))
        phone.insert(stint); try phone.save()
        let s = PhoneSync(context: phone, defaults: defaults(), info: [:])
        func pass(between: () async throws -> Void = {}) async throws -> (rows: [SessionTotalsRow], changed: Bool) {
            try await ep.push(userID: uid)
            let rows = try await ep.sessionTotals(since: t - Ledger.settleWindow)
            try await between()
            try await ep.pull()
            let run = try await ep.runningSession(skipping: [stint.id])
            return (rows, try s.take(rows, running: run, events: [], now: .now))
        }

        // The Mac hasn't heard of the phone's stint, and adds time over it after the phone has read its totals.
        var made: SessionRecord?
        let first = try await pass {
            made = try #require(try Ledger.addTime(mac, projectID: p.id, in: DateInterval(start: t - 5400, end: t - 2400), taken: [], device: Ledger.mac, now: .now).first)
            try await em.push(userID: uid)
        }
        let id = try #require(made?.id)
        #expect(!first.rows.contains { $0.sessionID == id } && first.changed) // pulled, then trimmed off the stint
        // The wire keeps whole milliseconds: what came back through it differs from `t` by less than one.
        func near(_ a: Date?, _ b: Date) -> Bool { a.map { abs($0.timeIntervalSince(b)) < 0.001 } ?? false }
        func near(_ a: [DateInterval], _ b: [DateInterval]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { near($0.start, $1.start) && near($0.end, $1.end) } }
        func check() {
            #expect(near(stint.startedAt, t - 3600) && near(stint.endedAt, t - 1800) && stint.focusedSec == 1800)
            #expect(Ledger.records(phone, device: Ledger.phone, since: .distantPast).count == 1)
            #expect(near(s.taken(now: .now).map(\.span), [DateInterval(start: t - 3600, end: t - 1800), DateInterval(start: t - 5400, end: t - 3600)]))
            #expect(s.settleOthers.isEmpty)
        }
        check()

        // The next pass reads totals that list the row: still counted once, still nobody's stint.
        let second = try await pass()
        #expect(second.rows.contains { $0.sessionID == id } && second.rows.contains { $0.sessionID == stint.id } && !second.changed)
        check()
        if Calendar.current.isDate(t - 5400, inSameDayAs: t) { #expect(s.snapshot?.todayFocusedSec == 3600) }
        try await em.pull()
        #expect(Ledger.addedRows(mac).count == 1 && near(Ledger.addedRows(mac).first?.endedAt, t - 3600)) // and the Mac has the trim
        try await client.auth.signOut()
    }
}

// MARK: change the project of recorded time (spec 2026-12-01)

extension PhoneSyncTests {
    func freelance(_ c: ModelContext) throws -> Project {
        let f = Project(name: "Freelance"); c.insert(f); try c.save()
        return f
    }
    func move(_ c: ModelContext, _ from: UUID, _ to: UUID, _ a: Date, _ b: Date) throws {
        c.insert(TimeMove(fromProject: from, toProject: to, startedAt: a, endedAt: b, createdAt: noon)); try c.save()
    }
    func line(_ s: PhoneSync, _ p: Project) -> WidgetSnapshot.Line? { s.snapshot?.lines.first { $0.id == p.id } }

    /// R1: a whole move needs no events, the totals row carries it.
    @Test func aMacStintMovedWholeCountsForTheOtherProject() throws {
        let c = try ctx(), p = try project(c), f = try freelance(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        try move(c, p.id, f.id, noon - 7200, noon - 3600)
        _ = try s.take([macRow(p.id, noon - 7200, noon - 3600)], running: nil, events: [], read: [], now: noon)
        #expect(line(s, f)?.weekFocusedSec == 3600 && line(s, f)?.todayFocusedSec == 3600)
        #expect(line(s, p)?.weekFocusedSec == 0)
    }

    /// R1: a part move without the stint's events shows it whole on its recorded project, and can't be split, until they are read.
    @Test func aMacStintSplitWaitsForItsEvents() throws {
        let c = try ctx(), p = try project(c), f = try freelance(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let r = SessionTotalsRow(sessionID: UUID(), projectID: p.id, startedAt: noon - 7200, endedAt: noon - 3600, focusedSec: 3300, breakSec: 300)
        let ev = [SessionEventRow(id: UUID(), userID: UUID(), sessionID: r.sessionID, at: noon - 6000, type: "break_start"),
                  SessionEventRow(id: UUID(), userID: UUID(), sessionID: r.sessionID, at: noon - 5700, type: "break_end")]
        try move(c, p.id, f.id, noon - 6600, noon - 5400)
        _ = try s.take([r], running: nil, events: [], read: [], now: noon)
        #expect(line(s, p)?.todayFocusedSec == 3300 && line(s, f)?.todayFocusedSec == 0)
        let whole = s.stintRows(day: noon)
        #expect(whole.map(\.projectID) == [p.id] && whole.map(\.exact) == [false])
        #expect(s.movable(whole[0], DateInterval(start: noon - 6600, end: noon - 5400)) == nil)

        _ = try s.take([r], running: nil, events: ev, read: [r.sessionID], now: noon)
        let rows = s.stintRows(day: noon)
        #expect(rows.map(\.projectID) == [p.id, f.id, p.id] && rows.allSatisfy(\.exact))
        #expect(rows.map(\.totals.focusedSec) == [600, 900, 1800])
        #expect(line(s, p)?.todayFocusedSec == 2400 && line(s, f)?.todayFocusedSec == 900)
        #expect(s.movable(rows[1], DateInterval(start: noon - 6600, end: noon - 5400))?.focusedSec == 900)
    }

    @Test func runningMacRowsAreNoStintRows() throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let open = SessionTotalsRow(sessionID: UUID(), projectID: p.id, startedAt: noon - 600, endedAt: nil, focusedSec: 0, breakSec: 0)
        s.apply(week: [open], running: nil, now: noon)
        #expect(s.stintRows(day: noon).isEmpty)
    }

    @Test func whichEventsAreRead() throws {
        let cal = PeriodCalendar(timeZone: .current), p = UUID(), q = UUID(), day = cal.dayInterval(containing: noon)
        let today = macRow(p, noon - 7200, noon - 3600), readLate = macRow(p, noon - 3000, noon - 2400)
        let split = macRow(p, noon - 8 * 86400, noon - 8 * 86400 + 3600), shown = macRow(p, noon - 3 * 86400, noon - 3 * 86400 + 600)
        let other = macRow(p, noon - 2 * 86400, noon - 2 * 86400 + 600)
        let running = SessionTotalsRow(sessionID: UUID(), projectID: p, startedAt: noon - 600, endedAt: nil, focusedSec: 0, breakSec: 0)
        var feed = SessionFeed()
        feed.rows = [today, readLate, split, shown, other, running]
        feed.keep([], of: [readLate.sessionID], at: noon - 2400 + 60) // R20: read again 10 min after the first read, then for good
        feed.keep([], of: [readLate.sessionID], at: noon - 2400 + 660)
        let moves = [Move(fromProject: p, toProject: q, start: split.startedAt, end: split.startedAt + 600, createdAt: noon)]
        let wanted = PhoneSync.eventsWanted(feed.rows, feed: feed, moves: moves, dayStart: day.start,
                                            stintsDay: cal.dayInterval(containing: shown.startedAt))
        #expect(wanted == [today.sessionID, split.sessionID, shown.sessionID])
    }

    @Test func unsyncedCountsAMove() throws {
        let c = try ctx()
        try move(c, UUID(), UUID(), noon - 600, noon)
        #expect(PhoneSync.unsyncedCount(c) == 1)
    }

    @Test func movingAnOwnStint() throws {
        let c = try ctx(), p = try project(c), f = try freelance(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        try own(c, p.id, noon - 7200, noon - 3600)
        s.rebuild(now: noon)
        let row = try #require(s.stintRows(day: noon).first)
        #expect(s.moveTime(row, DateInterval(start: row.start, end: row.end), to: f.id) == .moved)
        #expect(line(s, f)?.todayFocusedSec == 3600 && line(s, p)?.todayFocusedSec == 0)
        #expect(s.stintRows(day: noon).map(\.projectID) == [f.id])
        #expect(s.moveTime(row, DateInterval(start: row.start, end: row.end), to: f.id) == .gone) // shown as P, it is F now
    }

    /// R12: Add time's words name the project the time counts for.
    @Test func addedTimeIsNamedForWhereItCounts() throws {
        let c = try ctx(), p = try project(c), f = try freelance(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let r = try added(c, p.id, noon - 7200, noon - 3600)
        try move(c, p.id, f.id, noon - 5400, noon - 3600)
        #expect(s.taken(now: noon) == [Taken(projectID: p.id, span: DateInterval(start: noon - 7200, end: noon - 5400)),
                                       Taken(projectID: f.id, span: DateInterval(start: noon - 5400, end: noon - 3600))])
        #expect(s.addedProjects(r) == [p.id, f.id])
    }
    /// Review I1: this phone's own stints and added time are read from the store, so an earlier day's can be split without the feed's events.
    @Test func ownAndAddedRowsOfAnEarlierDayAreMovable() throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let y = noon - 86400
        let a = try added(c, p.id, y - 7200, y - 3600), o = try own(c, p.id, y - 3000, y - 1200)
        let listed = [a, o].map { SessionTotalsRow(sessionID: $0.id, projectID: p.id, startedAt: $0.startedAt, endedAt: $0.endedAt, focusedSec: $0.focusedSec, breakSec: 0) }
        _ = try s.take(listed, running: nil, events: [], read: [], now: noon)
        let rows = s.stintRows(day: y)
        #expect(rows.count == 2 && rows.allSatisfy(\.exact))
        for r in rows { #expect(s.movable(r, DateInterval(start: r.start, end: r.start + 600))?.focusedSec == 600) }
    }

    /// Review M3: a Mac stint that starts at 00:00:00 belongs to that day only.
    @Test func aStintAtMidnightIsOnItsOwnDay() throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let cal = PeriodCalendar(timeZone: .current), today = cal.dayInterval(containing: noon), yesterday = cal.dayInterval(containing: noon - 86400)
        let r = macRow(p.id, today.start, today.start + 3600)
        _ = try s.take([r], running: nil, events: [], read: [], now: noon)
        #expect(s.stintRows(day: noon - 86400).isEmpty)
        #expect(s.stintRows(day: noon).count == 1)
        var feed = SessionFeed(); feed.rows = [r]
        #expect(PhoneSync.eventsWanted([r], feed: feed, moves: [], dayStart: .distantFuture, stintsDay: yesterday).isEmpty)
        #expect(PhoneSync.eventsWanted([r], feed: feed, moves: [], dayStart: .distantFuture, stintsDay: today) == [r.sessionID])
    }
}
