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

    @Test func aTakenOverMacOccupiesUpToTheTakeover() throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        try own(c, p.id, noon - 3600, noon - 1800)
        s.apply(week: [], running: mac(p.id, noon - 7200, seen: noon), now: noon)
        #expect(s.taken(now: noon).map(\.span) == [DateInterval(start: noon - 3600, end: noon - 1800), DateInterval(start: noon - 7200, end: noon - 3600)])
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

    // MARK: the strip and the timeline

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

    /// What the timeline draws: the Mac's finished stints from the feed and time added here, and the week by group.
    @Test func theTimelineDrawsBothDevices() throws {
        let c = try ctx(), p = try project(c), s = PhoneSync(context: c, defaults: defaults(), info: [:])
        let row = macRow(p.id, noon - 7200, noon - 3600)
        _ = try s.take([row], running: mac(p.id, noon - 600, seen: noon), events: [], read: [], now: noon)
        let a = try added(c, p.id, noon - 3000, noon - 2400)
        #expect(Set(s.recorded(day: noon).map(\.id)) == [row.sessionID, a.id])
        #expect(s.runningBar(at: noon)?.start == noon - 600 && s.runningBar(at: noon)?.focusedSec == 600)
        #expect(s.weekTotals(now: noon).contains { $0.name == p.name })
    }

    // MARK: saves that fail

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
}
