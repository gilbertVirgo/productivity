import Foundation
import Testing
import SwiftData
import Core
import StintData
@testable import Stint

@MainActor @Suite struct LivePushTests {
    @Test func oneRunStartsUpdatesOnSwitchAndBreakThenEnds() throws {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let a = Project(name: "Northwind"), b = Project(name: "CHL")
        c.mainContext.insert(a); c.mainContext.insert(b); try c.mainContext.save()
        let app = AppState(context: c.mainContext)
        var got: [LivePush] = []
        app.onLive = { got.append($0) }

        app.switchTo(a)
        let first = try #require(got.first)
        #expect(first.event == .start && first.contentState.projectName == "Northwind")
        #expect(first.attributes == LiveSessionInfo(sessionID: first.sessionID.uuidString))
        app.takeBreak()
        #expect(got.last?.event == .update && got.last?.contentState.status == .onBreak)
        app.resume()
        #expect(got.last?.event == .update && got.last?.contentState.countFrom != nil)
        app.switchTo(b)
        #expect(got.last?.event == .update && got.last?.contentState.projectName == "CHL")
        let lastID = try #require(app.record?.id)
        app.stop()
        #expect(got.last?.sessionID == lastID)
        #expect(got.last?.event == .end && got.last?.contentState.status == .ended)
        #expect(got.filter { $0.event == .start }.count == 1)
        _ = c
    }

    /// Spec 2026-11-30 add time §2: the Live Activity counts the added time in, also while its clock stands still.
    @Test(arguments: ["break", "idle", "sleep"]) func addedTimeReachesAStoppedClock(_ how: String) throws {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let a = Project(name: "Northwind"); c.mainContext.insert(a); try c.mainContext.save()
        let app = AppState(context: c.mainContext), start = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down) - 600)
        guard Calendar.current.isDateInToday(start) else { return }
        var got: [LivePush] = []; app.onLive = { got.append($0) }
        app.switchTo(a, at: start)
        for _ in 0..<3 { app.tick(at: .now) }
        #expect(got.map(\.event) == [.start])
        switch how {
        case "break": app.takeBreak()
        case "idle": app.run { $0.setIdle(true, at: .now) }
        default: app.run { $0.setAsleep(true, at: .now) }
        }
        let before = try #require(got.last?.contentState)
        for _ in 0..<3 { app.tick(at: .now) }
        #expect(got.map(\.event) == [.start, .update] && before.countFrom == nil)
        #expect(app.addTime(a.id, DateInterval(start: start - 1200, end: start)))
        #expect(got.map(\.event) == [.start, .update, .update] && got.last?.contentState.focusedSec == before.focusedSec + 1200)
        #expect(app.addTime(a.id, DateInterval(start: start - 9000, end: start - 8000))) // leads into nothing
        for _ in 0..<3 { app.tick(at: .now) }
        #expect(got.count == 3)
        app.stop()
        #expect(got.count == 4 && got.last?.event == .end && got.last?.contentState.focusedSec == before.focusedSec + 1200)
        withExtendedLifetime(c) {}
    }
}
