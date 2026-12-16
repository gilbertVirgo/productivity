import Foundation
import Testing
import SwiftData
import StintData
@testable import Stint

@MainActor @Suite struct SwitcherTests {
    func tasks(_ titles: [String]) throws -> (ModelContainer, [TaskItem]) {
        let container = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return (container, titles.map { let t = TaskItem(title: $0); container.mainContext.insert(t); return t })
    }

    @Test func previousFirstThenAsGiven() throws {
        let (c, t) = try tasks(["Admin", "Christian Heritage", "Freelance"])
        #expect(Switcher.order(t, current: t[1].id, previous: t[2].id).map(\.title) == ["Freelance", "Admin", "Christian Heritage"])
        #expect(Switcher.order(t, current: nil, previous: nil).map(\.title) == ["Admin", "Christian Heritage", "Freelance"])
        withExtendedLifetime(c) {}
    }

    @Test func doublePressFlipsBack() {
        #expect(Switcher.pressAction(sinceLast: nil, isOpen: false) == .open)
        #expect(Switcher.pressAction(sinceLast: 0.3, isOpen: true) == .flipBack)
        #expect(Switcher.pressAction(sinceLast: 0.6, isOpen: true) == .close)
        #expect(Switcher.pressAction(sinceLast: 0.3, isOpen: false) == .open)
    }

    @Test func rowsMatchTitleOrGroupAndCapAtNine() throws { // tasks only (spec 2026-12-15 §2.2)
        let (c, t) = try tasks(["Outline Romans 8", ""] + (0..<12).map { "T\($0)" })
        let ser = Project(name: "Sermon prep"); ser.shortName = "SP"; c.mainContext.insert(ser); t[0].project = ser
        #expect(Switcher.rows(t, query: "").count == 9)
        #expect(Switcher.rows(t, query: "sermon").map(\.id) == [t[0].id]) // by group
        #expect(Switcher.rows(t, query: "sp").map(\.id) == [t[0].id])
        #expect(Switcher.rows(t, query: "untitled").map(\.id) == [t[1].id])
        withExtendedLifetime(c) {}
    }
}
