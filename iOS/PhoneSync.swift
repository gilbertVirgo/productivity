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

/// The phone's sync: auth, push/pull through the shared SyncEngine, the session feed, and commands to the Mac.
@MainActor @Observable
final class PhoneSync {
    enum State: Equatable { case signedOut, signingIn, signedIn(email: String) }
    static let log = Logger(subsystem: "dev.stint.ios", category: "sync")

    var state: State = .signedOut
    var lastSync: Date?
    var lastError: String?
    var running: RunningSession?
    var snapshot: WidgetSnapshot?
    private var plan: DayPlan?
    /// Focused stretches of today's closed sessions; the running one is added as it is drawn.
    private var closedStretches: [DayLine.Stretch] = []
    /// "Waiting for your Mac…" while a command is pending; afterwards the rejection or "Mac not reachable".
    var commandStatus: String?
    var waiting = false
    /// A Stop or switch is in flight: what to show meanwhile (`.some(nil)` = stopped). Refreshes
    /// hold off until it settles, so widgets and the Live Activity only ever see what the server confirmed.
    private var optimistic: RunningSession??
    let configured: Bool
    let cal = PeriodCalendar(timeZone: .current)
    @ObservationIgnored let live = LiveActivities()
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

    init(context: ModelContext, defaults: UserDefaults = .standard, info: [String: Any]? = Bundle.main.infoDictionary) {
        ctx = context; self.defaults = defaults
        plan = defaults.data(forKey: DayPlan.defaultsKey).flatMap { try? JSONDecoder().decode(DayPlan.self, from: $0) }
        client = SyncConfig.client(info: info)
        engine = client.map { SyncEngine(client: $0, context: context, defaults: defaults, pushesProfile: false) }
        configured = client != nil
        resumed = Task { await resume() }
    }

    // MARK: auth

    private func resume() async {
        // `session` throws offline with an expired token; the stored session still says who is signed in, and the next refresh retries.
        guard let client, let user = (try? await client.auth.session)?.user ?? client.auth.currentSession?.user
        else { return }
        signedIn(user)
        await setActive(true)
    }

    private func signedIn(_ user: User) {
        switch ownerCheck(stored: defaults.string(forKey: Self.ownerKey), current: user.id) {
        case .ok: break
        case .claim: defaults.set(user.id.uuidString, forKey: Self.ownerKey)
        case .mismatch: // another account's cache: never mix it into this one
            do { try Self.wipe(ctx, defaults: defaults) } catch { Self.log.error("wipe: \(error.localizedDescription, privacy: .public)") }
            snapshot = nil; running = nil; plan = nil; closedStretches = []; publish()
            defaults.set(user.id.uuidString, forKey: Self.ownerKey)
        }
        state = .signedIn(email: user.email ?? ""); userID = user.id
    }
    static let ownerKey = "phoneOwnerUserID"

    /// Dirty rows the phone itself edits (tasks, points); signing out would lose them.
    func unsyncedCount() -> Int { Self.unsyncedCount(ctx) }
    static func unsyncedCount(_ ctx: ModelContext) -> Int {
        let t = ((try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? []).filter(\.isDirty).count
        let p = ((try? ctx.fetch(FetchDescriptor<PointEvent>())) ?? []).filter(\.isDirty).count
        return t + p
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
        running = nil; snapshot = nil; plan = nil; closedStretches = []; lastSync = nil; lastError = nil; commandStatus = nil
        await live.reconcile(running: nil, project: nil, now: .now, force: true) // the last account's activity ends
        live.forgetActivity()
        publish()
        state = .signedOut
    }

    /// The phone's store is a cache of the account: signing out empties it, so the next account starts clean.
    static func wipe(_ ctx: ModelContext, defaults: UserDefaults) throws {
        func clear<M: PersistentModel>(_ t: M.Type) throws { try ctx.delete(model: t) }
        // Project first: batch-deleting a TaskItem while its project lives violates the mandatory inverse. The rest are swept per type.
        for t in StintSchema.models { try clear(t) }
        try ctx.save()
        for k in defaults.dictionaryRepresentation().keys where k.hasPrefix("sync.watermark.") { defaults.removeObject(forKey: k) }
        for k in ["profileUpdatedAt", "displayName", "breakAllowanceMin", deviceIDKey, DayPlan.defaultsKey] { defaults.removeObject(forKey: k) }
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
        let run = running
        var project: Project?
        if let pid = run?.projectID {
            project = (try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.id == pid })))?.first
        }
        let title = board((try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? []).current?.title
        await live.reconcile(running: run, project: project, taskTitle: title, dayRev: snapshot?.day.map(Self.rev), now: .now)
    }

    func parseTasks(_ transcript: String, projects: [Project]) async throws -> [ParsedTask] {
        guard let engine, userID != nil else { throw NotSignedIn() }
        return try await engine.parseTasks(transcript: transcript, projects: projects)
    }

    /// Today's plan; blank when the stored one is for another day.
    var today: DayPlan { DayPlan.today(plan, now: .now, calendar: cal) }

    func setPlan(_ edit: (inout DayPlan) -> Void) {
        var p = today
        edit(&p)
        plan = p
        defaults.set(try? JSONEncoder().encode(p), forKey: DayPlan.defaultsKey)
        publishDay()
    }

    /// Like `parseTasks`, but recognises cards already on the board (spec 2026-11-30 §4).
    func parsePlan(_ transcript: String, projects: [Project]) async throws -> [ParsedTask] {
        guard let engine, userID != nil else { throw NotSignedIn() }
        func open() -> [TaskItem] { DayPlanning.open((try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? []) }
        let parsed = try await engine.parseTasks(transcript: transcript, projects: projects, board: open())
        return DayPlanning.match(parsed, open: open())
    }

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
                try await engine.push(userID: userID)
                try await engine.pull()
                let rows = try await engine.sessionTotals(since: cal.weekInterval(containing: .now).start)
                let run = try await engine.runningSession()
                let dayStart = cal.dayInterval(containing: .now).start
                let events = try await engine.events(of: rows.filter { $0.endedAt != nil && $0.startedAt >= dayStart }.map(\.sessionID))
                guard gen == generation else { return }
                guard optimistic == nil else { return } // `send` refreshes when it settles
                apply(week: rows, running: run, events: events, now: .now)
                lastSync = .now; lastError = nil
                publish()
                await reconcileLive()
            } catch {
                guard gen == generation else { return }
                lastError = error.localizedDescription
                Self.log.error("sync: \(error.localizedDescription, privacy: .public)")
            }
        } while again && gen == generation
    }

    /// Rebuilds `running` and `snapshot` from the server's session feed plus local projects and points.
    func apply(week rows: [SessionTotalsRow], running run: RunningSession?, events: [SessionEventRow] = [], now: Date) {
        running = run
        var sessions = rows.filter { $0.endedAt != nil }.map(\.summary)
        if let run { sessions.append(run.summary(at: now)) }
        let projects = (try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.archivedAt == nil },
                                                                sortBy: [SortDescriptor(\.name)]))) ?? []
        let day = cal.dayInterval(containing: now)
        let byEvent = Dictionary(grouping: events, by: \.sessionID)
        closedStretches = rows.filter { $0.startedAt >= day.start }.flatMap { r -> [DayLine.Stretch] in
            guard let end = r.endedAt else { return [] }
            let ev = (byEvent[r.sessionID] ?? []).compactMap { e in SessionEventType(rawValue: e.type).map { SessionEvent($0, at: e.at) } }
            let color = colorHex(r.projectID)
            return focusedStretches(start: r.startedAt, end: end, events: ev).map { .init(start: $0.start, end: $0.end, colorHex: color) }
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

    /// Hands the snapshot to the widgets (spec §6.9: refresh on foreground and on realtime updates).
    private func publish() {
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

    /// A local change to the day (card done, plan made): the lock screen shouldn't wait for the server.
    fileprivate func publishDay() { if snapshot != nil, optimistic == nil { publish() } }

    private func colorHex(_ projectID: UUID) -> String {
        (try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.id == projectID })))?.first?.colorHex ?? "#8E8E93"
    }

    /// The day as a line (spec 2026-11-30 day line).
    func dayLine(_ tasks: [TaskItem], now: Date = .now) -> DayLine {
        let board = board(tasks, now: now)
        let n = DayPlanning.counts(DayPlan.today(plan, now: now, calendar: cal), tasks: tasks, board: board)
        let live = running.map { $0.stretches(at: now, colorHex: colorHex($0.projectID)) } ?? []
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

    // MARK: commands (spec §6.3)

    func send(_ cmd: SessionCommand) async {
        guard let engine, let userID else { return }
        guard !waiting else { commandStatus = "Still waiting on your last request…"; return }
        waiting = true; defer { waiting = false }
        // Optimistic Stop/switch: the round trip takes ~1.5 s; a rejection puts the old state back.
        let before = running, gen = generation
        commandStatus = nil
        switch cmd {
        case .stop: optimistic = .some(nil)
        case let .switchTo(pid): optimistic = RunningSession(id: UUID(), projectID: pid, firstTaskID: nil,
                                                              startedAt: .now, lastSeen: .now, events: [])
        default: commandStatus = "Waiting for your Mac…"
        }
        let keptStretches = closedStretches
        if let o = optimistic {
            // The stretch that just ended stays on the line until the server lists it.
            if let before { closedStretches += before.stretches(at: .now, colorHex: colorHex(before.projectID)) }
            running = o
        }
        var accepted = false
        defer {
            if optimistic != nil {
                optimistic = nil
                if !accepted, gen == generation { running = before; closedStretches = keptStretches; syncSoon() }
            }
        }
        do {
            let id = try await engine.sendCommand(cmd, userID: userID)
            // awaitCommandOutcome ignores cancellation: a cancelled sleep returns at once, so make the poll throw
            // (it counts as pending, no network) and discard the outcome below.
            // 0.3 s polls (≈10 s total, the Mac's acceptance cutoff): the Mac usually acts within a few hundred ms.
            let outcome = await awaitCommandOutcome(attempts: 33, sleep: { try? await Task.sleep(for: .milliseconds(300)) },
                                                    poll: { try Task.checkCancellation(); return try await engine.command(id) })
            guard !Task.isCancelled else {
                // §6.3: an abandoned command must not run later. Unstructured so the delete isn't cancelled too.
                Task { try? await engine.deleteCommand(id) }
                commandStatus = nil; return
            }
            switch outcome {
            case .accepted:
                accepted = true
                commandStatus = nil
                // Show the new state now; the full refresh (~15 serial requests) follows.
                do {
                    let run = try await engine.runningSession()
                    if gen == generation { running = run }
                } catch {} // a failed fetch leaves it to the refresh
                syncSoon()
            case .rejected(let reason): commandStatus = reason
            case .unreachable: commandStatus = "Mac not reachable"
            }
            if outcome != .accepted { try? await engine.deleteCommand(id) }
        } catch {
            commandStatus = "Couldn't send to your Mac: \(error.localizedDescription)"
        }
    }
}

// MARK: board (spec 2026-11-27 §4)

extension PhoneSync {
    /// Saves local board/project edits and pushes them soon.
    func boardChanged() { ctx.saveLogged(); publishDay(); syncSoon() }

    func board(_ tasks: [TaskItem], now: Date = .now) -> Board {
        Board.make(tasks: tasks, trackedProjectID: running?.projectID, now: now, calendar: cal)
    }

    /// Tap flow: the card becomes current; if tracking isn't on its project, ask the Mac to switch.
    func tap(_ t: TaskItem) {
        Board.makeCurrent(t, now: .now)
        boardChanged()
        guard let pid = t.project?.id, running?.projectID != pid else { return }
        Task { await send(.switchTo(projectID: pid)) }
    }
}
