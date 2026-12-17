import Foundation
import SwiftData
import Supabase
import StintData
import Core
import os
import WidgetKit
import ActivityKit
import AuthenticationServices
import UIKit

/// The phone's sync: auth, push/pull through the shared SyncEngine, its own stints, the session feed, and commands to the Mac.
@MainActor @Observable
final class PhoneSync {
    enum State: Equatable { case signedOut, signingIn, signedIn(email: String) }
    static let log = Logger(subsystem: "dev.stint.ios", category: "sync")

    var state: State = .signedOut
    var lastSync: Date?
    var lastError: String?
    var running: RunningSession? { didSet { setLead() } } // on every set, equal or not: `rebuild` relies on it after an edit
    /// Seconds of added time leading straight into the running stint: it and they show as one.
    private(set) var lead = 0
    /// Where it and they begin.
    private(set) var shownStart: Date?
    var snapshot: WidgetSnapshot?
    @ObservationIgnored private var feed = SessionFeed()
    /// Focused stretches of today's closed sessions; the running one is added as it is drawn.
    private var closedStretches: [DayLine.Stretch] = []
    /// "Waiting for your Mac…" while a command is pending; afterwards the rejection or "Mac not reachable".
    var commandStatus: String?
    var waiting = false
    /// A Stop or switch is in flight: what to show meanwhile (`.some(nil)` = stopped). Refreshes
    /// hold off until it settles, so widgets and the Live Activity only ever see what the server confirmed.
    private var optimistic: RunningSession??
    /// The Mac stint a Stop ended, and when: until the feed hears of it, an edit's rebuild puts it back as running.
    @ObservationIgnored var stopped: (id: UUID, at: Date)?
    let configured: Bool
    let cal = PeriodCalendar(timeZone: .current)
    @ObservationIgnored let live = LiveActivities()
    /// The plan's nudges and check-in still to come; wired to Pings.
    @ObservationIgnored var onPlanAlerts: (([PlanAlert]) -> Void)?
    static let deviceIDKey = "deviceID"

    @ObservationIgnored private let ctx: ModelContext
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let client: SupabaseClient?
    @ObservationIgnored private let engine: SyncEngine?
    @ObservationIgnored private var userID: UUID?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var syncing = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var loggedGroupMissing = false
    @ObservationIgnored private var activeTask: Task<Void, Never>? // serializes setActive so a late stop can't land after a start
    @ObservationIgnored private var resumed: Task<Void, Never>?
    @ObservationIgnored private var generation = 0 // bumped on sign-out so in-flight passes discard their results
    @ObservationIgnored private var shownDay: Date?

    init(context: ModelContext, defaults: UserDefaults = .standard, info: [String: Any]? = Bundle.main.infoDictionary) {
        ctx = context; self.defaults = defaults
        client = SyncConfig.client(info: info)
        engine = client.map { SyncEngine(client: $0, context: context, defaults: defaults, pushesProfile: false, device: Ledger.phone) }
        feed = defaults.data(forKey: Self.feedKey).flatMap { try? JSONDecoder().decode(SessionFeed.self, from: $0) } ?? SessionFeed()
        configured = client != nil
        resumed = Task { await resume() }
    }

    // MARK: auth

    private func resume() async {
        // `session` throws offline with an expired token; the stored session still says who is signed in, and the next refresh retries.
        // The stored one first: a café network that swallows the refresh mustn't keep the screen from opening.
        guard let client else { return }
        var user = client.auth.currentSession?.user
        if user == nil { user = (try? await client.auth.session)?.user }
        guard let user else { return }
        signedIn(user)
        await setActive(true)
    }

    private func signedIn(_ user: User) {
        switch ownerCheck(stored: defaults.string(forKey: Self.ownerKey), current: user.id) {
        case .ok: break
        case .claim: defaults.set(user.id.uuidString, forKey: Self.ownerKey)
        case .mismatch: // another account's cache: never mix it into this one
            do { try Self.wipe(ctx, defaults: defaults) } catch { Self.log.error("wipe: \(error.localizedDescription, privacy: .public)") }
            snapshot = nil; running = nil; closedStretches = []; feed = SessionFeed(); publish()
            defaults.set(user.id.uuidString, forKey: Self.ownerKey)
        }
        state = .signedIn(email: user.email ?? ""); userID = user.id
    }
    static let ownerKey = "phoneOwnerUserID"

    static let feedKey = "sessionFeed", pendingKey = "pendingAction"

    /// Dirty rows the phone itself edits (tasks, points, its own stints, added time); signing out would lose them.
    func unsyncedCount() -> Int { Self.unsyncedCount(ctx) }
    static func unsyncedCount(_ ctx: ModelContext) -> Int {
        let t = ((try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? []).filter(\.isDirty).count
        let p = ((try? ctx.fetch(FetchDescriptor<PointEvent>())) ?? []).filter(\.isDirty).count
        let s = Ledger.records(ctx, device: Ledger.phone, since: .distantPast).filter { $0.isDirty || $0.endedAt == nil }.count
        let a = Ledger.records(ctx, device: Ledger.added, since: .distantPast).filter(\.isDirty).count // removals too
        let m = ((try? ctx.fetch(FetchDescriptor<TimeMove>())) ?? []).filter(\.isDirty).count
        return t + p + s + a + m
    }

    /// Best-effort push before the sign-out confirmation; returns what is still unsynced.
    func flushForSignOut() async -> Int {
        if let engine, let userID { try? await engine.push(userID: userID) }
        return unsyncedCount()
    }

    func sendCode(email: String) async {
        guard let client else { return }
        lastError = nil
        do { try await client.auth.signInWithOTP(email: email); state = .signingIn }
        catch { lastError = error.localizedDescription }
    }

    func signInWithApple(_ result: Result<ASAuthorization, Error>, nonce: String) async {
        guard let client else { return }
        lastError = nil
        do {
            let auth = try result.get()
            guard let cred = auth.credential as? ASAuthorizationAppleIDCredential,
                  let data = cred.identityToken, let token = String(data: data, encoding: .utf8) else {
                lastError = "Apple didn't return an identity token."; return
            }
            let s = try await client.auth.signInWithIdToken(credentials: .init(provider: .apple, idToken: token, nonce: nonce))
            signedIn(s.user)
            await setActive(true)
            } catch let e as ASAuthorizationError where e.code == .canceled {
        } catch { lastError = error.localizedDescription }
    }

    func cancelSignIn() { lastError = nil; state = .signedOut }

    func verify(email: String, code: String) async {
        guard let client else { return }
        lastError = nil
        do {
            let r = try await client.auth.verifyOTP(email: email, token: code, type: .email)
            signedIn(r.user)
            await setActive(true)
            } catch { lastError = error.localizedDescription }
    }

    func signOut() async {
        if PhoneLedger.open(ctx) != nil { await record(.stop, at: .now) } // nothing could end it afterwards
        if let engine, let userID { try? await engine.push(userID: userID) } // before the generation bump, so the push isn't discarded
        // JWT still valid here: drop this phone's device row so the old account stops pushing to it.
        if let engine, let s = defaults.string(forKey: Self.deviceIDKey), let id = UUID(uuidString: s) { try? await engine.deleteDevice(id: id) }
        generation += 1
        debounce?.cancel(); debounce = nil
        userID = nil
        await engine?.stopRealtime()
        try? await client?.auth.signOut()
        while syncing { try? await Task.sleep(for: .milliseconds(50)) }
        do { try Self.wipe(ctx, defaults: defaults) } catch { Self.log.error("wipe: \(error.localizedDescription, privacy: .public)") }
        running = nil; snapshot = nil; closedStretches = []; feed = SessionFeed(); lastSync = nil; lastError = nil; commandStatus = nil
        await live.reconcile(running: nil, project: nil, now: .now, force: true) // the last account's activity ends
        live.forgetActivity()
        publish()
        StintReminder.update(running: nil, defaults: defaults)
        state = .signedOut
    }

    /// The phone's store is a cache of the account: signing out empties it, so the next account starts clean.
    static func wipe(_ ctx: ModelContext, defaults: UserDefaults) throws {
        func clear<M: PersistentModel>(_ t: M.Type) throws { try ctx.delete(model: t) }
        // Project first: batch-deleting a TaskItem while its project lives violates the mandatory inverse. The rest are swept per type.
        for t in StintSchema.models { try clear(t) }
        try ctx.save()
        for k in defaults.dictionaryRepresentation().keys where k.hasPrefix("sync.watermark.") { defaults.removeObject(forKey: k) }
        for k in ["profileUpdatedAt", "displayName", "breakAllowanceMin", deviceIDKey, feedKey, pendingKey] { defaults.removeObject(forKey: k) }
    }

    // MARK: sync

    /// Foreground: realtime on plus a refresh. Background: realtime off (spec §6.9: widgets refresh on foreground).
    func setActive(_ active: Bool) async {
        let prev = activeTask
        let t = Task { await prev?.value; await self.applyActive(active) }
        activeTask = t
        await t.value
    }

    private func applyActive(_ active: Bool) async {
        guard let engine, let userID else { return }
        if active {
            live.onTokens = { [weak self] t in Task { await self?.saveDevice(t) } }
            live.startObserving()
            replayUnsent()
            rebuild(now: .now) // what the phone already knows, before any network
            await show()
            await saveDevice(live.tokens) // a token that arrived before sign-in
            await engine.startRealtime(userID: userID) { [weak self] in self?.syncSoon() }
            await refresh()
        } else {
            await engine.stopRealtime()
        }
    }

    /// This phone's stable `device.id`.
    private var deviceID: UUID {
        if let s = defaults.string(forKey: Self.deviceIDKey), let id = UUID(uuidString: s) { return id }
        let id = UUID(); defaults.set(id.uuidString, forKey: Self.deviceIDKey); return id
    }

    private func saveDevice(_ t: LiveActivities.Tokens) async {
        guard let engine, let userID, t.pushToStart != nil || t.activity != nil else { return }
        let row = DeviceRow(id: deviceID, userID: userID, updatedAt: .now, platform: "ios",
                            pushToStartToken: t.pushToStart, activityToken: t.activity, activitySessionID: t.activitySessionID)
        do { try await engine.saveDevice(row) }
        catch { Self.log.error("device: \(error.localizedDescription, privacy: .public)") }
    }

    private func reconcileLive() async {
        let run = running, task = Ledger.task(ctx, run?.firstTaskID)
        var project = task?.project
        if task == nil, let pid = run?.projectID { // an old stint
            project = (try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.id == pid })))?.first
        }
        let title = task?.shownTitle
        await live.reconcile(running: run, project: project, taskTitle: title, dayRev: snapshot?.day.map(Self.rev), lead: lead, now: .now)
    }

    /// Plans by talking (spec 2026-12-15 §4.2).
    func planDay(_ r: PlanRequest) async throws -> PlanReply {
        guard let engine, userID != nil else { throw NotSignedIn() }
        return try await engine.planDay(r)
    }

    /// Every stint the feed knows: its task and focused seconds, for usual lengths.
    var pastStints: [(taskID: UUID?, sec: Int)] { feed.rows.map { ($0.firstTaskID, $0.focusedSec) } }

    func syncSoon() {
        guard userID != nil else { return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    func refresh() async {
        guard let engine, let userID else { return }
        if syncing { again = true; return }
        syncing = true; defer { syncing = false }
        let gen = generation
        repeat {
            again = false
            do {
                await finishPending()
                try await engine.push(userID: userID)
                // The running stint first: a Mac's push read after the totals would show a piece from midnight without the row
                // before it, which reads as a stint begun at midnight and trims added time. Read before, it can show twice for one refresh;
                // one the totals list closed is dropped (it would run on to now).
                let first = try await engine.runningSession(skipping: ownIDs)
                // Reaches back past the week: what the Mac did on Sunday still has to be settled on Monday.
                let rows = try await engine.totalsThenPull(since: min(cal.weekInterval(containing: .now).start, Date.now.addingTimeInterval(-Ledger.settleWindow)))
                var run = SessionFeed.running(first, after: rows)
                let wanted = Self.eventsWanted(rows.filter { !localIDs.contains($0.sessionID) }, feed: feed, moves: Ledger.moves(ctx), dayStart: cal.dayInterval(containing: .now).start,
                                               stintsDay: stintsDay.map { cal.dayInterval(containing: $0) })
                let events = try await engine.events(of: wanted)
                guard gen == generation else { return }
                guard optimistic == nil else { return } // `send` refreshes when it settles
                if let r = run, r.onPhone { adopt(r); run = nil }
                if try take(rows, running: run, events: events, read: wanted, now: .now) { again = true } // and tell the server
                lastSync = .now; lastError = nil
                await show()
                // A Mac that isn't there can't close what we took over.
                if let s = superseded(now: .now) { try await engine.closeForeign(s.session.id, at: s.end) }
            } catch {
                guard gen == generation else { return }
                lastError = error.localizedDescription
                Self.log.error("sync: \(error.localizedDescription, privacy: .public)")
            }
        } while again && gen == generation
    }

    /// Settles with what the server listed, gives back added time that was recorded after all, and shows the result.
    /// True if the server has to hear of a change. A trim that can't be saved waits for the next refresh: it stops nothing here.
    /// `read`: the stints whose events these are (nil: today's ended rows).
    func take(_ rows: [SessionTotalsRow], running run: RunningSession?, events: [SessionEventRow], read: [UUID]? = nil, now: Date) throws -> Bool {
        feed.rows = rows; feed.running = run // events: in `apply`, which keeps what was read before
        let settled = try PhoneLedger.settle(ctx, mac: settleOthers, now: now, calendar: cal)
        let trimmed = whole { try Ledger.trimAdded($0, recorded: recorded(now: now, sure: true).map(\.span), device: Ledger.phone, now: now) } ?? false
        apply(week: rows, running: run, events: events, read: read, now: now)
        return settled || trimmed
    }

    private var ownIDs: Set<UUID> { Set(Ledger.records(ctx, device: Ledger.phone, since: .distantPast).map(\.id)) }

    /// Ids of rows in the store that the feed may list too: this phone's own, and added time, removed or not.
    private var localIDs: Set<UUID> { ownIDs.union(Ledger.records(ctx, device: Ledger.added, since: .distantPast).map(\.id)) }
    /// The Mac's stints, which the phone's yield to.
    var settleOthers: [Stint] { feed.others(than: localIDs) }

    /// An open phone stint only the server still knows (the app was reinstalled): this phone records it again.
    private func adopt(_ r: RunningSession) {
        let s = SessionRecord(projectID: r.projectID, firstTaskID: r.firstTaskID, plannedMin: 0, startedAt: r.startedAt, allowData: Data("[]".utf8))
        s.id = r.id; s.device = Ledger.phone
        s.eventsData = (try? JSONEncoder().encode(r.events)) ?? s.eventsData
        s.updatedAt = r.lastSeen; s.syncedAt = r.lastSeen
        ctx.insert(s)
        ctx.saveLogged()
    }

    /// The Mac's stint when a newer one of ours has ended it and the Mac hasn't said so yet, with when that was.
    private func superseded(now: Date) -> (session: RunningSession, end: Date)? {
        guard let r = feed.running,
              let next = Ledger.records(ctx, device: Ledger.phone, since: .distantPast).first(where: { $0.startedAt.timeIntervalSince(r.startedAt) > Stint.tie })
        else { return nil }
        // Even one gone quiet long before: when it wakes it covers the sleep, and the merge ends it here (spec §4).
        return (r, next.startedAt)
    }

    /// Takes the server's feed and rebuilds what is shown from it.
    func apply(week rows: [SessionTotalsRow], running run: RunningSession?, events: [SessionEventRow] = [], read: [UUID]? = nil, now: Date) {
        feed.rows = rows; feed.running = run
        let today = cal.dayInterval(containing: now).start
        feed.keep(events, of: read ?? rows.filter { $0.endedAt != nil && $0.startedAt >= today }.map(\.sessionID), at: now)
        defaults.set(try? JSONEncoder().encode(feed), forKey: Self.feedKey)
        rebuild(now: now)
    }

    /// Rebuilds `running` and `snapshot` from the phone's own stints, the last feed, and local projects and points.
    func rebuild(now: Date) {
        do { try PhoneLedger.closeExpired(ctx, now: now, calendar: cal) } catch { Self.log.error("expire: \(error.localizedDescription, privacy: .public)") }
        let own = Ledger.records(ctx, device: Ledger.phone, since: .distantPast), ids = localIDs
        let rows = feed.rows.filter { $0.endedAt != nil && !ids.contains($0.sessionID) }, gone = superseded(now: now)
        let run = own.last { $0.endedAt == nil }.map(RunningSession.init) ?? (gone == nil ? feed.running : nil)
        if optimistic == nil { running = run }
        let finished = own.filter { $0.endedAt != nil } + Ledger.addedRows(ctx)
        let moves = Ledger.moves(ctx), group = Ledger.groups(ctx) // what counts is credited; the line, `gone` and `run` stay as recorded (R15, spec §5)
        var sessions = (rows.compactMap(feed.recorded).flatMap { Credit.parts($0, moves: moves, group: group) }
                        + Ledger.parts(ctx, since: .distantPast, moves: moves)).map(\.summary)
        if let gone { sessions.append(gone.session.summary(at: gone.end, group: group)) }
        if let run { sessions.append(run.summary(at: run.isStale(at: now) ? run.lastSeen : now, group: group)) }
        let projects = (try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.archivedAt == nil },
                                                                sortBy: [SortDescriptor(\.name)]))) ?? []
        let day = cal.dayInterval(containing: now)
        let byEvent = Dictionary(grouping: feed.events, by: \.sessionID)
        closedStretches = rows.filter { $0.startedAt >= day.start }.flatMap { r -> [DayLine.Stretch] in
            guard let end = r.endedAt else { return [] }
            let ev = (byEvent[r.sessionID] ?? []).compactMap { e in SessionEventType(rawValue: e.type).map { SessionEvent($0, at: e.at) } }
            let color = colorHex(r.firstTaskID, r.projectID)
            return focusedStretches(start: r.startedAt, end: end, events: ev).map { .init(start: $0.start, end: $0.end, colorHex: color) }
        }
        closedStretches += finished.filter { ($0.endedAt ?? .distantPast) > day.start }.flatMap { r in
            focusedStretches(start: r.startedAt, end: r.endedAt!, events: r.events).map { .init(start: $0.start, end: $0.end, colorHex: colorHex(r.firstTaskID, r.projectID)) }
        }
        if let (s, end) = gone.map({ ($0.session, $0.end) }) {
            closedStretches += focusedStretches(start: s.startedAt, end: end, events: s.events).map { .init(start: $0.start, end: $0.end, colorHex: colorHex(s.firstTaskID, s.projectID)) }
        }
        let start = day.start, end = day.end
        let ledger = ((try? ctx.fetch(FetchDescriptor<PointEvent>(predicate: #Predicate { $0.at >= start && $0.at < end }))) ?? [])
            .reduce(0) { $0 + $1.delta }
        let live = run.map { r -> Int in
            let t = r.totals(at: now)
            return t.focusedSec / 60 * PointRules.perFocusedMinute + t.offtaskSec / 60 * PointRules.perOfftaskMinute
        } ?? 0
        snapshot = WidgetSnapshot.build(
            projects: projects.map { .init(id: $0.id, name: $0.name, colorHex: $0.colorHex, weeklyHoursGoal: $0.weeklyHoursGoal,
                                           dailyHoursGoal: $0.dailyHoursGoal, dailyGoalDays: $0.dailyGoalDays) },
            sessions: sessions, pointsToday: ledger + live, now: now, calendar: cal)
    }

    private func setLead() {
        lead = running.map { Ledger.leadSec(ctx, taskID: $0.firstTaskID, projectID: $0.projectID, startedAt: $0.startedAt) } ?? 0
        shownStart = running.map { Ledger.chainStart(ctx, taskID: $0.firstTaskID, projectID: $0.projectID, startedAt: $0.startedAt) }
    }

    /// Hands the snapshot to the widgets (spec §6.9: refresh on foreground and on realtime updates), and the plan's nudges and
    /// check-in to the notifications: so they follow every edit, sync and start.
    @ObservationIgnored private var autoStopping = false

    /// A check-in left unanswered stops the phone's own task at its end (spec §5), the first time the app runs after: what ran on
    /// after the end counts for nothing. The Mac does this for its own.
    private func stopIfUnanswered() {
        guard !autoStopping, let r = running, r.onPhone,
              let end = Planning.overdue(ctx, running: r.firstTaskID, started: r.startedAt, now: .now), end > r.startedAt else { return }
        autoStopping = true
        Task {
            await send(.stop)
            let stopped = Date.now
            _ = save { try Ledger.remove($0, [DateInterval(start: end, end: max(end, stopped))], device: Ledger.phone, now: stopped) }
            autoStopping = false
        }
    }

    private func publish() {
        onPlanAlerts?(Planning.alerts(ctx, running: running?.firstTaskID, started: running?.startedAt, now: .now))
        stopIfUnanswered()
        if snapshot != nil { snapshot?.day = dayLine((try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? []) }
        guard let url = SnapshotStore.defaultURL else {
            if !loggedGroupMissing { Self.log.notice("App Group unavailable; widgets keep their placeholder"); loggedGroupMissing = true }
            return
        }
        do {
            if let s = snapshot { try SnapshotStore.write(s, to: url) } else { try? FileManager.default.removeItem(at: url) }
        } catch { Self.log.error("snapshot: \(error.localizedDescription, privacy: .public)") }
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Everything outside the app that mirrors it.
    private func show() async {
        publish()
        StintReminder.update(running: running, defaults: defaults)
        await reconcileLive()
    }

    /// A local change to the day (card done, plan made): the lock screen shouldn't wait for the server.
    fileprivate func publishDay() { if snapshot != nil, optimistic == nil { publish() } }

    /// The colour of a stint's group: its task's, else the project it was recorded under.
    private func colorHex(_ taskID: UUID?, _ projectID: UUID?) -> String {
        if let t = Ledger.task(ctx, taskID) { return t.project?.colorHex ?? WidgetSnapshot.noGroupColor }
        guard let projectID else { return WidgetSnapshot.noGroupColor }
        return (try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.id == projectID })))?.first?.colorHex ?? WidgetSnapshot.noGroupColor
    }

    /// The day as a line (spec 2026-11-30 day line).
    func dayLine(_ tasks: [TaskItem], now: Date = .now) -> DayLine {
        let board = board(tasks, now: now)
        // Done today, and what is still planned for today.
        let n = (done: board.doneToday.count, total: board.doneToday.count + Planning.planned(ctx, day: now).count)
        let live = running.map { $0.stretches(at: now, colorHex: colorHex($0.firstTaskID, $0.projectID)) } ?? []
        func minute(_ p: Ping) -> Int { defaults.object(forKey: p.minuteKey) as? Int ?? p.defaultMinute }
        return DayLine.make(stretches: closedStretches + live, ticks: board.doneToday.compactMap(\.doneAt), done: n.done, total: n.total,
                            fromMinute: minute(.morning), toMinute: minute(.evening), now: now, calendar: cal)
    }

    /// Changes when the Live Activity has something new to draw. Leaves out stretch ends, which move every second.
    nonisolated static func rev(_ d: DayLine) -> Int {
        // Not `Hasher`: its seed changes per launch, and the activity outlives the app.
        let parts = [d.done, d.total, d.ticks.count] + d.stretches.map { Int($0.start.timeIntervalSince1970) }
            + [Int(d.planFrom.timeIntervalSince1970), Int(d.planTo.timeIntervalSince1970)]
        return parts.reduce(17) { ($0 &* 31 &+ $1) & 0xFFFF_FFFF }
    }

    /// iOS wakes the app now and then so the lock screen keeps up while Stint is closed.
    func backgroundRefresh() async {
        await resumed?.value
        await refresh()
        // A cold background launch turns realtime on in `resume`.
        if UIApplication.shared.applicationState == .background { await setActive(false) }
    }

    // MARK: actions (spec 2026-11-30 track from phone §4)

    /// Someone is really recording right now: this phone, or a Mac that is there and in use.
    var isRecording: Bool { running.map { $0.onPhone || Self.macAnswers($0, now: .now) } ?? false }

    nonisolated static func macAnswers(_ r: RunningSession, now: Date) -> Bool { !r.onPhone && !r.isStale(at: now) && !r.paused }

    /// An action sent to the Mac and not settled yet. Kept on disk: if the app dies meanwhile, the phone does it on the next launch.
    struct Pending: Codable { var id: UUID, kind: String, payload: [String: String], at: Date, mac: RunningSession?, sent = false }

    func send(_ cmd: SessionCommand) async {
        guard userID != nil else { return }
        guard !waiting else { commandStatus = "Still waiting on your last request…"; return }
        let tapped = Date.now
        commandStatus = nil
        dropPending()
        guard let mac = running, Self.macAnswers(mac, now: tapped) else { await record(cmd, at: tapped); return }
        waiting = true
        let p = Pending(id: UUID(), kind: cmd.wire.kind, payload: cmd.wire.payload, at: tapped, mac: mac)
        pending = p
        let gen = generation
        let outcome = await ask(cmd, p)
        waiting = false
        guard gen == generation else { return }
        // iOS suspended us meanwhile: the Mac may have done it long ago, so find out before doing it here.
        if outcome == .unreachable, Date.now.timeIntervalSince(tapped) > 20, pending?.sent == true { syncSoon(); return }
        if outcome != .accepted {
            await record(cmd, over: mac, at: tapped)
            pending = nil
            // §6.3: an abandoned command must not run later. Best effort: past 10 s the Mac refuses it anyway.
            if let engine { Task { try? await engine.deleteCommand(p.id) } }
            commandStatus = "Recorded on your iPhone, not your Mac."
        } else { pending = nil }
    }

    /// Records on this phone. Saved first; the network, widgets and Live Activity follow.
    func record(_ cmd: SessionCommand, over mac: RunningSession? = nil, at when: Date) async {
        do {
            let mac = mac ?? running.flatMap { $0.onPhone ? nil : $0 }
            guard try Ledger.whole(ctx, { try PhoneLedger.act($0, cmd, over: mac, now: when, calendar: cal) }) else { return }
        } catch {
            commandStatus = "Couldn’t save that on your iPhone. Try again."
            Self.log.error("record: \(error.localizedDescription, privacy: .public)")
            return
        }
        optimistic = nil
        rebuild(now: .now)
        await show()
        Task { await refresh() }
    }

    /// From the reminder. Stop ends this phone's stint, and only this phone's. No waiting for the network: iOS may have just launched us for this.
    func answerReminder(_ action: String) async {
        guard let r = PhoneLedger.open(ctx) else { return }
        if action == StintReminder.stopAction {
            // The Mac may have ended or taken it over while we slept. A few seconds to hear so; without a network, go ahead.
            let tapped = Date.now, limit = ContinuousClock.now + .seconds(5)
            Task { await refresh() }
            await Task.yield()
            while syncing, ContinuousClock.now < limit { try? await Task.sleep(for: .milliseconds(50)) }
            if let now = PhoneLedger.open(ctx), now.id == r.id { await record(.stop, at: tapped) }
        }
        if action == StintReminder.stillAction {
            defaults.set(Date.now, forKey: StintReminder.stillKey)
            StintReminder.update(running: RunningSession(r), defaults: defaults)
        }
    }

    /// A nudge's Start, or a check-in's Done or 15 more (spec 2026-12-15 §5), from a notification or the strip. Awaited: iOS may
    /// have just launched us for it. Done starts the next block, or stops with none, only if the task is still the one running.
    func answerPlan(_ action: String, task: UUID) async {
        await resumed?.value
        let now = Date.now
        switch action {
        case PlanNote.start:
            guard let t = Ledger.task(ctx, task), t.deletedAt == nil else { return }
            Board.makeCurrent(t, now: now); boardChanged()
            if running?.firstTaskID != t.id || !isRecording { await send(.switchTo(taskID: t.id)) }
        case PlanNote.more:
            Planning.answer(.more, task: task, ctx, now: now, workday: Workday.both); boardChanged()
        case PlanNote.done:
            let next = Planning.answer(.done, task: task, ctx, now: now, workday: Workday.both)
            boardChanged()
            guard running?.firstTaskID == task else { return }
            if let next { Board.makeCurrent(next, now: now); boardChanged(); await send(.switchTo(taskID: next.id)) } else { await send(.stop) }
        default: break
        }
    }

    var pending: Pending? {
        get { defaults.data(forKey: Self.pendingKey).flatMap { try? JSONDecoder().decode(Pending.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.pendingKey) }
    }

    /// An action the app died on before the server had it: no Mac can have acted.
    func replayUnsent() {
        guard !waiting, let p = pending, !p.sent else { return }
        replay(p)
    }

    /// One the server had: its row is gone once the Mac has done it, and only then.
    private func finishPending() async {
        replayUnsent()
        guard !waiting, let p = pending, let engine else { return }
        let gen = generation
        guard let row = try? await engine.pendingOutcome(p.id), gen == generation, !waiting, pending?.id == p.id else { return }
        if row == .accepted { pending = nil; return }
        replay(p)
        rebuild(now: .now)
        Task { try? await engine.deleteCommand(p.id) }
    }

    /// A new action settles an old one whose outcome was never heard. Replaying a switch or Stop can't undo what the Mac did
    /// later, because that started later; a break or resume could, so those are let go.
    func dropPending() {
        guard let p = pending else { return }
        if !p.sent || p.kind == "switch" || p.kind == "stop" { replay(p); rebuild(now: .now) } else { pending = nil }
    }

    private func replay(_ p: Pending) {
        defer { pending = nil }
        guard let cmd = SessionCommand.parse(kind: p.kind, payload: p.payload) else { return }
        do { _ = try Ledger.whole(ctx) { try PhoneLedger.act($0, cmd, over: p.mac, now: p.at, calendar: cal) } } catch { Self.log.error("pending: \(error.localizedDescription, privacy: .public)") }
    }

    /// Asks a Mac that is tracking to act.
    private func ask(_ cmd: SessionCommand, _ p: Pending) async -> CommandOutcome {
        guard let engine, let userID else { return .unreachable }
        // Optimistic Stop/switch: the round trip takes ~1.5 s; if it fails, `record` does the same here.
        let before = running, gen = generation, at = Date.now
        switch cmd {
        case .stop: optimistic = .some(nil); stopped = before.map { ($0.id, at) }
        case let .switchTo(tid): optimistic = RunningSession(id: UUID(), projectID: nil, firstTaskID: tid,
                                                              startedAt: .now, lastSeen: .now, events: [])
        default: commandStatus = "Waiting for your Mac…"
        }
        if let o = optimistic {
            // The stretch that just ended stays on the line until the server lists it.
            if let before { closedStretches += before.stretches(at: at, colorHex: colorHex(before.firstTaskID, before.projectID)) }
            running = o
        }
        defer { optimistic = nil; if gen == generation { commandStatus = nil } }
        let id = p.id
        // 0.3 s polls (≈10 s total, the Mac's acceptance cutoff): the Mac usually acts within a few hundred ms.
        let work = Task { () -> CommandOutcome in
            if case .switchTo = cmd { try await engine.push(userID: userID) } // the Mac needs the task first: it may be new
            try await engine.sendCommand(cmd, id: id, userID: userID)
            pending?.sent = true
            return await awaitCommandOutcome(attempts: 33, sleep: { try? await Task.sleep(for: .milliseconds(300)) },
                                             poll: { try Task.checkCancellation(); return try await engine.command(id) })
        }
        // A bad network can hang a request for a minute.
        let limit = Task { try? await Task.sleep(for: .seconds(12)); work.cancel() }
        let outcome = (try? await work.value) ?? .unreachable
        limit.cancel()
        guard gen == generation else { return .accepted }
        if outcome == .accepted {
            // Show the new state now; the full refresh (~15 serial requests) follows.
            if let run = try? await engine.runningSession(skipping: ownIDs), gen == generation { running = run }
            else if case .stop = cmd { running = nil }
            optimistic = nil
            syncSoon()
            return .accepted
        }
        running = before
        return outcome
    }
}

// MARK: added time (spec 2026-11-30 add time)

extension PhoneSync {
    /// Everything recorded, by either device.
    private func recorded(now: Date, sure: Bool = false) -> [Taken] {
        Ledger.recordedOnPhone(ctx, feed: feed, mine: localIDs, sure: sure, now: now, calendar: cal)
    }

    /// Everything that is already somebody's: recorded, or added before.
    /// Named for the task or group it counts for (R12).
    func taken(now: Date) -> [Taken] {
        Ledger.credited(recorded(now: now) + Ledger.addedRows(ctx).map { Taken(projectID: $0.projectID, taskID: $0.firstTaskID, span: DateInterval(start: $0.startedAt, end: $0.endedAt!)) },
                        moves: Ledger.moves(ctx), group: Ledger.groups(ctx))
    }

    /// What the dial's "since" opens. nil with nothing running, on a break, while the Mac is asked to act, and once it is quiet.
    func earlier(at now: Date) -> Earlier? {
        guard let r = running, let start = shownStart, !r.onBreak, !r.isStale(at: now), !waiting, optimistic == nil, pending == nil else { return nil }
        return Earlier(id: r.id, taskID: r.firstTaskID, projectID: r.projectID, start: start)
    }

    /// What the dial says of the stint that runs. It stands still once the Mac is quiet.
    func dial(at now: Date) -> (sec: Int, since: String)? {
        running.map { $0.dial(lead: lead, start: shownStart, at: $0.isStale(at: now) ? $0.lastSeen : now) }
    }

    /// A task's title, else a group's name: the forms' words.
    func name(_ id: UUID) -> String {
        Ledger.task(ctx, id)?.shownTitle ?? (try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.id == id })))?.first?.name ?? "Another group"
    }

    /// False if it couldn't be saved; then nothing has changed.
    func addTime(_ projectID: UUID?, _ span: DateInterval, taskID: UUID? = nil) -> Bool {
        let now = Date.now
        return edit { _ = try Ledger.addTime($0, projectID: projectID, in: span, taken: recorded(now: now).map(\.span), device: Ledger.phone, now: now, taskID: taskID) }
    }

    private func edit(_ f: (ModelContext) throws -> Void) -> Bool {
        guard whole(f) != nil else { return false }
        let shown = running
        rebuild(now: .now)
        // The Mac has switched or stopped when asked, and the feed is still to hear of it: `rebuild` put back what ran before.
        if optimistic == nil, let old = running, !old.onPhone, old.id != shown?.id, shown?.onPhone != true {
            let end = shown?.startedAt ?? (stopped?.id == old.id ? stopped!.at : .now)
            closedStretches += old.stretches(at: end, colorHex: colorHex(old.firstTaskID, old.projectID))
            running = shown
        }
        Task {
            if optimistic == nil { await show() } // otherwise `send` shows it when it settles
            await refresh()
        }
        return true
    }

    /// nil if it couldn't be saved; then nothing has changed.
    private func whole<T>(_ f: (ModelContext) throws -> T) -> T? {
        do { return try Ledger.whole(ctx, f) } catch { Self.log.error("added: \(error.localizedDescription, privacy: .public)"); return nil }
    }
}

// MARK: change the project of recorded time (spec 2026-12-01)

extension PhoneSync {
    /// Which Mac stints' events to read (R1): today's (the day line), the day Stints shows, and any a move splits. Each until
    /// `SessionFeed.wantsEvents` has them for good (R20). Pass the Mac's rows only: this phone's and added time have theirs in the store.
    nonisolated static func eventsWanted(_ rows: [SessionTotalsRow], feed: SessionFeed, moves: [Move], dayStart: Date, stintsDay: DateInterval?) -> [UUID] {
        rows.filter { r in
            guard let end = r.endedAt, feed.wantsEvents(r) else { return false }
            return r.startedAt >= dayStart || stintsDay.map { r.startedAt >= $0.start && r.startedAt < $0.end } == true
                || Credit.isSplit(task: r.firstTaskID, project: r.projectID, start: r.startedAt, end: end, moves: moves)
        }.map(\.sessionID)
    }

    /// The day the timeline shows; its Mac stints' events are read on the next refresh (R1).
    var stintsDay: Date? {
        get { shownDay }
        set { let was = shownDay; shownDay = newValue; if newValue != nil, newValue != was { syncSoon() } }
    }
}

// MARK: the timeline (spec 2026-12-15 §3)

extension PhoneSync: TimelineSource {
    var context: ModelContext { ctx }
    var device: String { Ledger.phone }

    /// The Mac's from the feed, this phone's and added time from the store. Reads `snapshot`, so a view that calls it is drawn
    /// again after every refresh.
    func recorded(day: Date) -> [Recorded] {
        _ = snapshot
        let d = cal.dayInterval(containing: day), ids = localIDs
        let fed = feed.rows.filter { !ids.contains($0.sessionID) && $0.startedAt >= d.start && $0.startedAt < d.end }.compactMap(feed.recorded) // running ones: nil
        return fed + Ledger.recorded(ctx, day: d)
    }

    func recordedSpans(now: Date) -> [DateInterval] { recorded(now: now).map(\.span) }

    func runningBar(at now: Date) -> RunningBar? {
        running.map { r in
            RunningBar(start: r.startedAt, taskID: r.firstTaskID, focusedSec: r.totals(at: r.isStale(at: now) ? r.lastSeen : now).focusedSec,
                       canStartEarlier: earlier(at: now) != nil)
        }
    }

    func save(_ f: (ModelContext) throws -> TimelineEdit) -> TimelineEdit? {
        var out: TimelineEdit?
        return edit { out = try f($0) } ? out : nil
    }

    func weekTotals(now: Date) -> [(name: String, sec: Int)] { (snapshot?.lines ?? []).map { ($0.name, $0.weekFocusedSec) } }

    func stopRunning() { Task { await send(.stop) } }
    func tasksChanged() { boardChanged() }
    func plannedBreak(_ e: Planned.BreakEdge) {
        guard let r = running, r.onPhone, r.onBreak == (e == .end) else { return }
        Task { await send(e == .start ? .breakStart : .breakEnd) }
    }
    func show(day: Date?) { stintsDay = day }
}

// MARK: board (spec 2026-11-27 §4)

extension PhoneSync {
    /// Saves local board/project edits and pushes them soon.
    func boardChanged() { ctx.saveLogged(); publishDay(); syncSoon() }

    func board(_ tasks: [TaskItem], now: Date = .now) -> Board {
        Board.make(tasks: tasks, trackedTaskID: running?.firstTaskID, now: now, calendar: cal)
    }

    /// Tap flow: the card becomes current; if nothing is really recording it, start it.
    func tap(_ t: TaskItem) {
        Board.makeCurrent(t, now: .now)
        boardChanged()
        guard running?.firstTaskID != t.id || !isRecording else { return }
        Task { await send(.switchTo(taskID: t.id)) }
    }

    /// Start with no task: a new Untitled one, named later (spec 2026-12-15 §2.2).
    func startUntitled() {
        let t = Board.untitled(in: ctx, now: .now)
        boardChanged()
        Task { await send(.switchTo(taskID: t.id)) }
    }
}
