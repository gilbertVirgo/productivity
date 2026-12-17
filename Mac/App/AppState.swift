import StintData
import AppKit
import SwiftData
import SwiftUI
import Core
import os

struct Nudge: Equatable { var bundleID: String; var host: String?; var startedAt: Date }


/// `fromID`, `toID`: tasks.
struct SwitchUndo: Equatable { var fromID: UUID; var toID: UUID; var since: Date; var until: Date; var suggestion: SwitchSuggester.Suggestion }

/// The Mac's tracking state (spec 2026-11-26 §5, 2026-12-15 §2): one current task, switched from the menu bar, hotkey,
/// suggestions or the phone.
@MainActor @Observable
final class AppState: TimelineSource {
    private static let log = Logger(subsystem: "dev.stint.mac", category: "app")
    static let ownBundleID = Bundle.main.bundleIdentifier ?? "dev.stint.mac"

    var now = Date()
    private(set) var tracker = Tracker(calendar: PeriodCalendar(timeZone: .current))
    private(set) var record: SessionRecord?
    /// The tracked task, and its group (nil: none).
    private(set) var task: TaskItem?
    var project: Project? { task?.project }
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
    /// The stint that runs, on either device. Set only when it changes, unlike `tracker` and `now`: what reads it isn't drawn every second.
    private(set) var running: RunningSession?
    /// Whole seconds of added time leading straight into the running stint, on either device: it and they show as one.
    private(set) var lead = 0
    /// Where it and they begin.
    private(set) var shownStart: Date?
    /// Counted up when rows may have changed: they aren't observed, and with tracking off nothing ticks.
    private(set) var changes = 0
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

    /// Test hook: how often each part of a screen was drawn.
    @ObservationIgnored private(set) var draws: [String: Int] = [:]
    func drew(_ part: String) {
        #if DEBUG
        draws[part, default: 0] += 1
        #endif
    }

    var isTracking: Bool { tracker.isTracking }
    /// What counts as current on screen, whichever device records it.
    /// The tracked task, whichever device records it.
    var trackedID: UUID? { tracker.currentID ?? phone?.firstTaskID }
    private var clock: Date { _ = changes; return isTracking || phone != nil ? now : Date() }
    var previousTask: TaskItem? { findTask(tracker.previousID) }
    var activeProjects: [Project] {
        (try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.archivedAt == nil }, sortBy: [SortDescriptor(\.name)]))) ?? []
    }

    private var allowanceSec: Int { (UserDefaults.standard.object(forKey: "breakAllowanceMin") as? Int ?? 60) * 60 }
    private var calendar: PeriodCalendar { PeriodCalendar(timeZone: .current) }

    func findProject(_ id: UUID) -> Project? {
        try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.id == id })).first
    }

    func findTask(_ id: UUID?) -> TaskItem? { Ledger.task(ctx, id) }

    /// Off-task checks use the task's group's list; a task with no group has none (spec 2026-12-15 §2.6).
    static func tracked(_ t: TaskItem) -> TrackedTask {
        TrackedTask(id: t.id, allowlist: t.project.map { Allowlist(entries: $0.allowEntries, ownBundleID: ownBundleID) }, offMac: t.project?.offMac ?? false)
    }

    /// Whether a stint's group is off the Mac. nil: neither its task nor its project is here.
    private func offMac(_ r: SessionRecord) -> Bool? {
        if let t = findTask(r.firstTaskID) { return t.project?.offMac ?? false }
        return r.projectID.flatMap(findProject)?.offMac
    }

    // MARK: numbers

    /// Focused seconds today on one task, including the running stint.
    func focusedToday(task id: UUID) -> Int {
        let day = calendar.dayInterval(containing: clock)
        let closed = Ledger.parts(ctx, since: day.start).filter { $0.taskID == id && $0.stintStart < day.end }.reduce(0) { $0 + $1.totals.focusedSec }
        let open = tracker.currentID == id ? (tracker.engine?.totals(at: now).focusedSec ?? 0) : 0
        return closed + open + (phone?.firstTaskID == id ? phone?.totals(at: now).focusedSec ?? 0 : 0)
    }

    /// Idle or asleep.
    var isPaused: Bool { tracker.engine.map { $0.idle || $0.asleep } ?? false }
    /// Length of the break going on now.
    var breakSec: Int { tracker.engine?.events.last { $0.type == .breakStart }.map { Int(now.timeIntervalSince($0.at)) } ?? 0 }

    // MARK: actions

    /// Switches to `t`, optionally backdated (an accepted suggestion): one stint ends and the next starts at the same instant.
    /// Starts tracking when stopped.
    func switchTo(_ t: TaskItem, at when: Date = .now) {
        guard t.deletedAt == nil, t.project?.archivedAt == nil else { return }
        let wasTracking = isTracking
        if let r = phone { lastLive = placeholder(r) } // the phone's Live Activity carries on as ours
        apply(tracker.switchTo(Self.tracked(t), at: when))
        if !wasTracking && isTracking { startMonitoring() }
        if phone != nil { refreshPhone(now: .now); onSessionClosed?() }
    }

    /// Start with no task: a new Untitled one, named later (spec 2026-12-15 §2.2).
    func startUntitled(in group: Project? = nil, at when: Date = .now) {
        let t = Board.untitled(project: group, in: ctx, now: when)
        tasksChanged()
        switchTo(t, at: when)
    }

    /// Phone command. False if the task isn't local, is deleted or its group archived. The current task is a no-op that succeeds.
    @discardableResult
    func switchTo(taskID: UUID) -> Bool {
        guard let t = findTask(taskID), t.deletedAt == nil, t.project?.archivedAt == nil else { return false }
        switchTo(t)
        return true
    }

    func switchToPrevious() { if let t = previousTask { switchTo(t) } }

    // MARK: board (spec 2026-11-27 §4, §6)

    func board(now: Date = .now) -> Board {
        Board.make(tasks: (try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? [], trackedTaskID: trackedID, now: now, calendar: calendar)
    }

    /// Tap flow: the card becomes current and tracking switches to it.
    func tap(_ t: TaskItem) {
        Board.makeCurrent(t, now: .now)
        tasksChanged()
        if tracker.currentID != t.id { switchTo(t) }
    }

    // MARK: the phone's stint (spec 2026-11-30 track from phone §3, §5)

    /// Brings this Mac's sessions in line with the phone's, after every pull.
    func settle(attended: Bool, now: Date = .now) {
        if isTracking { tick(at: now) } else { self.now = now }
        let since = now.addingTimeInterval(-Ledger.settleWindow), cal = calendar
        let phones = Ledger.records(ctx, device: Ledger.phone, since: since)
        let others = phones.map { $0.stint(asOf: now, cal) }
        var yielded: (task: TaskItem, piece: SessionRecord, onBreak: Bool)?, merged = false
        do {
            if let r = record, let e = tracker.engine, let p = task,
               let pieces = Stint(id: r.id, startedAt: e.startedAt, endedAt: nil, events: e.events)
                   .yielding(to: others, origin: Ledger.origin(of: r, in: Ledger.records(ctx, device: Ledger.mac, since: since), cal),
                             now: now, auto: true, tailMin: p.project?.offMac == true ? nil : 300, othersWinTies: false) {
                lastLive = nil // the Live Activity is the phone's now: don't end it
                let onBreak = e.onBreak
                apply(tracker.stop(at: now))
                let made = try Ledger.cut(ctx, r, into: pieces, now: now)
                if pieces.count > 1, pieces.last?.end == now, let last = made.last, last.startedAt == pieces.last?.start { yielded = (p, last, onBreak) }
            }
            let changed = try Ledger.settleClosed(ctx, device: Ledger.mac, others: others, now: now, calendar: cal) { r in offMac(r) == false }
            if changed { onSessionClosed?() }
            merged = true
        } catch { Self.log.error("settle: \(error)") }

        refreshPhone(now: now)
        if let yielded, phone == nil { goOn(yielded.task, from: yielded.piece, onBreak: yielded.onBreak, at: now) } // in use here all along
        // After the merge, and only when it went through: trimmed time doesn't come back.
        if merged, whole({ try Ledger.trimAdded($0, recorded: recorded(now: now, sure: true).map(\.span), device: Ledger.mac, now: now) }) == true {
            refreshLead(); onSessionClosed?()
        }
        changes += 1 // and what the pull brought
        offerToContinue(attended: attended, now: now)
    }

    /// Tracks on in the piece the merge just cut off the stint, as that stint: from where the phone's stint ended, not from now, so a
    /// stint the phone began meanwhile stays newer (item 5). The piece was never pushed.
    private func goOn(_ p: TaskItem, from piece: SessionRecord, onBreak: Bool, at now: Date) {
        let out = tracker.resume(Self.tracked(p), from: piece.startedAt, events: piece.events, onBreak: onBreak, at: now)
        guard out.contains(where: { if case .started = $0 { true } else { false } }) else { apply(out); return switchTo(p, at: now) } // as before
        ctx.delete(piece)
        apply(out)
        startMonitoring()
    }

    /// Reads the phone's running stint, ending the copy here of any that something newer or midnight has ended.
    private func refreshPhone(now: Date) {
        let since = now.addingTimeInterval(-Ledger.settleWindow)
        let own = Ledger.records(ctx, device: Ledger.mac, since: since), phones = Ledger.records(ctx, device: Ledger.phone, since: since)
        var open: SessionRecord?
        for r in phones where r.endedAt == nil {
            guard let e = Ledger.phoneEnd(r, own: own, phones: phones, now: now, calendar: calendar) else { open = r; continue }
            r.endedAt = e; r.endKind = StretchEnd.stopped.rawValue
            r.setTotals(sessionTotals(start: r.startedAt, end: e, events: r.events)) // not dirty: the phone owns it
            toClose[r.id] = e
        }
        ctx.saveLogged()
        phone = open.map(RunningSession.init)
        if phone == nil { keptOnPhone = false; asksToContinue = false }
    }

    private func offerToContinue(attended: Bool, now: Date) {
        // ponytail: a stint from a phone without tasks can't be continued here; gone once both run this build.
        guard let r = phone, let p = findTask(r.firstTaskID), p.project?.archivedAt == nil else { keptOnPhone = false; asksToContinue = false; return }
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
    func continueHere() { if let t = findTask(phone?.firstTaskID) { switchTo(t) } }
    func keepOnPhone() { keptOnPhone = true; asksToContinue = false }

    /// Ends the phone's stint with a zero-length one of ours, which reaches the phone however long it is out of reach.
    func stopPhone() {
        guard let r = phone else { return }
        do {
            let m = try Ledger.openStretch(ctx, taskID: r.firstTaskID, projectID: r.firstTaskID == nil ? r.projectID : nil, startedAt: .now)
            m.endedAt = m.startedAt; m.endKind = StretchEnd.stopped.rawValue
            try ctx.save()
        } catch { Self.log.error("stopPhone: \(error)"); return }
        let last = placeholder(r)
        refreshPhone(now: .now)
        onLive?(LivePush(event: .end, sessionID: r.id, attributes: nil, contentState: last))
        onSessionClosed?()
    }

    private func placeholder(_ r: RunningSession) -> LiveSessionState {
        let t = findTask(r.firstTaskID), p = t?.project ?? r.projectID.flatMap(findProject)
        return .ended(projectName: p?.name ?? t?.shownTitle ?? "Stint", colorHex: p?.colorHex ?? WidgetSnapshot.noGroupColor, icon: p?.icon,
                      focusedSec: r.totals(at: now).focusedSec + lead)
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

    /// "It's work: allow": on-task now, and added to the group's allowlist for good (spec §5.4).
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

    private var current: RunningSession? {
        guard let e = tracker.engine, let p = tracker.currentID else { return phone }
        return RunningSession(id: record?.id ?? p, projectID: nil, firstTaskID: p, startedAt: e.startedAt, lastSeen: .distantFuture, events: e.events)
    }

    private func refreshLead() {
        let run = current
        if run != running { running = run }
        lead = run.map { Ledger.leadSec(ctx, taskID: $0.firstTaskID, projectID: $0.projectID, startedAt: $0.startedAt) } ?? 0
        shownStart = run.map { Ledger.chainStart(ctx, taskID: $0.firstTaskID, projectID: $0.projectID, startedAt: $0.startedAt) }
    }

    /// A task's title, else a group's name: the forms' words.
    func name(_ id: UUID) -> String { findTask(id)?.shownTitle ?? findProject(id)?.name ?? "Another group" }

    /// What the dial's "since" opens. nil with nothing running, and on a break.
    var earlier: Earlier? {
        guard let r = running, let start = shownStart, !r.onBreak else { return nil }
        return Earlier(id: r.id, taskID: r.firstTaskID, projectID: r.projectID, start: start)
    }

    /// What the dial says of the stint that runs.
    var dial: (sec: Int, since: String)? { running?.dial(lead: lead, start: shownStart, at: now) }

    /// Everything recorded, by either device.
    private func recorded(now: Date, sure: Bool = false) -> [Taken] { Ledger.recordedOnMac(ctx, sure: sure, now: now, calendar: calendar) }

    /// Everything that is already somebody's: recorded, or added before.
    /// Words only: named for the task or group the time counts for now (R12). `addTime` reads `recorded(now:)`.
    func taken(now: Date) -> [Taken] {
        Ledger.credited(recorded(now: now) + Ledger.addedRows(ctx).map { Taken(projectID: $0.projectID, taskID: $0.firstTaskID, span: DateInterval(start: $0.startedAt, end: $0.endedAt!)) },
                        moves: Ledger.moves(ctx), group: Ledger.groups(ctx))
    }

    /// False if it couldn't be saved; then nothing has changed. With `taskID`, the time is the task's.
    func addTime(_ projectID: UUID?, _ span: DateInterval, taskID: UUID? = nil) -> Bool {
        let now = Date.now
        return edit { _ = try Ledger.addTime($0, projectID: projectID, in: span, taken: recorded(now: now).map(\.span), device: Ledger.mac, now: now, taskID: taskID) }
    }

    private func edit(_ f: (ModelContext) throws -> Void) -> Bool {
        checkpoint()
        guard whole(f) != nil else { return false }
        refreshLead(); changes += 1; pushLive(); onSessionClosed?()
        return true
    }

    /// nil if it couldn't be saved; then nothing has changed.
    func whole<T>(_ f: (ModelContext) throws -> T) -> T? {
        do { return try Ledger.whole(ctx, f) } catch { Self.log.error("added: \(error)"); return nil }
    }

    // MARK: the timeline (spec 2026-12-15 §3)

    var context: ModelContext { ctx }
    var device: String { Ledger.mac }

    /// Every device's finished stints and added time that started on `day`. Drawn again on `changes`.
    func recorded(day: Date) -> [Recorded] {
        _ = changes
        return Ledger.recorded(ctx, day: calendar.dayInterval(containing: day))
    }

    func recordedSpans(now: Date) -> [DateInterval] { recorded(now: now).map(\.span) }

    /// At `now` as given: the timeline is drawn each minute, not each second.
    func runningBar(at now: Date) -> RunningBar? {
        running.map { RunningBar(start: $0.startedAt, taskID: $0.firstTaskID, focusedSec: $0.totals(at: now).focusedSec, canStartEarlier: earlier != nil) }
    }

    func save(_ f: (ModelContext) throws -> TimelineEdit) -> TimelineEdit? {
        checkpoint()
        guard let e = whole(f) else { return nil }
        refreshLead(); changes += 1; pushLive(); onSessionClosed?()
        return e
    }

    func weekTotals(now: Date) -> [(name: String, sec: Int)] {
        let week = calendar.weekInterval(containing: now), group = Ledger.groups(ctx)
        var sessions = Ledger.summaries(ctx, since: week.start)
        if let r = running { sessions.append(r.summary(at: now, group: group)) }
        let groups = activeProjects.map { WidgetSnapshot.ProjectGoals(id: $0.id, name: $0.name, colorHex: $0.colorHex, weeklyHoursGoal: nil, dailyHoursGoal: nil, dailyGoalDays: []) }
        return WidgetSnapshot.build(projects: groups, sessions: sessions, pointsToday: 0, now: now, calendar: calendar).lines.map { ($0.name, $0.weekFocusedSec) }
    }

    func stopRunning() { if isTracking { stop() } else if phone != nil { stopPhone() } }

    // MARK: plumbing

    func run(checkpoint: Bool = true, _ f: (inout Tracker) -> [Tracker.Output]) {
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
                record = nil; task = nil; nudge = nil
                closed = true
            case let .started(id, at):
                do { record = try Ledger.openStretch(ctx, taskID: id, startedAt: at) }
                catch { Self.log.error("openStretch: \(error)") }
                task = findTask(id)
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
        if !outputs.isEmpty || current != running { refreshLead() }
        if save || !outputs.isEmpty { checkpoint() }
        pushLive()
        // Once per apply, after the new stretch (if any) is open: a switch syncs both rows in one push.
        if closed { changes += 1; onSessionClosed?() }
        // A midnight split can stop an off-Mac stretch without going through stop().
        if !isTracking && timer != nil { stopMonitoring() }
    }

    private func liveState(at now: Date) -> LiveSessionState? {
        guard let e = tracker.engine, let t = task else { return nil }
        let p = t.project
        return .make(projectName: p?.name ?? t.shownTitle, colorHex: p?.colorHex ?? WidgetSnapshot.noGroupColor, icon: p?.icon,
                     focusedSec: e.totals(at: now).focusedSec + lead, onBreak: e.onBreak, offTask: e.isOffTask, paused: e.idle || e.asleep,
                     now: now, taskTitle: p == nil ? nil : t.shownTitle)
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
        if let s = suggester.observe(bundleID: bundleID, host: host, current: project?.id, projects: candidates, at: .now) {
            suggestion = s
        } else if let s = suggestion, suggester.pending?.projectID != s.projectID {
            suggestion = nil // you moved away before deciding
        }
    }

    /// Test hook: what the 1 s timer does each second, at a chosen time.
    func tick(at when: Date) {
        now = when
        run(checkpoint: false) { $0.tick(at: when) }
        tickSuggest(at: when)
    }

    private func tickSuggest(at now: Date) {
        if let s = suggester.tick(at: now) { suggestion = s; nudge = nil }
        if let u = undo, now >= u.until { undo = nil }
    }

    /// Tasks of the suggested group to switch to, the board's order: active first.
    func suggestedTasks() -> [TaskItem] {
        guard let id = suggestion?.projectID else { return [] }
        let b = board()
        return (b.active + b.pending).filter { $0.project?.id == id }
    }

    /// Switches to `t`, a task of the suggested group; nil: a new Untitled one in it.
    func acceptSuggestion(_ t: TaskItem? = nil) {
        guard let s = suggestion, let group = findProject(s.projectID), let from = tracker.currentID else { return }
        suggestion = nil
        if let t { switchTo(t, at: s.since) } else { startUntitled(in: group, at: s.since) }
        guard let to = tracker.currentID, to != from else { return }
        undo = SwitchUndo(fromID: from, toID: to, since: s.since, until: Date().addingTimeInterval(10), suggestion: s)
    }

    func staySuggestion() {
        guard let s = suggestion else { return }
        suggester.mute(s)
        suggestion = nil
        restoreNudgeIfNeeded()
    }

    func undoSwitch() {
        guard let u = undo, Date() < u.until, tracker.currentID == u.toID, let p = findTask(u.fromID) else { undo = nil; return }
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
        activeProjects.map { .init(id: $0.id, allowlist: Allowlist(entries: $0.allowEntries, ownBundleID: Self.ownBundleID)) }
    }

    /// Test hook: whether the 1 s timer and activity monitor are live.
    var isMonitoring: Bool { timer != nil && monitor != nil }

    /// The 1 s timer's body. Saves every 15th time.
    func tick() {
        now = Date()
        run(checkpoint: false) { $0.tick(at: .now) }
        tickSuggest(at: now)
        ticks += 1
        if ticks % 15 == 0 { checkpoint(); followPlannedBreaks() }
        checkBreakAllowance()
    }

    /// A planned break starts and ends the break of a stint tracked here (spec §4.2).
    private func followPlannedBreaks() {
        let now = Date(), after = breaksCheckedAt
        breaksCheckedAt = now
        guard let e = tracker.engine else { return }
        let breaks = (Planning.record(ctx, day: now)?.breaks ?? []).map { (start: $0.start, minutes: $0.minutes) }
        switch Planned.breakEdge(breaks, after: after, now: now) {
        case .start? where !e.onBreak: takeBreak()
        case .end? where e.onBreak: resume()
        default: break
        }
    }
    @ObservationIgnored private var breaksCheckedAt = Date()
    /// The conversation open in the window, if any (spec §4.2).
    var talk: TalkMode?
    /// Its first words, when a check-in's Talk opened it.
    var talkOpener: String?
    /// Opens the window; set by the menu bar, which can.
    @ObservationIgnored var openMain: (() -> Void)?

    // MARK: nudges and check-ins (spec §5)

    /// The nudge or check-in on show, in a panel by the menu bar.
    var planAlert: PlanAlert? {
        didSet { if planAlert == nil { planPanel.hide() } else if planPanel.isShowing { planPanel.refit() } else { planPanel.show(self) } }
    }
    @ObservationIgnored private let planPanel = NudgePanelController { AnyView(PlanAlertView().environment($0)) }
    @ObservationIgnored private var planCheckedAt = Date()
    @ObservationIgnored private var planTimer: Timer?

    /// Looks every 15 s, tracking or not.
    func watchPlan() {
        planTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in Task { @MainActor in self?.checkPlan() } }
    }

    /// Shows an alert whose time came since the last look, as the plan stands now: a moved block moves its nudge. One that no
    /// longer applies (its task started, or stopped running) goes.
    func checkPlan(at now: Date = .now) {
        if let a = planAlert, (a.kind == .nudge) == (trackedID == a.task) { planAlert = nil }
        let due = Planning.alerts(ctx, running: trackedID, started: tracker.engine?.startedAt, now: planCheckedAt).last { $0.at <= now }
        planCheckedAt = now
        if let due { planAlert = due }
        stopIfUnanswered(now)
    }

    /// A check-in left unanswered stops the task at its end (spec §5): what ran on after it counts for nothing.
    private func stopIfUnanswered(_ now: Date) {
        guard isTracking, let started = tracker.engine?.startedAt,
              let end = Planning.overdue(ctx, running: tracker.currentID, started: started, now: now), end > started else { return }
        planAlert = nil
        stop()
        let stopped = Date.now
        _ = save { try Ledger.remove($0, [DateInterval(start: end, end: max(end, stopped))], device: Ledger.mac, now: stopped) }
    }

    /// A nudge's Start: switches, if something else is running.
    func startPlanned(_ id: UUID) {
        planAlert = nil
        if let t = findTask(id), t.deletedAt == nil { tap(t) }
    }

    /// Done starts the next block (or stops, with none) if the task is still the one running; 15 more stretches only its block.
    func checkIn(_ a: CheckIn.Answer, task: UUID) {
        planAlert = nil
        let next = Planning.answer(a, task: task, ctx, now: .now, workday: Workday.both)
        tasksChanged()
        guard a == .done, trackedID == task else { return }
        if let next { tap(next) } else { stopRunning() }
    }

    /// Talk: the conversation opens on "How much longer?" Nothing moves until you say (decision 37).
    func talkAbout(_ task: UUID) {
        planAlert = nil
        talkOpener = Planning.opener(ctx, task: task, now: .now, workday: Workday.both)
        talk = .plan
        NSApp.activate(); openMain?()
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
