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
}
