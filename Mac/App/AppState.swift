import StintData
import AppKit
import SwiftData
import SwiftUI
import Core
import os

struct Nudge: Equatable { var bundleID: String; var host: String?; var startedAt: Date }

struct TodayStats: Equatable { var focusedSec: Int; var breakLeftSec: Int }

struct SwitchUndo: Equatable { var fromID: UUID; var since: Date; var until: Date; var suggestion: SwitchSuggester.Suggestion }

/// The Mac's tracking state (spec 2026-11-26 §5): one current project, switched from the menu bar, hotkey,
/// suggestions or the phone.
@MainActor @Observable
final class AppState {
    private static let log = Logger(subsystem: "dev.stint.mac", category: "app")
    static let ownBundleID = Bundle.main.bundleIdentifier ?? "dev.stint.mac"

    var now = Date()
    private(set) var tracker = Tracker(calendar: PeriodCalendar(timeZone: .current))
    private(set) var record: SessionRecord?
    private(set) var project: Project?
    var nudge: Nudge? {
        didSet { if nudge == nil { nudgePanel.hide() } else if oldValue == nil { nudgePanel.show(self) } }
    }
    var automationDenied = false
    var hotkeyUnavailable = false

    @ObservationIgnored private let nudgePanel = NudgePanelController { AnyView(NudgeView().environment($0)) }
    @ObservationIgnored private let suggestPanel = NudgePanelController { AnyView(SuggestView().environment($0)) }
    @ObservationIgnored private var suggester = SwitchSuggester()
    var suggestion: SwitchSuggester.Suggestion? { didSet { updateSuggestPanel() } }
    var undo: SwitchUndo? { didSet { updateSuggestPanel() } }
    /// The stint the iPhone is recording (spec 2026-11-30 track from phone §5). Never set while this Mac tracks.
    private(set) var phone: RunningSession? { didSet { tickForPhone(); refreshLead() } }
    /// Whole seconds of added time leading straight into the running stint, on either device: it and they show as one.
    private(set) var lead = 0
    /// "Continue on this Mac, or keep on iPhone?" is on screen.
    private(set) var asksToContinue = false { didSet { updateSuggestPanel() } }
    /// "Keep on iPhone" was chosen; holds until the phone stops.
    @ObservationIgnored private var keptOnPhone = false
    /// Phone rows to end on the server too: the phone may not wake for hours.
    @ObservationIgnored var toClose: [UUID: Date] = [:]
    @ObservationIgnored private var phoneTimer: Timer?
    @ObservationIgnored let ctx: ModelContext
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var monitor: ActivityMonitor?
    @ObservationIgnored private var ticks = 0
    /// Sync hooks: fired after every checkpoint and after a stretch closes.
    @ObservationIgnored var onCheckpoint: (() -> Void)?
    @ObservationIgnored var onSessionClosed: (() -> Void)?
    /// Board edits saved locally; wired to SyncCoordinator.syncSoon.
    @ObservationIgnored var onTasksChanged: (() -> Void)?
    /// Live Activity hook: .start when tracking begins, .update when what the phone shows changes, .end on stop.
    @ObservationIgnored var onLive: ((LivePush) -> Void)?
    /// Stretches closed at launch after a quit or crash; their Live Activity still needs an .end once signed in.
    @ObservationIgnored var recoveredSessionIDs: [UUID] = []
    @ObservationIgnored private var lastLive: LiveSessionState?
    @ObservationIgnored private var lastClosedID: UUID?

    init(context: ModelContext) {
        ctx = context
        do { recoveredSessionIDs = try Ledger.recoverOrphans(ctx, now: .now, allowanceSec: allowanceSec) }
        catch { Self.log.error("recoverOrphans: \(error)") }
    }

    var isTracking: Bool { tracker.isTracking }
    /// What counts as current on screen, whichever device records it.
    var trackedID: UUID? { tracker.currentID ?? phone?.projectID }
    private var clock: Date { isTracking || phone != nil ? now : Date() }
    var previousProject: Project? { tracker.previousID.flatMap(findProject) }
    var activeProjects: [Project] {
        (try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.archivedAt == nil }, sortBy: [SortDescriptor(\.name)]))) ?? []
    }

    private var allowanceSec: Int { (UserDefaults.standard.object(forKey: "breakAllowanceMin") as? Int ?? 60) * 60 }
    private var calendar: PeriodCalendar { PeriodCalendar(timeZone: .current) }

    func findProject(_ id: UUID) -> Project? {
        try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.id == id })).first
    }

    static func tracked(_ p: Project) -> TrackedProject {
        TrackedProject(id: p.id, allowlist: Allowlist(entries: p.allowEntries, ownBundleID: ownBundleID), offMac: p.offMac)
    }

    // MARK: numbers

    /// Focused seconds today on one project, including the open stretch.
    func focusedToday(_ projectID: UUID) -> Int {
        let day = calendar.dayInterval(containing: clock)
        let closed = Ledger.summaries(ctx, since: day.start)
            .filter { $0.projectID == projectID && $0.startedAt < day.end }.reduce(0) { $0 + $1.focusedSec }
        let open = tracker.currentID == projectID ? (tracker.engine?.totals(at: now).focusedSec ?? 0) : 0
        return closed + open + (phone?.projectID == projectID ? phone?.totals(at: now).focusedSec ?? 0 : 0)
    }

    func todayStats() -> TodayStats {
        let day = calendar.dayInterval(containing: clock)
        let sessions = Ledger.summaries(ctx, since: day.start).filter { $0.startedAt < day.end }
        var focused = sessions.reduce(0) { $0 + $1.focusedSec }
        var breakUsed = Core.breakSec(sessions, in: day)
        if let e = tracker.engine {
            let t = e.totals(at: now)
            focused += t.focusedSec; breakUsed += t.breakSec
        }
        if let t = phone?.totals(at: now) { focused += t.focusedSec; breakUsed += t.breakSec }
        return TodayStats(focusedSec: focused, breakLeftSec: max(0, allowanceSec - breakUsed))
    }

    /// Focus time is accruing right now.
    var isFocusing: Bool { phone.map { !$0.onBreak } ?? isTracking && !tracker.onBreak && !tracker.isOffTask && !isPaused }
    /// Idle or asleep.
    var isPaused: Bool { tracker.engine.map { $0.idle || $0.asleep } ?? false }
    /// Length of the break going on now.
    var breakSec: Int { tracker.engine?.events.last { $0.type == .breakStart }.map { Int(now.timeIntervalSince($0.at)) } ?? 0 }

    /// The day as a line, from both devices' sessions.
    /// ponytail: the working day (9:00 to 17:00) and the day's plan are set on the phone and don't sync; sync them if they need to match.
    func dayLine(_ tasks: [TaskItem]) -> DayLine {
        let now = clock, start = calendar.dayInterval(containing: now).start
        let closed = (try? ctx.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.endedAt != nil && $0.startedAt >= start }))) ?? []
        var stretches = closed.flatMap { r in
            focusedStretches(start: r.startedAt, end: r.endedAt ?? r.startedAt,
                             events: (try? JSONDecoder().decode([SessionEvent].self, from: r.eventsData)) ?? [])
        }
        if let e = tracker.engine { stretches += focusedStretches(start: e.startedAt, end: now, events: e.events) }
        if let p = phone { stretches += focusedStretches(start: p.startedAt, end: now, events: p.events) }
        let b = Board.make(tasks: tasks, trackedProjectID: trackedID, now: now, calendar: calendar)
        let n = DayPlanning.counts(DayPlan(day: ""), tasks: tasks, board: b)
        return .make(stretches: stretches.map { .init(start: $0.start, end: $0.end, colorHex: "") }, ticks: [], done: n.done, total: n.total,
                     fromMinute: 9 * 60, toMinute: 17 * 60, now: now, calendar: calendar)
    }

    // MARK: actions

    /// Switches to `p`, optionally backdated (an accepted suggestion). Starts tracking when stopped.
    func switchTo(_ p: Project, at when: Date = .now) {
        guard p.archivedAt == nil else { return }
        let wasTracking = isTracking
        if let r = phone { lastLive = placeholder(r) } // the phone's Live Activity carries on as ours
        apply(tracker.switchTo(Self.tracked(p), at: when))
        if !wasTracking && isTracking { startMonitoring() }
        if phone != nil { refreshPhone(now: .now); onSessionClosed?() }
    }

    /// Phone command. False if the project isn't local or is archived. The current project is a no-op that succeeds.
    @discardableResult
    func switchTo(projectID: UUID) -> Bool {
        guard let p = findProject(projectID), p.archivedAt == nil else { return false }
        switchTo(p)
        return true
    }

    func switchToPrevious() { if let p = previousProject { switchTo(p) } }

    // MARK: board (spec 2026-11-27 §4, §6)

    func board(now: Date = .now) -> Board {
        Board.make(tasks: (try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? [], trackedProjectID: trackedID, now: now, calendar: calendar)
    }

    /// Tap flow: the card becomes current and tracking switches to its project.
    func tap(_ t: TaskItem) {
        Board.makeCurrent(t, now: .now)
        tasksChanged()
        if let p = t.project, tracker.currentID != p.id { switchTo(p) }
    }

    // MARK: the phone's stint (spec 2026-11-30 track from phone §3, §5)

    /// Brings this Mac's sessions in line with the phone's, after every pull.
    func settle(attended: Bool, now: Date = .now) {
        if isTracking { tick(at: now) } else { self.now = now }
        let since = now.addingTimeInterval(-Ledger.settleWindow), cal = calendar
        let phones = Ledger.records(ctx, device: Ledger.phone, since: since)
        let others = phones.map { $0.stint(asOf: now, cal) }
        var yielded: Project?, merged = false
        do {
            if let r = record, let e = tracker.engine, let p = project,
               let pieces = Stint(id: r.id, startedAt: e.startedAt, endedAt: nil, events: e.events)
                   .yielding(to: others, origin: Ledger.origin(of: r, in: Ledger.records(ctx, device: Ledger.mac, since: since), cal),
                             now: now, auto: true, tailMin: p.offMac ? nil : 300, othersWinTies: false) {
                lastLive = nil // the Live Activity is the phone's now: don't end it
                apply(tracker.stop(at: now))
                try Ledger.cut(ctx, r, into: pieces, now: now)
                if pieces.count > 1, pieces.last?.end == now { yielded = p }
            }
            let changed = try Ledger.settleClosed(ctx, device: Ledger.mac, others: others, now: now, calendar: cal) { r in
                findProject(r.projectID)?.offMac == false
            }
            if changed { onSessionClosed?() }
            merged = true
        } catch { Self.log.error("settle: \(error)") }

        refreshPhone(now: now)
        if let yielded, phone == nil { switchTo(yielded, at: now) } // it was in use here all along
        // After the merge, and only when it went through: trimmed time doesn't come back.
        if merged, whole({ try Ledger.trimAdded($0, recorded: recorded(now: now).map(\.span), device: Ledger.mac, now: now) }) == true {
            refreshLead(); onSessionClosed?()
        }
        offerToContinue(attended: attended, now: now)
    }

    /// Reads the phone's running stint, ending the copy here of any that something newer or midnight has ended.
    private func refreshPhone(now: Date) {
        let since = now.addingTimeInterval(-Ledger.settleWindow)
        let own = Ledger.records(ctx, device: Ledger.mac, since: since), phones = Ledger.records(ctx, device: Ledger.phone, since: since)
        var open: SessionRecord?
        for r in phones where r.endedAt == nil {
            guard let e = phoneEnd(r, own: own, phones: phones, now: now) else { open = r; continue }
            r.endedAt = e; r.endKind = StretchEnd.stopped.rawValue
            r.setTotals(sessionTotals(start: r.startedAt, end: e, events: r.events)) // not dirty: the phone owns it
            toClose[r.id] = e
        }
        ctx.saveLogged()
        phone = open.map(RunningSession.init)
        if phone == nil { keptOnPhone = false; asksToContinue = false }
    }

    /// When an open phone stint really ended: at something newer, or at midnight. nil while it is still running.
    private func phoneEnd(_ r: SessionRecord, own: [SessionRecord], phones: [SessionRecord], now: Date) -> Date? {
        let newer = own.first { $0.startedAt.timeIntervalSince(r.startedAt) >= -Stint.tie }?.startedAt
        let next = phones.first { $0.startedAt > r.startedAt }?.startedAt
        return [newer, next, r.end(asOf: now, calendar)].compactMap { $0 }.min().map { max($0, r.startedAt) }
    }

    private func offerToContinue(attended: Bool, now: Date) {
        guard let r = phone, let p = findProject(r.projectID), p.archivedAt == nil else { keptOnPhone = false; asksToContinue = false; return }
        guard attended, !keptOnPhone else { return }
        // Taken from this Mac on purpose, so it isn't grabbed straight back.
        let fromHere = Ledger.records(ctx, device: Ledger.mac, since: r.startedAt.addingTimeInterval(-60)).contains { $0.endedAt.map { abs($0.timeIntervalSince(r.startedAt)) <= Stint.tie } ?? false }
        if now.timeIntervalSince(r.startedAt) < 60, r.events.isEmpty, !fromHere, !asksToContinue {
            switchTo(p, at: r.startedAt) // just started on the phone, by someone sitting here
        } else {
            asksToContinue = true
        }
    }

    /// Nothing to do when the phone isn't recording.
    func continueHere() { if let p = phone.flatMap({ findProject($0.projectID) }) { switchTo(p) } }
    func keepOnPhone() { keptOnPhone = true; asksToContinue = false }

    /// Ends the phone's stint with a zero-length one of ours, which reaches the phone however long it is out of reach.
    func stopPhone() {
        guard let r = phone else { return }
        do {
            let m = try Ledger.openStretch(ctx, projectID: r.projectID, startedAt: .now)
            m.endedAt = m.startedAt; m.endKind = StretchEnd.stopped.rawValue
            try ctx.save()
        } catch { Self.log.error("stopPhone: \(error)"); return }
        let last = placeholder(r)
        refreshPhone(now: .now)
        onLive?(LivePush(event: .end, sessionID: r.id, attributes: nil, contentState: last))
        onSessionClosed?()
    }

    private func placeholder(_ r: RunningSession) -> LiveSessionState {
        let p = findProject(r.projectID)
        return .ended(projectName: p?.name ?? "Stint", colorHex: p?.colorHex ?? "#8E8E93", icon: p?.icon, focusedSec: r.totals(at: now).focusedSec + lead)
    }

    /// Nothing else moves the clock while this Mac isn't tracking.
    private func tickForPhone() {
        guard (phone != nil) != (phoneTimer != nil) else { return }
        phoneTimer?.invalidate(); phoneTimer = nil
        guard phone != nil else { return }
        phoneTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.phoneTick() }
        }
    }

    /// Midnight ends it even when nothing can be pulled.
    func phoneTick(at t: Date = .now) {
        guard let p = phone else { return }
        now = t
        if t >= calendar.dayInterval(containing: p.startedAt).end { refreshPhone(now: t) }
    }

    /// Signed out: the account's phone is no longer this Mac's business.
    func forgetPhone() { phone = nil; toClose = [:]; keptOnPhone = false; asksToContinue = false }

    func tasksChanged() { ctx.saveLogged(); onTasksChanged?() }

    func stop() {
        guard isTracking else { stopPhone(); return }
        apply(tracker.stop(at: .now))
        stopMonitoring()
    }

    func takeBreak() { continueHere(); run { $0.setBreak(true, at: .now) }; checkBreakAllowance() }
    func resume() { run { $0.setBreak(false, at: .now) } }

    /// "It's work: allow": on-task now, and added to the project's allowlist for good (spec §5.4).
    func allowCurrent() {
        guard let p = project, let (entry, out) = tracker.allowCurrent(at: .now) else { return }
        if !p.allowEntries.contains(entry) {
            let r = AllowRule(entry)
            ctx.insert(r); r.project = p; p.updatedAt = .now
            try? ctx.save()
        }
        apply(out)
    }

    func backToTask() {
        guard let id = tracker.engine?.lastOnTaskBundleID else { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.activate()
    }

    // MARK: added time (spec 2026-11-30 add time)

    private func refreshLead() {
        let run = tracker.engine.flatMap { e in tracker.currentID.map { ($0, e.startedAt) } } ?? phone.map { ($0.projectID, $0.startedAt) }
        lead = run.map { Ledger.leadSec(ctx, projectID: $0.0, startedAt: $0.1) } ?? 0
    }

    /// Everything recorded, by either device. The window reaches past the earliest day time can be added to (6 days before today).
    private func recorded(now: Date) -> [Taken] {
        let since = now.addingTimeInterval(-Ledger.settleWindow)
        let own = Ledger.records(ctx, device: Ledger.mac, since: since), phones = Ledger.records(ctx, device: Ledger.phone, since: since)
        func taken(_ r: SessionRecord, _ end: Date?) -> Taken {
            Taken(projectID: r.projectID, span: DateInterval(start: r.startedAt, end: max(r.startedAt, r.endedAt ?? end ?? now)))
        }
        // A running phone stint is never stale: the phone has no heartbeat, so it goes on to now.
        return (own.map { taken($0, nil) } + phones.map { taken($0, phoneEnd($0, own: own, phones: phones, now: now)) }).filter { $0.span.duration > 0 }
    }

    /// Everything that is already somebody's: recorded, or added before.
    func taken(now: Date) -> [Taken] {
        recorded(now: now) + Ledger.addedRows(ctx).map { Taken(projectID: $0.projectID, span: DateInterval(start: $0.startedAt, end: $0.endedAt!)) }
    }

    /// False if it couldn't be saved; then nothing has changed.
    func addTime(_ projectID: UUID, _ span: DateInterval) -> Bool {
        let now = Date.now
        return edit { _ = try Ledger.addTime($0, projectID: projectID, in: span, taken: recorded(now: now).map(\.span), device: Ledger.mac, now: now) }
    }
    func removeAdded(_ r: SessionRecord) -> Bool {
        let id = r.id
        return edit { c in
            guard let r = try c.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })).first else { return }
            try Ledger.removeAdded(c, r, device: Ledger.mac, now: .now)
        }
    }

    private func edit(_ f: (ModelContext) throws -> Void) -> Bool {
        checkpoint()
        guard whole(f) != nil else { return false }
        refreshLead(); pushLive(); onSessionClosed?()
        return true
    }

    /// An edit that is saved whole or not at all. It is made in a context of its own, thrown away if it fails: on macOS `rollback()`
    /// keeps the values of a failed save, and the next save would write them. Whatever is unsaved here (a checkpoint, a project
    /// being typed into, a pull halfway) is saved first, so the edit sees it; if even that fails, the edit isn't begun.
    func whole<T>(_ f: (ModelContext) throws -> T) -> T? {
        do { try ctx.save() } catch { Self.log.error("before added: \(error)"); return nil }
        let own = ModelContext(ctx.container)
        own.autosaveEnabled = false
        do {
            let done = try f(own)
            _ = Ledger.records(ctx, device: Ledger.added, since: .distantPast) // brings the rows held here up to date
            return done
        } catch { Self.log.error("added: \(error)"); return nil }
    }

    // MARK: plumbing

    private func run(checkpoint: Bool = true, _ f: (inout Tracker) -> [Tracker.Output]) {
        apply(f(&tracker), checkpoint: checkpoint)
    }

    private func apply(_ outputs: [Tracker.Output], checkpoint save: Bool = true) {
        var closed = false
        for o in outputs {
            switch o {
            case let .ended(r):
                guard let rec = record else { continue }
                do {
                    try Ledger.closeStretch(ctx, record: rec, result: r, day: calendar.dayInterval(containing: r.startedAt),
                                            allowanceSec: allowanceSec, now: .now)
                } catch { Self.log.error("closeStretch: \(error)") }
                lastClosedID = rec.id
                record = nil; project = nil; nudge = nil
                closed = true
            case let .started(id, at):
                do { record = try Ledger.openStretch(ctx, projectID: id, startedAt: at) }
                catch { Self.log.error("openStretch: \(error)") }
                project = findProject(id)
                suggester.reset(); suggestion = nil; undo = nil
            case let .offTaskStarted(bundleID, host):
                // The suggestion panel replaces the nudge for the app it is about (spec §5.4).
                if suggestion?.bundleID != bundleID || suggestion?.host != host {
                    nudge = Nudge(bundleID: bundleID, host: host, startedAt: Date())
                }
            case .offTaskEnded:
                nudge = nil
            }
        }
        if let n = nudge, let f = tracker.front, tracker.isOffTask, f.bundleID != n.bundleID || f.host != n.host {
            nudge = Nudge(bundleID: f.bundleID, host: f.host, startedAt: n.startedAt)
        }
        restoreNudgeIfNeeded()
        if !outputs.isEmpty { refreshLead() }
        if save || !outputs.isEmpty { checkpoint() }
        pushLive()
        // Once per apply, after the new stretch (if any) is open: a switch syncs both rows in one push.
        if closed { onSessionClosed?() }
        // A midnight split can stop an off-Mac stretch without going through stop().
        if !isTracking && timer != nil { stopMonitoring() }
    }

    private func liveState(at now: Date) -> LiveSessionState? {
        guard let e = tracker.engine, let p = project else { return nil }
        // ponytail: fetches all tasks each tick; fine for a personal board, cache if it shows up in profiles.
        return .make(projectName: p.name, colorHex: p.colorHex, icon: p.icon, focusedSec: e.totals(at: now).focusedSec + lead,
                     onBreak: e.onBreak, offTask: e.isOffTask, paused: e.idle || e.asleep, now: now, taskTitle: board(now: now).current?.title)
    }

    private func pushLive() {
        guard isTracking else {
            if let last = lastLive, let id = lastClosedID {
                onLive?(LivePush(event: .end, sessionID: id, attributes: nil,
                                 contentState: .ended(projectName: last.projectName, colorHex: last.colorHex,
                                                      icon: last.icon, focusedSec: last.focusedSec)))
            }
            lastLive = nil
            return
        }
        guard let r = record, let s = liveState(at: .now) else { return }
        if let last = lastLive {
            guard s.differs(from: last) else { return }
            onLive?(LivePush(event: .update, sessionID: r.id, attributes: nil, contentState: s))
        } else {
            onLive?(LivePush(event: .start, sessionID: r.id, attributes: LiveSessionInfo(sessionID: r.id.uuidString), contentState: s))
        }
        lastLive = s
    }

    private func startMonitoring() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        let m = ActivityMonitor(
            onFront: { [weak self] id, host in self?.observe(bundleID: id, host: host) },
            onIdle: { [weak self] v, at in self?.run { $0.setIdle(v, at: at) } },
            onSleep: { [weak self] v in self?.run { $0.setAsleep(v, at: .now) } },
            onAutomationDenied: { [weak self] denied in self?.automationDenied = denied })
        monitor = m
        m.start()
        m.reportCurrent()
        Notifier.requestAuthorization()
    }

    private func stopMonitoring() {
        timer?.invalidate(); timer = nil
        monitor?.stop(); monitor = nil
        nudge = nil; suggestion = nil; undo = nil
    }

    func observe(bundleID: String, host: String?) {
        run { $0.observe(bundleID: bundleID, host: host, at: .now) }
        if let s = suggester.observe(bundleID: bundleID, host: host, current: tracker.currentID, projects: candidates, at: .now) {
            suggestion = s
        } else if let s = suggestion, suggester.pending?.projectID != s.projectID {
            suggestion = nil // you moved away before deciding
        }
    }

    /// Test hook: the 1 s timer's body, at a chosen time.
    func tick(at when: Date) {
        now = when
        run(checkpoint: false) { $0.tick(at: when) }
        tickSuggest(at: when)
    }

    private func tickSuggest(at now: Date) {
        if let s = suggester.tick(at: now) { suggestion = s; nudge = nil }
        if let u = undo, now >= u.until { undo = nil }
    }

    func acceptSuggestion() {
        guard let s = suggestion, let to = findProject(s.projectID), let from = tracker.currentID else { return }
        suggestion = nil
        switchTo(to, at: s.since)
        undo = SwitchUndo(fromID: from, since: s.since, until: Date().addingTimeInterval(10), suggestion: s)
    }

    func staySuggestion() {
        guard let s = suggestion else { return }
        suggester.mute(s)
        suggestion = nil
        restoreNudgeIfNeeded()
    }

    func undoSwitch() {
        guard let u = undo, Date() < u.until, tracker.currentID == u.suggestion.projectID, let p = findProject(u.fromID) else { undo = nil; return }
        undo = nil
        switchTo(p, at: u.since) // the suggested stretch ends with zero length
        suggester.mute(u.suggestion) // after the switch: a new stretch resets mutes
    }

    private func updateSuggestPanel() {
        if suggestion == nil && undo == nil && !asksToContinue { suggestPanel.hide(); return }
        if suggestPanel.isShowing { suggestPanel.refit() } else { suggestPanel.show(self) } // size changes between ask and undo
    }

    /// `.offTaskStarted` fires once per spell; if the nudge was suppressed or cleared meanwhile, bring it back.
    private func restoreNudgeIfNeeded() {
        if nudge == nil, suggestion == nil, tracker.isOffTask, let f = tracker.front {
            nudge = Nudge(bundleID: f.bundleID, host: f.host, startedAt: .now)
        }
    }

    private var candidates: [SwitchSuggester.Candidate] {
        activeProjects.map { .init(id: $0.id, allowlist: Self.tracked($0).allowlist) }
    }

    /// Test hook: whether the 1 s timer and activity monitor are live.
    var isMonitoring: Bool { timer != nil && monitor != nil }

    private func tick() {
        now = Date()
        run(checkpoint: false) { $0.tick(at: .now) }
        tickSuggest(at: now)
        ticks += 1
        if ticks % 15 == 0 { checkpoint() }
        checkBreakAllowance()
    }

    private func checkpoint() {
        guard let e = tracker.engine, let r = record else { return }
        do { try Ledger.checkpoint(ctx, record: r, events: e.events, allowAdded: [], at: Date()) }
        catch { Self.log.error("checkpoint: \(error)") }
        onCheckpoint?()
    }

    private func checkBreakAllowance() {
        guard let e = tracker.engine, e.onBreak else { return }
        let today = calendar.dayInterval(containing: e.startedAt)
        let used = Ledger.breakUsedSec(ctx, in: today) + e.totals(at: now).breakSec
        let key = String(Int(today.start.timeIntervalSince1970))
        guard used >= allowanceSec, UserDefaults.standard.string(forKey: "breakWarnedDay") != key else { return }
        UserDefaults.standard.set(key, forKey: "breakWarnedDay")
        Notifier.post(title: "Break allowance used up", body: "You’ve had \(allowanceSec / 60) minutes of break today.")
    }
}
