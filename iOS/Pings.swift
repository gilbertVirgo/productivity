import Foundation
import Observation
import UIKit
import UserNotifications
import os
import StintData
import Core

/// The two daily pings (spec 2026-11-30 §7).
enum Ping: String, CaseIterable {
    case morning, evening

    static let snoozeAction = "snooze", openAction = "open"
    static let weekdays = 2...6 // Monday…Friday (Sunday is 1)
    var title: String { self == .morning ? "What's the plan today?" : "Time to wind down" }
    var body: String {
        self == .morning ? "Talk it through. Stint puts it on the day." : "Say what’s finished. Stint tidies up the rest."
    }
    var openTitle: String { self == .morning ? "Plan my day" : "Wind down" }
    var defaultMinute: Int { self == .morning ? 9 * 60 : 17 * 60 }
    var minuteKey: String { "pings.\(rawValue)Minute" }
    var snoozeID: String { "ping.snooze.\(rawValue)" }
    var ids: [String] { Self.weekdays.map { "ping.\(rawValue).\($0)" } }
    static var allIDs: [String] { allCases.flatMap { $0.ids + [$0.snoozeID] } }

    var content: UNNotificationContent {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default; c.categoryIdentifier = rawValue
        return c
    }

    /// One repeating request per weekday, in the phone's own time zone.
    func requests(minute: Int) -> [UNNotificationRequest] {
        zip(Self.weekdays, ids).map { day, id in
            UNNotificationRequest(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(
                dateMatching: DateComponents(hour: minute / 60, minute: minute % 60, weekday: day), repeats: true))
        }
    }

    var snooze: UNNotificationRequest {
        UNNotificationRequest(identifier: snoozeID, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 30 * 60, repeats: false))
    }

    var category: UNNotificationCategory {
        UNNotificationCategory(identifier: rawValue, actions: [
            UNNotificationAction(identifier: Self.openAction, title: openTitle, options: [.foreground]),
            UNNotificationAction(identifier: Self.snoozeAction, title: "In 30 minutes", options: []),
        ], intentIdentifiers: [])
    }

    enum Response: Equatable { case open, snooze, ignore }
    /// A ping answered after its own day does nothing (the app just shows the board).
    static func response(action: String, sent: Date, now: Date, calendar: Calendar = .current) -> Response {
        guard calendar.isDate(sent, inSameDayAs: now) else { return .ignore }
        switch action {
        case openAction, UNNotificationDefaultActionIdentifier: return .open
        case snoozeAction: return .snooze
        default: return .ignore
        }
    }
}

/// A planned block's nudge and the running block's check-in, as notifications (spec 2026-12-15 §5).
enum PlanNote {
    static let start = "start", done = "done", more = "more", talk = "talk"

    static var categories: [UNNotificationCategory] {
        [UNNotificationCategory(identifier: "plan.\(PlanAlert.Kind.nudge.rawValue)", actions: [
            UNNotificationAction(identifier: start, title: "Start", options: []),
         ], intentIdentifiers: []),
         UNNotificationCategory(identifier: "plan.\(PlanAlert.Kind.checkIn.rawValue)", actions: [
            UNNotificationAction(identifier: done, title: "Done", options: []),
            UNNotificationAction(identifier: more, title: "15 more minutes", options: []),
            UNNotificationAction(identifier: talk, title: "Talk it through", options: [.foreground]),
         ], intentIdentifiers: [])]
    }

    static func request(_ a: PlanAlert, now: Date) -> UNNotificationRequest {
        let c = UNMutableNotificationContent()
        c.title = a.title; c.body = a.body; c.sound = .default
        c.categoryIdentifier = "plan.\(a.kind.rawValue)"; c.userInfo = ["task": a.task.uuidString]
        return UNNotificationRequest(identifier: a.id, content: c,
                                     trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, a.at.timeIntervalSince(now)), repeats: false))
    }
}

@MainActor @Observable
final class Pings: NSObject, UNUserNotificationCenterDelegate {
    /// Set by a tapped ping; RootView opens it and clears it.
    var route: Ping?
    /// A check-in answered Talk: RootView opens the conversation about this task and clears it.
    var checkIn: UUID?
    /// A nudge's Start, a check-in's Done or 15 more: the action and the task.
    @ObservationIgnored var onPlan: ((String, UUID) async -> Void)?
    @ObservationIgnored private var planned: [PlanAlert]?
    @ObservationIgnored private var planning: Task<Void, Never>?
    private(set) var status: UNAuthorizationStatus?
    private(set) var asked: Bool
    var on: Bool { didSet { defaults.set(on, forKey: "pings.on"); reschedule() } }

    /// A button on the reminder that a stint has run for two hours.
    @ObservationIgnored var onReminder: ((String) async -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let center = UNUserNotificationCenter.current()
    @ObservationIgnored private var active = false // signed in

    /// Must exist before launch finishes, so a tap that launches the app is delivered.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        asked = defaults.bool(forKey: "pings.asked")
        on = defaults.object(forKey: "pings.on") as? Bool ?? true
        super.init()
        center.delegate = self
        center.setNotificationCategories(Set(Ping.allCases.map(\.category) + [StintReminder.category] + PlanNote.categories))
    }

    var shouldAsk: Bool { status == .notDetermined && !asked && on }
    var blocked: Bool { status == .denied }

    func minute(_ p: Ping) -> Int { defaults.object(forKey: p.minuteKey) as? Int ?? p.defaultMinute }
    func setMinute(_ p: Ping, _ m: Int) { defaults.set(m, forKey: p.minuteKey); reschedule() }

    func start() { active = true; reschedule() }
    func stop() { active = false; route = nil; checkIn = nil; clear(); plan([]); center.removeAllDeliveredNotifications() }

    func dismissAsk() { asked = true; defaults.set(true, forKey: "pings.asked") }

    func requestPermission() async {
        dismissAsk()
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        await update()
    }

    func reschedule() { Task { await update() } }

    func update() async {
        status = await center.notificationSettings().authorizationStatus
        guard active, on else { clear(); return }
        guard status == .authorized || status == .provisional else { return }
        // Same identifiers replace the old requests, so nothing doubles up.
        for p in Ping.allCases {
            for r in p.requests(minute: minute(p)) where active && on {
                do { try await center.add(r) } catch { PhoneSync.log.error("ping: \(error.localizedDescription, privacy: .public)") }
            }
        }
        if !active || !on { clear() } // signed out or switched off while adding
    }

    private func clear() { center.removePendingNotificationRequests(withIdentifiers: Ping.allIDs) }

    /// Schedules the plan's nudges and check-in in place of the last ones, one at a time. The first plan asks for notifications
    /// once, if nothing has asked yet.
    func plan(_ alerts: [PlanAlert]) {
        guard alerts != planned else { return }
        planned = alerts
        let prev = planning
        planning = Task {
            await prev?.value
            if !alerts.isEmpty, !asked, await center.notificationSettings().authorizationStatus == .notDetermined { await requestPermission() }
            let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("plan.") }
            center.removePendingNotificationRequests(withIdentifiers: old)
            for a in alerts {
                do { try await center.add(PlanNote.request(a, now: .now)) }
                catch { PhoneSync.log.error("plan alert: \(error.localizedDescription, privacy: .public)"); planned = nil }
            }
        }
    }

    // Completion-handler forms: UIKit wants the handler called on the main thread, which the async forms don't promise.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let n = response.notification
        if n.request.content.categoryIdentifier == StintReminder.id {
            nonisolated(unsafe) let done = done // UIKit's handler; called once, on the main thread
            let action = response.actionIdentifier
            Task { @MainActor in
                await self.onReminder?(action)
                done()
            }
            return
        }
        if n.request.content.categoryIdentifier.hasPrefix("plan."), let id = (n.request.content.userInfo["task"] as? String).flatMap(UUID.init) {
            nonisolated(unsafe) let done = done // as above
            let action = response.actionIdentifier
            Task { @MainActor in
                if action == PlanNote.talk { self.checkIn = id } else if action != UNNotificationDefaultActionIdentifier { await self.onPlan?(action, id) }
                done()
            }
            return
        }
        guard let ping = Ping(rawValue: n.request.content.categoryIdentifier) else { done(); return }
        switch Ping.response(action: response.actionIdentifier, sent: n.date, now: .now) {
        case .open: Task { @MainActor in self.route = ping }
        case .snooze: center.add(ping.snooze)
        case .ignore: break
        }
        done()
    }
}

/// "Still working?" after two unbroken hours of a stint this phone records: it can't tell when you walk away.
@MainActor
enum StintReminder {
    nonisolated static let id = "stint.reminder", stillAction = "still", stopAction = "stop"
    nonisolated static let after: TimeInterval = 2 * 3600
    static let stillKey = "reminder.stillAt"

    nonisolated static var category: UNNotificationCategory {
        UNNotificationCategory(identifier: id, actions: [UNNotificationAction(identifier: stillAction, title: "Still working", options: []),
                                                         UNNotificationAction(identifier: stopAction, title: "Stop", options: [])], intentIdentifiers: [])
    }

    /// Two hours from the last start, resume or "Still working"; nil when nothing of ours is counting.
    nonisolated static func due(_ r: RunningSession?, still: Date?) -> Date? {
        guard let r, r.onPhone, !r.onBreak else { return nil }
        return max(r.startedAt, r.events.last { $0.type == .breakEnd }?.at ?? r.startedAt, still ?? r.startedAt).addingTimeInterval(after)
    }

    /// Off the main thread, in order: these calls wait for the notification service, which can take a minute after a restart.
    private static let queue = DispatchQueue(label: "dev.stint.reminder")
    private static var last: Date??

    static func update(running: RunningSession?, defaults: UserDefaults) {
        let due = due(running, still: defaults.object(forKey: stillKey) as? Date)
        guard last != .some(due) else { return }
        last = .some(due)
        queue.async {
            let center = UNUserNotificationCenter.current()
            guard let due else {
                center.removePendingNotificationRequests(withIdentifiers: [id])
                center.removeDeliveredNotifications(withIdentifiers: [id])
                return
            }
            guard due > .now else { return } // already shown
            let c = UNMutableNotificationContent()
            c.title = "Still working?"
            c.body = "Your iPhone has been tracking for 2 hours without a break."
            c.sound = .default; c.categoryIdentifier = id
            center.add(UNNotificationRequest(identifier: id, content: c,
                                             trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, due.timeIntervalSinceNow), repeats: false))) { error in
                // Not allowed yet, say: try again at the next refresh.
                if error != nil { Task { @MainActor in last = nil } }
            }
        }
    }
}
