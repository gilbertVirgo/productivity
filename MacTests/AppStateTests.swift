import Foundation
import Testing
import SwiftData
import Core
import StintData
@testable import Stint

/// Tests written for project tracking: a group's task, with the group's id so `currentID == group.id` still reads true.
@MainActor @discardableResult func makeGroupTask(_ p: Project, _ ctx: ModelContext) -> TaskItem {
    let id = p.id
    if let t = try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == id })).first { return t }
    let t = TaskItem(title: p.name); t.id = p.id; ctx.insert(t); t.project = p; try? ctx.save()
    return t
}

extension AppState {
    func groupTask(_ p: Project) -> TaskItem { makeGroupTask(p, ctx) }
    func switchTo(_ p: Project, at when: Date = .now) { switchTo(groupTask(p), at: when) }
    @discardableResult func switchTo(projectID: UUID) -> Bool {
        let id = projectID
        guard let p = try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.id == id })).first else { return switchTo(taskID: id) }
        _ = groupTask(p); return switchTo(taskID: id)
    }
}

@Suite struct AppStateTests {
    @Test func timeFormats() {
        #expect(runningText(1066) == "17:46")
        #expect(runningText(-5) == "0:00")
        #expect(runningText(3730) == "1:02:10")
        #expect(spentText(0) == "0m")
        #expect(spentText(2220) == "37m")
        #expect(spentText(6120) == "1h 42m")
        #expect(goalText(57600) == "16h")
        #expect(goalText(5400) == "1h 30m")
    }

    @Test func menuTitle() {
        let p = Project(name: "Christian Heritage Ltd")
        #expect(p.menuTitle == "Christian H…")
        p.shortName = "CHL"
        #expect(p.menuTitle == "CHL")
        #expect(initials("Christian Heritage") == "CH")
        #expect(initials("stint") == "S")
    }

    @MainActor @Test func switchingWritesOneRowPerStretch() throws {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let a = Project(name: "A"), b = Project(name: "B")
        c.mainContext.insert(a); c.mainContext.insert(b); try c.mainContext.save()
        let app = AppState(context: c.mainContext)
        app.switchTo(a); app.switchTo(b); app.switchToPrevious()
        #expect(app.tracker.currentID == a.id)
        let rows = try c.mainContext.fetch(FetchDescriptor<SessionRecord>(sortBy: [SortDescriptor(\.startedAt)]))
        #expect(rows.map(\.firstTaskID) == [a.id, b.id, a.id] && rows.allSatisfy { $0.projectID == nil })
        #expect(rows.prefix(2).allSatisfy { $0.endKind == "switched" } && rows[2].endedAt == nil)
        app.stop()
    }

    @MainActor @Test func todayNumbersUseTheRealDayWhileStopped() throws {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let a = Project(name: "A")
        c.mainContext.insert(a); try c.mainContext.save()
        let app = AppState(context: c.mainContext)
        app.switchTo(a, at: .now - 120); app.stop()
        app.now = .now - 86400 * 2 // stale clock from the last tick
        #expect(app.focusedToday(task: a.id) > 0)
        #expect(app.todayStats().focusedSec > 0)
    }

    @MainActor @Test func midnightStopOfAnOffMacProjectStopsMonitoring() throws {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let books = Project(name: "Books"), b = Project(name: "B")
        books.offMac = true
        c.mainContext.insert(books); c.mainContext.insert(b); try c.mainContext.save()
        let app = AppState(context: c.mainContext)
        app.switchTo(books, at: Calendar.current.startOfDay(for: .now)) // started this morning
        #expect(app.isTracking && app.isMonitoring)
        app.tick(at: .now + 86400) // crosses midnight: the off-Mac stretch stops itself
        #expect(!app.isTracking && !app.isMonitoring)
        app.switchTo(b)
        #expect(app.isTracking && app.isMonitoring)
        app.stop()
        #expect(!app.isMonitoring)
    }

    @MainActor @Test func dayLineHasClosedAndRunningStretches() throws {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let a = Project(name: "A"), b = Project(name: "B")
        c.mainContext.insert(a); c.mainContext.insert(b); try c.mainContext.save()
        let app = AppState(context: c.mainContext), noon = Calendar.current.startOfDay(for: .now).addingTimeInterval(43200)
        app.switchTo(a, at: noon); app.switchTo(b, at: noon + 600)
        app.now = noon + 900
        #expect(app.dayLine([]).focusedSec == 900)
        #expect(app.isFocusing)
        app.stop()
    }

    // MARK: the phone's stints

    @MainActor func shared() throws -> (AppState, ModelContext, Project, Project, ModelContainer) {
        _ = afternoon
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let a = Project(name: "A"), b = Project(name: "B")
        c.mainContext.insert(a); c.mainContext.insert(b); try c.mainContext.save()
        return (AppState(context: c.mainContext), c.mainContext, a, b, c)
    }
    /// `old`: recorded under the project, with no task (before spec 2026-12-15).
    @MainActor @discardableResult func phoneStint(_ c: ModelContext, _ p: Project, _ from: Date, _ to: Date? = nil, _ events: [SessionEvent] = [], old: Bool = false) throws -> SessionRecord {
        let r = SessionRecord(projectID: old ? p.id : nil, firstTaskID: old ? nil : makeGroupTask(p, c).id, plannedMin: 0, startedAt: from, allowData: Data("[]".utf8))
        r.device = Ledger.phone; r.endedAt = to; r.eventsData = try JSONEncoder().encode(events)
        if let to { r.setTotals(sessionTotals(start: from, end: to, events: events)) }
        c.insert(r); try c.save()
        return r
    }
    /// Midday, so nothing here crosses midnight.
    var noon: Date { Calendar.current.startOfDay(for: .now).addingTimeInterval(43200) }
    @MainActor func own(_ c: ModelContext) -> [SessionRecord] { Ledger.records(c, device: Ledger.mac, since: .distantPast) }

    @MainActor @Test func aNewerPhoneStintEndsTheMacs() throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        var pushes: [LivePush] = []; app.onLive = { pushes.append($0) }
        app.switchTo(a, at: noon)
        try phoneStint(c, b, noon + 600)
        app.settle(attended: false, now: noon + 1800)
        #expect(!app.isTracking && app.phone?.firstTaskID == b.id && app.trackedID == b.id)
        #expect(own(c).map(\.endedAt) == [noon + 600] && own(c)[0].focusedSec == 600)
        #expect(!pushes.contains { $0.event == .end }) // the phone's Live Activity stays
        #expect(app.dayLine([]).focusedSec == 1800 && app.isFocusing)
        app.settle(attended: true, now: noon + 1830)
        #expect(app.phone != nil && own(c).count == 1) // taken on purpose: not grabbed back
    }

    @MainActor @Test func aPhoneStintIsLoadedWhenItIsAlreadyOver() throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        app.switchTo(a, at: noon)
        app.tick(at: noon + 1)
        try phoneStint(c, b, noon + 600, noon + 1200)
        app.settle(attended: true, now: noon + 1260)
        // A minute after the phone's stint: whether the Mac was in use since can't be told yet, so nothing is cut (ruling JJ).
        #expect(app.isTracking && app.phone == nil && own(c).map(\.endedAt) == [nil])
        #expect(app.focusedToday(task: b.id) == 600)
        app.settle(attended: true, now: noon + 1500)
        // Five minutes of use: the phone's stint is cut out, the Mac's time after it stays and it goes on, from the phone's end
        // and not as a new start (item 5).
        #expect(app.isTracking && app.phone == nil && own(c).map(\.startedAt) == [noon, noon + 1200])
        #expect(own(c).map(\.endedAt) == [noon + 600, nil] && app.record?.startedAt == noon + 1200 && app.focusedToday(task: b.id) == 600)
        app.stop()
    }

    @MainActor @Test func useOfTheMacAfterwardsIsKeptAndGoesOn() throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        app.switchTo(a, at: noon)
        try phoneStint(c, b, noon + 600, noon + 1200)
        app.settle(attended: true, now: noon + 3000)
        #expect(app.isTracking && app.tracker.currentID == a.id)
        #expect(own(c).map(\.startedAt) == [noon, noon + 1200] && own(c).map(\.endedAt) == [noon + 600, nil]) // goes on from 1200
        #expect(own(c).first?.focusedSec == 600 && app.tracker.engine?.totals(at: noon + 3000).focusedSec == 1800)
        let n = own(c).count
        app.settle(attended: true, now: noon + 3030)
        #expect(own(c).count == n && app.isTracking)
        app.stop()
    }

    @MainActor @Test func startedOnThePhoneAtTheDeskMovesHereFromTheSameSecond() throws {
        let (app, c, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        var pushes: [LivePush] = []; app.onLive = { pushes.append($0) }
        let r = try phoneStint(c, a, noon)
        app.settle(attended: true, now: noon + 2)
        #expect(app.isTracking && app.phone == nil && own(c).map(\.startedAt) == [noon])
        #expect(r.endedAt == noon && app.toClose[r.id] == noon && !r.isDirty == (r.syncedAt != nil))
        #expect(pushes.map(\.event) == [.update]) // one Live Activity, carried on
        app.stop()
    }

    @MainActor @Test func comingBackAsksOnce() throws {
        let (app, c, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        try phoneStint(c, a, noon)
        app.settle(attended: false, now: noon + 1800)
        #expect(app.phone != nil && !app.asksToContinue)
        app.settle(attended: true, now: noon + 3600)
        #expect(app.asksToContinue && !app.isTracking)
        app.keepOnPhone()
        app.settle(attended: true, now: noon + 3630)
        #expect(!app.asksToContinue && app.phone != nil)
        #expect(!SyncCoordinator.perform(.switchTo(taskID: app.groupTask(a).id), on: app)) // a late request doesn't pull it back
    }

    @MainActor @Test func continueHereAndStopHere() throws {
        let (app, c, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let start = Date.now - 600
        guard Calendar.current.isDateInToday(start) else { return }
        let r = try phoneStint(c, a, start)
        app.settle(attended: false)
        app.continueHere()
        #expect(app.isTracking && app.phone == nil && abs(r.focusedSec - 600) <= 1 && r.endedAt == own(c)[0].startedAt)
        app.stop()
        let s = try phoneStint(c, a, .now + 0.01)
        app.settle(attended: false, now: .now + 0.02)
        #expect(app.phone?.id == s.id)
        Thread.sleep(forTimeInterval: 0.02)
        app.stopPhone()
        #expect(app.phone == nil && s.endedAt != nil && !app.isTracking && own(c).last?.startedAt == own(c).last?.endedAt)
    }

    @MainActor @Test func aForgottenPhoneStintEndsAtMidnightHereToo() throws {
        let (app, c, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let day = Calendar.current.startOfDay(for: .now), r = try phoneStint(c, a, day - 3600)
        app.settle(attended: true, now: day + 60)
        #expect(app.phone == nil && r.endedAt == day && app.toClose[r.id] == day && !app.asksToContinue)
    }

    @MainActor @Test func midnightEndsItWithoutANetwork() throws {
        let (app, c, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let day = Calendar.current.startOfDay(for: .now), r = try phoneStint(c, a, day - 3600)
        app.settle(attended: false, now: day - 60)
        #expect(app.phone != nil)
        app.phoneTick(at: day + 60)
        #expect(app.phone == nil && r.endedAt == day)
    }

    @MainActor @Test func onlyTheRecorderSpeaksForTheLiveActivity() {
        let id = UUID(), s = LiveSessionState.ended(projectName: "A", colorHex: "", icon: nil, focusedSec: 0)
        func p(_ e: LivePush.Event) -> LivePush { LivePush(event: e, sessionID: id, attributes: nil, contentState: s) }
        #expect(SyncCoordinator.speaksForActivity(p(.update), phone: false, record: id))
        #expect(SyncCoordinator.speaksForActivity(p(.start), phone: false, record: UUID())) // start A, then switched to B: A still starts it
        #expect(!SyncCoordinator.speaksForActivity(p(.update), phone: false, record: nil))
        #expect(SyncCoordinator.speaksForActivity(p(.end), phone: false, record: nil))
        #expect(!SyncCoordinator.speaksForActivity(p(.end), phone: true, record: nil))
    }

    // MARK: added time (spec 2026-11-30 add time)

    /// On a whole second, so spans and floored totals agree.
    var sec: Date { Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down)) }
    /// `p`: a task; `old`: a group, as Add time saves it.
    @MainActor @discardableResult func added(_ c: ModelContext, _ p: UUID, _ from: Date, _ to: Date, at: Date? = nil, old: Bool = false) throws -> SessionRecord {
        let r = SessionRecord(projectID: old ? p : nil, firstTaskID: old ? nil : p, plannedMin: 0, startedAt: from, allowData: Data("[]".utf8))
        r.device = Ledger.added; r.endedAt = to; r.endKind = "stopped"; r.createdAt = at ?? from
        r.setTotals(sessionTotals(start: from, end: to, events: []))
        c.insert(r); try c.save()
        return r
    }
    @MainActor func allAdded(_ c: ModelContext) -> [SessionRecord] { Ledger.records(c, device: Ledger.added, since: .distantPast) }

    @MainActor @Test func startedEarlierAddsToTheDialNotTheStint() throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let start = sec - 600
        guard Calendar.current.isDateInToday(start) else { return }
        app.switchTo(a, at: start)
        var closed = 0; app.onSessionClosed = { closed += 1 }
        #expect(app.addTime(a.id, DateInterval(start: start - 1200, end: start)))
        #expect(closed == 1) // pushed now
        #expect(app.lead == 1200 && app.tracker.engine?.startedAt == start)
        app.settle(attended: true)
        #expect(app.isTracking && app.lead == 1200) // the merge leaves both alone
        #expect(app.taken(now: app.now).count == 2)
        #expect(Ledger.addedRows(c).allSatisfy { Int64(($0.updatedAt.timeIntervalSince1970 * 1000).rounded()) % 2 == 0 }) // stamped by the Mac
        app.switchTo(b)
        #expect(app.lead == 0)
        let r = Ledger.addedRows(c)[0]
        #expect(app.removeAdded(r))
        #expect(Ledger.addedRows(c).isEmpty && Int64((r.updatedAt.timeIntervalSince1970 * 1000).rounded()) % 2 == 0)
        app.stop()
    }

    @MainActor @Test func theStintAndItsLeadAreTheWholeSpan() throws {
        let (app, c, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        var pushes: [LivePush] = []; app.onLive = { pushes.append($0) }
        let start = sec - 600.1, chain = start - 1799.8 // .9 and .1: rounding the lead would be a second too many
        app.switchTo(a, at: start)
        #expect(app.addTime(a.id, DateInterval(start: chain, end: start)))
        let now = sec, stint = try #require(app.tracker.engine?.totals(at: now).focusedSec)
        func s(_ d: Date) -> Int { Int(d.timeIntervalSince1970.rounded(.down)) }
        #expect(Ledger.addedRows(c).count == 1 && stint + app.lead == s(now) - s(chain))
        #expect(pushes.map(\.event) == [.start, .update]) // the Live Activity counts from the chain's start, at once
        let from = try #require(pushes.last?.contentState.countFrom)
        #expect(abs(from - chain.timeIntervalSince1970) <= 2)
        app.stop()
        #expect(app.lead == 0)
    }

    @MainActor @Test func leadFollowsThePhonesStint() throws {
        let (app, c, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        var pushes: [LivePush] = []; app.onLive = { pushes.append($0) }
        let start = sec - 600
        guard Calendar.current.isDateInToday(start) else { return }
        try added(c, a.id, start - 1200, start)
        let r = try phoneStint(c, a, start)
        app.settle(attended: false)
        #expect(app.phone?.id == r.id && app.lead == 1200)
        app.forgetPhone()
        #expect(app.lead == 0)
        app.settle(attended: false)
        #expect(app.lead == 1200)
        app.stopPhone()
        #expect(app.phone == nil && app.lead == 0)
        let end = try #require(pushes.last { $0.event == .end }?.contentState)
        #expect(abs(end.focusedSec - 1800) <= 1)
    }

    /// The phone has no heartbeat, so an old stamp doesn't mean it stopped: it is taken to now, or to what ended it.
    @MainActor @Test func aRunningPhoneStintIsTakenToNow() throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let r = try phoneStint(c, a, noon)
        r.updatedAt = noon; try c.save()
        app.settle(attended: false, now: noon + 7200)
        #expect(app.phone?.id == r.id && app.phone?.lastSeen == noon && app.phone?.isStale(at: noon + 7200) == false)
        #expect(app.taken(now: noon + 7200) == [Taken(projectID: a.id, taskID: a.id, span: DateInterval(start: noon, end: noon + 7200))]) // named for its group too
        // Left running: it ended at midnight, even before that is written down.
        let next = PeriodCalendar(timeZone: .current).dayInterval(containing: noon).end
        #expect(app.taken(now: next + 3600).map(\.span) == [DateInterval(start: noon, end: next)])
        // Taken over here: it ends where this Mac's begins, even before that is written down (a pull halfway).
        let m = try Ledger.openStretch(c, taskID: b.id, startedAt: noon + 600)
        m.endedAt = noon + 1200
        #expect(app.taken(now: noon + 7200).map(\.span).sorted { $0.start < $1.start } ==
                [DateInterval(start: noon, end: noon + 600), DateInterval(start: noon + 600, end: noon + 1200)])
        #expect(r.endedAt == nil)
    }

    @MainActor @Test func addingOverARunningPhoneStintKeepsOnlyWhatIsBefore() throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let start = sec - 600
        guard Calendar.current.isDateInToday(start) else { return }
        let r = try phoneStint(c, a, start)
        r.updatedAt = start; try c.save()
        app.settle(attended: false)
        #expect(app.phone?.id == r.id)
        #expect(app.addTime(b.id, DateInterval(start: start - 1200, end: start + 590)))
        #expect(Ledger.addedRows(c).map(\.startedAt) == [start - 1200] && Ledger.addedRows(c).map(\.endedAt) == [start])
    }

    @MainActor @Test(arguments: [Ledger.mac, Ledger.phone]) func theEarliestDayFillsOnlyItsGaps(device: String) throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let day = Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: .now))!
        // One that ran into the day, one early in it.
        for (f, t) in [(-3600.0, 60.0), (1800, 3600)] { try phoneStint(c, a, day + f, day + t).device = device }
        try c.save()
        #expect(app.addTime(b.id, DateInterval(start: day, end: day + 7200)))
        let rows = Ledger.addedRows(c).sorted { $0.startedAt < $1.startedAt }
        #expect(rows.map(\.startedAt) == [day + 60, day + 3600] && rows.map(\.endedAt) == [day + 1800, day + 7200])
        app.settle(attended: false)
        #expect(Ledger.addedRows(c).map(\.focusedSec).sorted() == [1740, 3600])
    }

    @MainActor @Test func settleGivesBackWhatThePhoneRecordedAfterAll() throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let r = try added(c, a.id, noon, noon + 3600)
        try phoneStint(c, b, noon + 1200, noon + 1800)
        var closed = 0; app.onSessionClosed = { closed += 1 }
        app.settle(attended: false, now: noon + 7200)
        let rows = Ledger.addedRows(c).sorted { $0.startedAt < $1.startedAt }
        #expect(rows.map(\.startedAt) == [noon, noon + 1800] && rows.map(\.endedAt) == [noon + 1200, noon + 3600])
        #expect(r.isDirty && closed == 1)
        #expect(rows.allSatisfy { Int64(($0.updatedAt.timeIntervalSince1970 * 1000).rounded()) % 2 == 0 }) // stamped by the Mac
        app.settle(attended: false, now: noon + 7230)
        #expect(closed == 1) // nothing more to give, so nothing more to push
    }

    /// What is trimmed against is the timeline after the merge: this Mac's stint, cut by the phone's, gives its time up first.
    @MainActor @Test func settleTrimsAfterTheMerge() throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        a.offMac = true // so nothing after the phone's stint shows it went on: the merge ends it there
        app.switchTo(a, at: noon)
        try phoneStint(c, b, noon + 600, noon + 1200)
        try added(c, b.id, noon + 1800, noon + 3600)
        app.settle(attended: false, now: noon + 7200)
        #expect(!app.isTracking && own(c).map(\.endedAt) == [noon + 600])
        #expect(Ledger.addedRows(c).map(\.focusedSec) == [1800])
    }

    /// The phone's row as its next push leaves it here: a pull mirrors it over whatever this Mac had made of it.
    @MainActor func pull(_ c: ModelContext, _ r: SessionRecord, to end: Date?, _ events: [SessionEvent]? = nil) throws {
        var w = Mapping.row(r, userID: UUID())
        w.endedAt = end; w.endKind = end.map { _ in StretchEnd.stopped.rawValue }; w.updatedAt = max(end ?? .distantPast, r.updatedAt + 1)
        Mapping.mirror(w, events: events ?? r.events, into: r)
        try c.save()
    }
    /// The phone pushes before it settles, so a row it is about to cut arrives whole. Added time that only such a row touches
    /// stays (C1a): ended by the phone at midnight or by hand, after a Stop on this Mac or a stint of its own.
    @MainActor @Test(arguments: [false, true], [39600.0, 14400]) func aPhoneRowAboutToBeCutTakesNothing(takenOver: Bool, end: Double) throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let t = noon + 3600, hour = 3600.0 // 13:00 and on; 39600 later is midnight
        let p = try phoneStint(c, a, t - 2 * hour)
        app.settle(attended: false, now: t - hour)
        if takenOver {
            app.switchTo(b, at: t - hour)
            app.run { $0.stop(at: t) }
        } else {
            let m = try Ledger.openStretch(c, taskID: a.id, startedAt: t) // what stopPhone() writes
            m.endedAt = t; m.endKind = StretchEnd.stopped.rawValue; try c.save()
        }
        let cut = takenOver ? t - hour : t
        app.settle(attended: false, now: t + 60)
        #expect(p.endedAt == cut && app.phone == nil)
        // A manual end after a stint of this Mac's leaves the phone what came after: only a Stop, or midnight, takes that.
        guard !(takenOver && end == 14400) else { return }
        let free = app.taken(now: t + 3 * hour).map(\.span)
        let x = try #require(try Ledger.addTime(c, projectID: b.id, in: DateInterval(start: t + hour, end: t + 2.5 * hour), taken: free, device: Ledger.mac, now: t + 3 * hour).first)
        #expect(x.focusedSec == 5400)
        try pull(c, p, to: t + end) // pushed before the phone settled
        app.settle(attended: false, now: noon + 43200 + 8 * hour)
        #expect(x.focusedSec == 5400 && x.endedAt == t + 2.5 * hour, "taken by the row the phone is about to cut")
        // What is free is told the same way: this Mac knows exactly what the phone will keep.
        let spans = app.taken(now: noon + 43200 + 8 * hour).filter { $0.projectID == a.id }.map(\.span)
        #expect(spans == [DateInterval(start: t - 2 * hour, end: cut)])
        try pull(c, p, to: cut)
        app.settle(attended: false, now: noon + 43200 + 8 * hour + 30)
        #expect(x.focusedSec == 5400 && Ledger.addedRows(c).map(\.id) == [x.id])
    }

    /// A phone stint that runs may have been stopped out of reach, long before: it trims no further than it is known to reach.
    @MainActor @Test func aPhoneStintTrimsOnlyAsFarAsItIsKnownToReach() throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let p = try phoneStint(c, a, noon)
        try added(c, b.id, noon + 1800, noon + 3600)
        app.settle(attended: false, now: noon + 7200)
        #expect(Ledger.addedRows(c).map(\.focusedSec) == [1800])
        #expect(app.taken(now: noon + 7200).filter { $0.projectID == a.id }.map(\.span) == [DateInterval(start: noon, end: noon + 7200)])
        try pull(c, p, to: noon + 2700) // and then it is known
        app.settle(attended: false, now: noon + 7230)
        #expect(Ledger.addedRows(c).map(\.focusedSec) == [900])
    }

    @MainActor @Test func leadFollowsATrim() throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        try added(c, a.id, noon, noon + 1200)
        app.switchTo(a, at: noon + 1200)
        #expect(app.lead == 1200)
        try phoneStint(c, b, noon + 300, noon + 600)
        app.settle(attended: false, now: noon + 1800)
        #expect(app.isTracking && app.lead == 600)
        app.stop()
    }

    /// Spec §7: whatever was added, the other device's running stint is the same as without it.
    @MainActor @Test(arguments: [(600.0, 1200.0), (-1200, 0), (-1200, -600), (4000, 5000), (3600, 5000), (-600, 600), // inside, before, after, across
                                 (0, 0), (600, 600), (-600, -600), (4000, 4000), // removed
                                 (-46800, -43200), (-43200, -43200), (39600, 43200)]) // ending at midnight
    func addedTimeChangesNothingAboutThePhonesStint(from: Double, to: Double) throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        app.switchTo(b, at: noon - 3600) // this Mac's, which the phone's takes over
        let r = try phoneStint(c, a, noon, nil, [SessionEvent(.breakStart, at: noon + 900), SessionEvent(.breakEnd, at: noon + 1000)])
        let was = RunningSession(r), end = r.endedAt, kind = r.endKind, synced = r.syncedAt, data = r.eventsData
        for p in [a, b] { try added(c, p.id, noon + from, noon + to, at: noon + 10) }
        for n in [3600.0, 3630, 7200] {
            app.settle(attended: false, now: noon + n)
            #expect(RunningSession(r) == was && r.endedAt == end && r.endKind == kind && r.syncedAt == synced && r.eventsData == data)
            #expect(app.phone == was && app.phone?.totals(at: noon + n).focusedSec == Int(n) - 100)
            #expect(app.toClose.isEmpty && !app.isTracking && !app.asksToContinue)
            #expect(own(c).map(\.startedAt) == [noon - 3600] && own(c).map(\.endedAt) == [noon])
        }
    }

    // MARK: added time that can't be saved

    /// A store that opens and reads, and refuses every save.
    @MainActor func unsavable(_ seed: (ModelContext) throws -> Void) throws -> (AppState, ModelContext, [ModelContainer]) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stint-\(UUID()).store")
        let w = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(url: url))
        try seed(w.mainContext); try w.mainContext.save()
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(url: url, allowsSave: false))
        c.mainContext.autosaveEnabled = false
        return (AppState(context: c.mainContext), c.mainContext, [w, c])
    }

    @MainActor @Test func aFailedAddOrRemoveLeavesNothingBehind() throws {
        let pid = UUID()
        let (app, c, keep) = try unsavable { try self.added($0, pid, self.noon - 7200, self.noon - 3600) }; defer { withExtendedLifetime(keep) {} }
        let r = try #require(Ledger.addedRows(c).first), stamp = r.updatedAt
        var closed = 0; app.onSessionClosed = { closed += 1 }
        #expect(!app.addTime(pid, DateInterval(start: noon - 1800, end: noon)))
        #expect(allAdded(c).count == 1 && !c.hasChanges)
        #expect(!app.removeAdded(r))
        #expect(!c.hasChanges && r.endedAt == noon - 3600 && r.updatedAt == stamp && closed == 0)
        // Something else unsaved (a project being typed into, a pull halfway) isn't this edit's to undo.
        c.insert(Project(name: "Halden"))
        #expect(!app.addTime(pid, DateInterval(start: noon - 1800, end: noon)))
        #expect(!app.removeAdded(r))
        #expect(c.insertedModelsArray.compactMap { ($0 as? Project)?.name } == ["Halden"] && c.insertedModelsArray.count == 1)
        #expect(c.changedModelsArray.isEmpty && c.deletedModelsArray.isEmpty)
        withKnownIssue("macOS 26.6: after a failed save() alone, fetch lists a pending insert twice", isIntermittent: true) {
            let names = try c.fetch(FetchDescriptor<Project>()).map(\.name)
            #expect(names == ["Halden"])
        }
        #expect(allAdded(c).map(\.endedAt) == [noon - 3600])
        var begun = false
        #expect(app.whole { _ in begun = true } == nil && !begun) // what is here couldn't be saved, so nothing is begun on top of it
    }

    /// An edit is made in another context: a row held here must not be left at its old times, to be written back later.
    @MainActor @Test func rowsHeldHereFollowTheEdit() throws {
        let (app, c, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let r = try added(c, a.id, noon - 7200, noon - 3600)
        #expect(app.removeAdded(r))
        #expect(r.endedAt == r.startedAt && r.focusedSec == 0 && r.isDirty)
    }

    @MainActor @Test func aFailedTrimIsUndoneAndSettleGoesOn() throws {
        let pid = UUID()
        let (app, c, keep) = try unsavable { c in
            let p = Project(name: "A"); p.id = pid; c.insert(p)
            try self.added(c, pid, self.noon - 7200, self.noon - 1800)
            try self.phoneStint(c, p, self.noon - 5400, self.noon - 3600)
            try self.phoneStint(c, p, self.noon - 600)
        }; defer { withExtendedLifetime(keep) {} }
        let r = try #require(Ledger.addedRows(c).first), stamp = r.updatedAt
        var closed = 0; app.onSessionClosed = { closed += 1 }
        app.settle(attended: true, now: noon) // the trim would split the row: an edit and an insert
        #expect(!c.hasChanges && r.endedAt == noon - 1800 && r.updatedAt == stamp && allAdded(c).count == 1)
        #expect(closed == 0 && app.phone != nil && app.asksToContinue) // no push loop on a full disk, and the rest of settle happened
        // Settle's own work, still unsaved, isn't undone with the trim.
        let day = PeriodCalendar(timeZone: .current).dayInterval(containing: noon).end
        app.settle(attended: true, now: day + 60)
        let open = try #require(Ledger.records(c, device: Ledger.phone, since: .distantPast).last)
        #expect(open.endedAt == day && open.focusedSec > 0 && app.toClose[open.id] == day && app.phone == nil)
        #expect(r.endedAt == noon - 1800 && r.updatedAt == stamp && allAdded(c).count == 1)
    }

    /// The merge itself couldn't be finished: half of it is no ground to take added time away on.
    @MainActor @Test func aFailedMergeTrimsNothingAndLosesNothing() throws {
        let pid = UUID()
        let (app, c, keep) = try unsavable { c in
            let p = Project(name: "A"); p.id = pid; c.insert(p)
            try self.phoneStint(c, p, self.noon - 7200, self.noon).device = Ledger.mac
            try self.phoneStint(c, p, self.noon - 5400, self.noon - 3600)
            try self.added(c, pid, self.noon - 5000, self.noon - 4000)
        }; defer { withExtendedLifetime(keep) {} }
        app.settle(attended: false, now: noon)
        #expect(own(c).map(\.endedAt).contains(noon - 5400)) // what it did get to is still there
        #expect(allAdded(c).map(\.endedAt) == [noon - 4000])
    }

    /// What a failed edit undoes is the edit: not the stint's checkpoint, still unsaved, nor a name being typed.
    @MainActor @Test func undoingAnEditKeepsTheCheckpoint() throws {
        struct Full: Error {}
        let (app, c, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        c.autosaveEnabled = false
        app.switchTo(a, at: sec - 600)
        let r = try #require(app.record), ev = try JSONEncoder().encode([SessionEvent(.idleStart, at: sec - 60)])
        r.eventsData = ev; a.name = "Halden"
        let done: Void? = app.whole { d in
            let id = r.id, mine = try #require(try d.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })).first)
            #expect(mine.eventsData == ev) // saved before the edit begins
            mine.endedAt = .now; d.insert(Project(name: "New")); throw Full()
        }
        #expect(done == nil && r.eventsData == ev && r.endedAt == nil && a.name == "Halden" && app.record === r)
        #expect(try c.fetchCount(FetchDescriptor<Project>()) == 2)
        #expect(!c.hasChanges)
        app.stop()
    }

    @MainActor @Test func anEditWritesTheCheckpointFirst() throws {
        let (app, _, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        app.switchTo(a, at: sec - 600)
        let r = try #require(app.record)
        r.updatedAt = .distantPast
        #expect(app.addTime(a.id, DateInterval(start: sec - 9000, end: sec - 8000)))
        #expect(abs(r.updatedAt.timeIntervalSinceNow) < 5)
        app.stop()
    }

    /// The disk fills up, then has room again: what was reported as not saved must not turn up later.
    @MainActor @Test func aFailedEditIsNotWrittenByTheNextSave() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stint-\(UUID()).store")
        let k = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(url: url)), c = k.mainContext
        c.autosaveEnabled = false
        let pid = UUID(), app = AppState(context: c), r = try added(c, pid, noon - 7200, noon - 3600)
        fullDisk {
            #expect(!app.addTime(pid, DateInterval(start: noon - 1800, end: noon)))
            #expect(!app.removeAdded(r))
        }
        r.focusedSec += 1; try c.save() // the row itself is written, with everything it holds
        let disk = allAdded(ModelContext(try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(url: url))))
        #expect(disk.map(\.endedAt) == [noon - 3600] && disk.map(\.focusedSec) == [3601])
        #expect(app.removeAdded(r)) // and the same edit works now
    }
    /// No file may grow while `f` runs, so a save fails as on a full disk. For the whole process, so nothing may be awaited.
    func fullDisk(_ f: () -> Void) {
        signal(SIGXFSZ, SIG_IGN)
        var l = rlimit(); getrlimit(RLIMIT_FSIZE, &l)
        var none = l; none.rlim_cur = 1
        setrlimit(RLIMIT_FSIZE, &none); defer { setrlimit(RLIMIT_FSIZE, &l) }
        f()
    }

    @MainActor @Test func addedTimeCountsInTheDaysTotals() throws {
        let (app, c, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        app.now = noon
        try phoneStint(c, a, noon - 60, noon)
        try added(c, a.id, noon - 7200, noon - 3600)
        app.settle(attended: false, now: noon)
        app.now = noon
        #expect(Ledger.addedRows(c).map(\.focusedSec) == [3600])
        guard Date.now > noon - 7200, Calendar.current.isDateInToday(noon) else { return }
        #expect(app.focusedToday(task: a.id) == 3660 && app.todayStats().focusedSec == 3660)
    }

    @MainActor @Test func emptyStintsOccupyNothing() throws {
        let (app, c, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        try phoneStint(c, a, noon, noon)
        #expect(app.taken(now: noon + 60).isEmpty)
    }

    /// Moving the phone's stint here shows it at once, so what it leads from has to be trimmed by then.
    @MainActor @Test func settleTrimsBeforeItMovesTheStintHere() throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        var pushes: [LivePush] = []; app.onLive = { pushes.append($0) }
        let start = sec - 2
        guard Calendar.current.isDateInToday(start) else { return }
        try added(c, a.id, start - 1200, start)
        try phoneStint(c, b, start - 1000, start - 500)
        try phoneStint(c, a, start)
        app.settle(attended: true)
        #expect(app.isTracking && app.lead == 500)
        let from = try #require(pushes.first?.contentState.countFrom)
        #expect(abs(from - (start - 500).timeIntervalSince1970) <= 2)
        app.stop()
    }

    // MARK: what the screens show (spec 2026-11-30 add time §2)

    @MainActor @Test func sinceOpensTheStintThatRuns() throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let start = sec - 600.4
        #expect(app.earlier == nil && app.running == nil)
        app.switchTo(a, at: start)
        let e = try #require(app.earlier), form = TimeForm.earlier(e.id)
        #expect(e == Earlier(id: try #require(app.record).id, taskID: a.id, projectID: nil, start: start) && form.stands(e))
        app.takeBreak()
        #expect(app.earlier == nil && app.running?.onBreak == true && !form.stands(app.earlier) && TimeForm.add.stands(app.earlier))
        app.resume()
        #expect(app.earlier == e)
        app.run { $0.setIdle(true, at: .now) } // idle or off task: the same stint
        #expect(app.earlier == e && app.running?.paused == true)
        app.run { $0.setIdle(false, at: .now) }
        // Exactly where the added time begins. `lead` is whole seconds, so counting it back from the start is not.
        #expect(app.addTime(a.id, DateInterval(start: start - 1200.3, end: start)))
        #expect(app.earlier == Earlier(id: e.id, taskID: a.id, projectID: nil, start: Ledger.chainStart(c, taskID: a.id, projectID: nil, startedAt: start)))
        #expect(app.earlier?.start == app.shownStart && app.shownStart != start - Double(app.lead) && form.stands(app.earlier))
        #expect(EarlierCheck.make(start: try #require(app.shownStart), at: nil, taken: app.taken(now: .now)).before == nil)
        app.switchTo(b) // another stint
        #expect(app.earlier?.taskID == b.id && !form.stands(app.earlier))
        app.switchTo(a) // of the same project too
        #expect(app.earlier?.taskID == a.id && !form.stands(app.earlier) && app.shownStart == app.running?.startedAt)
        app.stop()
        #expect(app.earlier == nil && app.running == nil && app.shownStart == nil && !form.stands(app.earlier))
    }

    @MainActor @Test func sinceOpensThePhonesStint() throws {
        let (app, c, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let start = sec - 600
        try added(c, a.id, start - 1200, start)
        let r = try phoneStint(c, a, start)
        app.settle(attended: false)
        #expect(app.earlier == Earlier(id: r.id, taskID: a.id, projectID: nil, start: start - 1200))
        r.eventsData = try JSONEncoder().encode([SessionEvent(.breakStart, at: start + 60)]); try c.save()
        app.settle(attended: false)
        #expect(app.phone?.onBreak == true && app.earlier == nil)
        r.eventsData = try JSONEncoder().encode([SessionEvent(.breakStart, at: start + 60), SessionEvent(.breakEnd, at: start + 90)]); try c.save()
        app.settle(attended: false)
        let form = TimeForm.earlier(r.id)
        #expect(form.stands(app.earlier))
        app.continueHere() // taken over: the same project, another stint
        #expect(app.earlier?.taskID == a.id && !form.stands(app.earlier))
        app.stop()
    }

    /// What the screens read outside the dial doesn't change with a second going by. (That none of them is drawn: AddTimeTests.)
    @MainActor @Test func aTickChangesNothingTheScreensRead() throws {
        let (app, _, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let start = sec - 600
        app.switchTo(a, at: start)
        func drawn(_ read: () -> Void, _ f: () -> Void) -> Bool {
            final class Flag: @unchecked Sendable { var on = false }
            let flag = Flag()
            withObservationTracking(read) { flag.on = true }
            f()
            return flag.on
        }
        func screen() { _ = (app.running, app.earlier, app.lead, app.shownStart, app.isFocusing, app.changes, app.dayLine([], now: .now)) }
        #expect(!drawn(screen) { app.tick(at: .now + 1) } && drawn({ _ = app.now }) { app.tick(at: .now + 2) })
        #expect(drawn(screen) { app.takeBreak() })
        #expect(!drawn(screen) { app.tick(at: .now + 3) })
        #expect(drawn(screen) { app.stop() })
    }

    /// With nothing running nothing ticks, so added time has to say so itself.
    @MainActor @Test func addedTimeIsDrawnWithTrackingOff() throws {
        let (app, c, a, _, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let day = Calendar.current.startOfDay(for: .now)
        final class Count: @unchecked Sendable { var n = 0 }
        let n = Count()
        func watch() {
            for read in [{ _ = app.dayLine([], now: .now) }, { _ = app.todayStats() }, { _ = app.focusedToday(task: a.id) }] { withObservationTracking(read) { n.n += 1 } }
        }
        watch()
        #expect(app.addTime(a.id, DateInterval(start: day + 60, end: day + 360)) && n.n == 3)
        #expect(app.dayLine([], now: .now).focusedSec == 300 && app.todayStats().focusedSec == 300 && app.addedRows.count == 1)
        watch()
        #expect(app.removeAdded(app.addedRows[0]) && n.n == 6 && app.addedRows.isEmpty && app.todayStats().focusedSec == 0)
        // One that a pull brings.
        try added(c, a.id, day + 60, day + 360)
        watch()
        app.settle(attended: false)
        #expect(n.n == 9 && app.dayLine([], now: .now).focusedSec == 300)
    }

    // MARK: change the project of recorded time (spec 2026-12-01)

    /// Old stints: Stints moves them between groups; new ones are moved on the timeline (spec 2026-12-15).
    @MainActor @discardableResult func macStint(_ c: ModelContext, _ p: Project, _ from: Date, _ to: Date, _ events: [SessionEvent] = []) throws -> SessionRecord {
        let r = try phoneStint(c, p, from, to, events, old: true)
        r.device = Ledger.mac; try c.save()
        return r
    }
    @MainActor func moves(_ c: ModelContext) -> Int { (try? c.fetchCount(FetchDescriptor<TimeMove>())) ?? -1 }
    /// Focused time today counted for a group.
    @MainActor func groupToday(_ app: AppState, _ id: UUID) -> Int { app.stintRows(day: noon).filter { $0.projectID == id }.reduce(0) { $0 + $1.totals.focusedSec } }

    @MainActor @Test func movingAWholeStintCreditsTheOtherProject() throws {
        let (app, c, a, f, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        try macStint(c, a, noon - 3600, noon)
        let row = try #require(app.stintRows(day: noon).first), before = app.changes
        #expect(app.moveTime(row, DateInterval(start: row.start, end: row.end), to: f.id) == .moved)
        #expect(groupToday(app, f.id) == 3600 && groupToday(app, a.id) == 0)
        #expect(app.changes > before && moves(c) == 1)
    }

    @MainActor @Test func movingAPartSplitsTheRow() throws {
        let (app, c, a, f, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        try macStint(c, a, noon - 3600, noon, [SessionEvent(.breakStart, at: noon - 2000), SessionEvent(.breakEnd, at: noon - 1800)])
        let row = try #require(app.stintRows(day: noon).first)
        #expect(app.moveTime(row, DateInterval(start: noon - 2400, end: noon - 1200), to: f.id) == .moved)
        let rows = app.stintRows(day: noon)
        #expect(rows.map(\.projectID) == [a.id, f.id, a.id] && rows.allSatisfy { $0.recordedProject == a.id })
        #expect(app.movable(rows[1], DateInterval(start: rows[1].start, end: rows[1].end))?.focusedSec == 1000)
        #expect(groupToday(app, f.id) == 1000 && groupToday(app, a.id) == 2400)
    }

    @MainActor @Test func aRowAPullChangedIsGone() throws {
        let (app, c, a, f, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let r = try phoneStint(c, a, noon - 3600, noon, old: true)
        let row = try #require(app.stintRows(day: noon).first)
        try pull(c, r, to: noon - 1800)
        #expect(app.moveTime(row, DateInterval(start: row.start, end: row.end), to: f.id) == .gone)
        #expect(moves(c) == 0 && groupToday(app, a.id) == 1800)
    }

    @MainActor @Test func movedAddedTimeIsNamedForItsNewProject() throws {
        let (app, c, a, f, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        let r = try added(c, a.id, noon - 3600, noon - 1800, old: true)
        let row = try #require(app.stintRows(day: noon).first)
        #expect(app.moveTime(row, DateInterval(start: row.start, end: row.end), to: f.id) == .moved)
        #expect(app.taken(now: noon) == [Taken(projectID: f.id, span: DateInterval(start: noon - 3600, end: noon - 1800))])
        #expect(app.addedProjects(r) == [f.id])
    }

    /// Either device moves any stint.
    @MainActor @Test func aPhoneStintCanBeMovedHere() throws {
        let (app, c, a, f, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        try phoneStint(c, a, noon - 3600, noon, old: true)
        let rows = app.stintRows(day: noon)
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(app.moveTime(row, DateInterval(start: row.start, end: row.end), to: f.id) == .moved)
        #expect(app.stintRows(day: noon).map(\.projectID) == [f.id] && groupToday(app, f.id) == 3600)
    }
}
