import Foundation
import Testing
import SwiftData
import Core
import StintData
@testable import Stint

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
        #expect(rows.map(\.projectID) == [a.id, b.id, a.id])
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
        #expect(app.focusedToday(a.id) > 0)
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
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let a = Project(name: "A"), b = Project(name: "B")
        c.mainContext.insert(a); c.mainContext.insert(b); try c.mainContext.save()
        return (AppState(context: c.mainContext), c.mainContext, a, b, c)
    }
    @MainActor @discardableResult func phoneStint(_ c: ModelContext, _ p: Project, _ from: Date, _ to: Date? = nil, _ events: [SessionEvent] = []) throws -> SessionRecord {
        let r = SessionRecord(projectID: p.id, firstTaskID: nil, plannedMin: 0, startedAt: from, allowData: Data("[]".utf8))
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
        #expect(!app.isTracking && app.phone?.projectID == b.id && app.trackedID == b.id)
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
        #expect(!app.isTracking && app.phone == nil && own(c).map(\.endedAt) == [noon + 600])
        #expect(app.focusedToday(b.id) == 600)
    }

    @MainActor @Test func useOfTheMacAfterwardsIsKeptAndGoesOn() throws {
        let (app, c, a, b, keep) = try shared(); defer { withExtendedLifetime(keep) {} }
        app.switchTo(a, at: noon)
        try phoneStint(c, b, noon + 600, noon + 1200)
        app.settle(attended: true, now: noon + 3000)
        #expect(app.isTracking && app.tracker.currentID == a.id)
        #expect(own(c).map(\.startedAt) == [noon, noon + 1200, noon + 3000])
        #expect(own(c).prefix(2).map(\.focusedSec) == [600, 1800])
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
        #expect(!SyncCoordinator.perform(.switchTo(projectID: a.id), on: app)) // a late request doesn't pull it back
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
}
