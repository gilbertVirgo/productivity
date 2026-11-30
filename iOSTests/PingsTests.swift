import Foundation
import Testing
import UserNotifications
import SwiftData
import Core
import StintData
@testable import Stint

@MainActor @Suite struct PingsTests {
    @Test func weekdaysAtTheRightTimes() {
        for (p, h, m) in [(Ping.morning, 9, 0), (.evening, 16, 45)] {
            let triggers = p.requests(minute: p.defaultMinute).compactMap { $0.trigger as? UNCalendarNotificationTrigger }
            #expect(triggers.compactMap(\.dateComponents.weekday) == [2, 3, 4, 5, 6])
            #expect(triggers.allSatisfy { $0.repeats && $0.dateComponents.hour == h && $0.dateComponents.minute == m })
        }
        #expect(Set(Ping.allIDs).count == 12)
        #expect(Ping.morning.requests(minute: 1).map(\.identifier) == Ping.morning.requests(minute: 2).map(\.identifier)) // replaced, not doubled
    }

    @Test func responses() {
        let now = Date.now, yesterday = now - 86_400
        #expect(Ping.response(action: Ping.openAction, sent: now, now: now) == .open)
        #expect(Ping.response(action: UNNotificationDefaultActionIdentifier, sent: now, now: now) == .open)
        #expect(Ping.response(action: Ping.snoozeAction, sent: now, now: now) == .snooze)
        #expect(Ping.response(action: UNNotificationDismissActionIdentifier, sent: now, now: now) == .ignore)
        #expect(Ping.response(action: Ping.openAction, sent: yesterday, now: now) == .ignore)
    }

    @Test func planPersistsAndWipeClearsIt() throws {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        PhoneSyncTests.containers.append(c)
        let d = UserDefaults(suiteName: "pings-\(UUID())")!
        let id = UUID()
        PhoneSync(context: c.mainContext, defaults: d, info: [:]).setPlan { $0.taskIDs = [id] }
        let again = PhoneSync(context: c.mainContext, defaults: d, info: [:])
        #expect(again.today.taskIDs == [id])
        again.setPlan { $0.finished = true }
        #expect(again.today.taskIDs == [id] && again.today.finished)
        try PhoneSync.wipe(c.mainContext, defaults: d)
        #expect(PhoneSync(context: c.mainContext, defaults: d, info: [:]).today.asks)
    }
}
