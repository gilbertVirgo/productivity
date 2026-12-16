import Testing
import Foundation
import SwiftData
import Supabase
import Core
@testable import StintData

private final class MemoryStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    func store(key: String, value: Data) throws { lock.withLock { items[key] = value } }
    func retrieve(key: String) throws -> Data? { lock.withLock { items[key] } }
    func remove(key: String) throws { lock.withLock { items[key] = nil } }
}

private struct IDRow: Decodable { let id: UUID }

@MainActor private func signedInClient() async throws -> (SupabaseClient, UUID) {
    let env = ProcessInfo.processInfo.environment
    let client = SupabaseClient(
        supabaseURL: URL(string: env["STINT_SUPABASE_URL"]!)!, supabaseKey: env["STINT_SUPABASE_ANON_KEY"]!,
        options: .init(db: .init(encoder: SyncCoding.encoder, decoder: SyncCoding.decoder),
                       auth: .init(storage: MemoryStorage(), emitLocalSessionAsInitialSession: true)))
    let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    let password = String((0..<24).map { _ in chars.randomElement()! })
    let auth = try await client.auth.signUp(email: "sync-\(UUID())@test.local", password: password)
    return (client, auth.user.id)
}

@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["STINT_SUPABASE_URL"] != nil))
struct SyncIntegrationTests {
    func ctx() throws -> ModelContext {
        ModelContext(try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
    }
    func defaults() -> UserDefaults { UserDefaults(suiteName: "sync-test-\(UUID())")! }

    @Test func pushPullLWWAndTombstone() async throws {
        let env = ProcessInfo.processInfo.environment
        let client = SupabaseClient(
            supabaseURL: URL(string: env["STINT_SUPABASE_URL"]!)!, supabaseKey: env["STINT_SUPABASE_ANON_KEY"]!,
            options: .init(db: .init(encoder: SyncCoding.encoder, decoder: SyncCoding.decoder),
                           auth: .init(storage: MemoryStorage(), emitLocalSessionAsInitialSession: true)))
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        let password = String((0..<24).map { _ in chars.randomElement()! })
        let auth = try await client.auth.signUp(email: "sync-\(UUID())@test.local", password: password)
        let uid = auth.user.id

        func countOf(_ table: String) async throws -> Int {
            let rows: [IDRow] = try await client.from(table).select("id").execute().value
            return rows.count
        }

        // Device A
        let a = try ctx()
        let now = Date.now
        let old = now.addingTimeInterval(-600)
        let project = Project(name: "Northwind", now: old)
        a.insert(project)
        let rule = AllowRule(AllowEntry(.domain, "northwind.test"), now: old); a.insert(rule); rule.project = project
        let task = TaskItem(title: "Ship", now: old); a.insert(task); task.project = project
        let enc = JSONEncoder()
        let session = SessionRecord(projectID: project.id, firstTaskID: task.id, plannedMin: 25, startedAt: old,
                                    allowData: try enc.encode([AllowEntry]()))
        session.endedAt = old.addingTimeInterval(1500); session.endKind = "completed"
        session.eventsData = try enc.encode([SessionEvent(.offtaskStart, at: old.addingTimeInterval(60), detail: ["domain": "x.test"]),
                                             SessionEvent(.offtaskEnd, at: old.addingTimeInterval(90))])
        session.allowAddedData = try enc.encode([AllowEntry(.app, "com.test.app")])
        session.allowReasons = ["needed it"]
        a.insert(session)
        a.insert(PointEvent(at: old, delta: 10, kind: "focus", refID: session.id, note: "Northwind"))
        a.insert(PointEvent(at: old, delta: 5, kind: "session_complete", refID: session.id, note: "Northwind"))
        try a.save()

        let defA = defaults(), defB = defaults()
        defA.set("Alice", forKey: "displayName"); defA.set(Date.now.timeIntervalSince1970, forKey: "profileUpdatedAt")
        let engineA = SyncEngine(client: client, context: a, defaults: defA)
        try await engineA.push(userID: uid)
        #expect(try await countOf("project") == 1)
        #expect(try await countOf("session_event") == 2)
        #expect(try await countOf("session_allow") == 1)
        #expect(try await countOf("point_event") == 2)
        try await engineA.push(userID: uid)
        #expect(try await countOf("session_event") == 2)
        #expect(try await countOf("session_allow") == 1)
        #expect(try await countOf("point_event") == 2)

        // Device B
        let b = try ctx()
        let engineB = SyncEngine(client: client, context: b, defaults: defB)
        try await engineB.push(userID: uid) // fresh defaults: must not clobber A's profile
        try await engineB.pull()
        let prof: [ProfileRow] = try await client.from("profile").select().execute().value
        #expect(prof.first?.displayName == "Alice")
        #expect(defB.string(forKey: "displayName") == "Alice")
        let bp = try b.fetch(FetchDescriptor<Project>())
        #expect(bp.count == 1 && bp[0].allowRules.count == 1 && bp[0].tasks.count == 1)
        #expect(try b.fetch(FetchDescriptor<PointEvent>()).count == 2)
        #expect(try b.fetch(FetchDescriptor<SessionRecord>()).isEmpty)

        // LWW: B renames (newer) and pushes; A's older edit is rejected server-side.
        bp[0].name = "Northwind Co"; bp[0].updatedAt = now
        try await engineB.push(userID: uid)
        project.name = "Old"; project.updatedAt = now.addingTimeInterval(-60)
        try await engineA.push(userID: uid)
        try await engineA.pull()
        #expect(project.name == "Northwind Co")

        // Tombstone
        a.delete(rule)
        a.insert(Tombstone(table: "project_allow", rowID: rule.id))
        try a.save()
        try await engineA.push(userID: uid)
        #expect(try await countOf("project_allow") == 0)

        try await client.auth.signOut()
    }

    @Test func pullPagesThroughTiedRows() async throws {
        let env = ProcessInfo.processInfo.environment
        let client = SupabaseClient(
            supabaseURL: URL(string: env["STINT_SUPABASE_URL"]!)!, supabaseKey: env["STINT_SUPABASE_ANON_KEY"]!,
            options: .init(db: .init(encoder: SyncCoding.encoder, decoder: SyncCoding.decoder),
                           auth: .init(storage: MemoryStorage(), emitLocalSessionAsInitialSession: true)))
        let auth = try await client.auth.signUp(email: "page-\(UUID())@test.local", password: "pw-\(UUID().uuidString)")
        let a = try ctx(), b = try ctx()
        for i in 0..<5 { a.insert(PointEvent(at: .now.addingTimeInterval(Double(-i)), delta: 1, kind: "focus", refID: nil, note: "n\(i)")) }
        try a.save()
        try await SyncEngine(client: client, context: a, defaults: defaults()).push(userID: auth.user.id)
        let saved = SyncEngine.pageSize
        SyncEngine.pageSize = 2; defer { SyncEngine.pageSize = saved }
        try await SyncEngine(client: client, context: b, defaults: defaults()).pull()
        #expect(try b.fetch(FetchDescriptor<PointEvent>()).count == 5)
        try await client.auth.signOut()
    }

    @Test func phoneCommandsAndNoProfilePush() async throws {
        let (client, uid) = try await signedInClient()
        let d = defaults()
        d.set("Phone", forKey: "displayName"); d.set(Date.now.timeIntervalSince1970, forKey: "profileUpdatedAt")
        let phone = SyncEngine(client: client, context: try ctx(), defaults: d, pushesProfile: false)
        try await phone.push(userID: uid)
        let prof: [ProfileRow] = try await client.from("profile").select().execute().value
        #expect(prof.first?.displayName == "")

        let id = try await phone.sendCommand(.stop, userID: uid)
        let sent = try #require(try await phone.command(id))
        #expect(SessionCommand.parse(sent) == .stop)
        #expect(sent.rejectedReason == nil)
        try await phone.rejectCommand(id, reason: "No session is running on your Mac.")
        #expect(try await phone.command(id)?.rejectedReason == "No session is running on your Mac.")
        try await phone.deleteCommand(id)
        #expect(try await phone.command(id) == nil)
        try await client.auth.signOut()
    }

    @Test func phoneFeedReadsMacSessions() async throws {
        let (client, uid) = try await signedInClient()
        let mac = try ctx()
        let now = Date.now
        let p = Project(name: "Northwind", now: now.addingTimeInterval(-7200)); mac.insert(p)
        let none = try JSONEncoder().encode([AllowEntry]())
        let closed = SessionRecord(projectID: p.id, firstTaskID: nil, plannedMin: 25, startedAt: now.addingTimeInterval(-3600), allowData: none)
        closed.endedAt = now.addingTimeInterval(-2100); closed.endKind = "completed"
        let open = SessionRecord(projectID: p.id, firstTaskID: nil, plannedMin: 50, startedAt: now.addingTimeInterval(-300), allowData: none)
        open.eventsData = try JSONEncoder().encode([SessionEvent(.breakStart, at: now.addingTimeInterval(-60))])
        mac.insert(closed); mac.insert(open); try mac.save()
        try await SyncEngine(client: client, context: mac, defaults: defaults()).push(userID: uid)

        let phone = SyncEngine(client: client, context: try ctx(), defaults: defaults(), pushesProfile: false)
        let rows = try await phone.sessionTotals(since: now.addingTimeInterval(-7200))
        #expect(rows.count == 2)
        #expect(rows.first { $0.sessionID == closed.id }?.focusedSec == 1500)
        #expect(rows.first { $0.sessionID == open.id }?.endedAt == nil)
        let run = try #require(try await phone.runningSession())
        #expect(run.id == open.id && run.onBreak)
        try await client.auth.signOut()
    }

    /// A Mac reset leaves the old install's open session on the server; only rows with no local record get closed.
    @Test func closeStrayOpenSessionsKeepsOwnedOnes() async throws {
        let (client, uid) = try await signedInClient()
        let old = try ctx(), mac = try ctx()
        let now = Date.now
        let p = Project(name: "Northwind", now: now.addingTimeInterval(-7200)); old.insert(p)
        let none = try JSONEncoder().encode([AllowEntry]())
        let stray = SessionRecord(projectID: p.id, firstTaskID: nil, plannedMin: 25, startedAt: now.addingTimeInterval(-3600), allowData: none)
        old.insert(stray); try old.save()
        try await SyncEngine(client: client, context: old, defaults: defaults()).push(userID: uid)

        let engine = SyncEngine(client: client, context: mac, defaults: defaults())
        try await engine.pull()
        let owned = SessionRecord(projectID: p.id, firstTaskID: nil, plannedMin: 25, startedAt: now.addingTimeInterval(-60), allowData: none)
        mac.insert(owned); try mac.save()
        try await engine.push(userID: uid)

        #expect(try await engine.closeStrayOpenSessions() == 1)
        #expect(try await engine.closeStrayOpenSessions() == 0)
        let run = try #require(try await engine.runningSession())
        #expect(run.id == owned.id)
        let closed = try await engine.sessionTotals(since: now.addingTimeInterval(-7200)).first { $0.sessionID == stray.id }
        #expect(closed?.endedAt != nil)
        try await client.auth.signOut()
    }

    /// A phone with no Mac in sight, then a Mac that comes back: one timeline, every minute once.
    @Test func phoneStintsReachTheMacAndMerge() async throws {
        let (client, uid) = try await signedInClient()
        let phone = try ctx(), mac = try ctx()
        let cal = PeriodCalendar(timeZone: .current)
        // Yesterday noon: never across midnight, always in the past.
        let t = cal.dayInterval(containing: .now).start.addingTimeInterval(-43200)
        func at(_ m: Double) -> Date { t + m * 60 }
        let p = Project(name: "Northwind", now: t); phone.insert(p); try phone.save()
        let pe = SyncEngine(client: client, context: phone, defaults: defaults(), pushesProfile: false, device: Ledger.phone)
        let me = SyncEngine(client: client, context: mac, defaults: defaults())

        // The Mac was left running at 0; the phone works 60…120 with a break, unseen.
        func phoneAct(_ c: SessionCommand, _ m: Double) throws { try PhoneLedger.act(phone, c, now: at(m), calendar: cal) }
        try phoneAct(.switchTo(taskID: p.id), 60)
        try phoneAct(.breakStart, 80); try phoneAct(.breakEnd, 90)
        try await pe.push(userID: uid)
        try await me.pull()
        let seen = try #require(Ledger.records(mac, device: Ledger.phone, since: t).first)
        #expect(seen.endedAt == nil && RunningSession(seen).onPhone && !RunningSession(seen).onBreak && seen.events.count == 2)

        // The Mac must not write the phone's row, whatever happens to its copy.
        seen.updatedAt = .now
        try await me.push(userID: uid)
        let row = try #require(try await pe.runningSession())
        #expect(row.device == "ios" && row.onPhone)

        // The Mac closes it on the server at 100; the phone, offline, really stopped at 120. The phone's word wins.
        try await me.closeForeign(row.id, at: at(100))
        #expect(try await pe.runningSession() == nil)
        try phoneAct(.stop, 120)
        try await pe.push(userID: uid)
        try await me.pull()
        #expect(seen.endedAt.map { abs($0.timeIntervalSince(at(120))) < 0.01 } == true && seen.focusedSec == 50 * 60 && seen.breakSec == 600)

        // The Mac's own overlapping row (0…150, closed by hand) gives way and syncs as two rows.
        let own = SessionRecord(projectID: p.id, firstTaskID: nil, plannedMin: 0, startedAt: at(0), allowData: Data("[]".utf8))
        own.endedAt = at(150); own.endKind = "stopped"; own.setTotals(SessionTotals(focusedSec: 9000)); mac.insert(own); try mac.save()
        try await me.push(userID: uid)
        try Ledger.settleClosed(mac, device: Ledger.mac, others: [seen.stint(asOf: .now, cal)], now: .now, calendar: cal) { _ in true }
        try await me.push(userID: uid)
        let rows = try await pe.sessionTotals(since: t - 60)
        #expect(rows.count == 3 && rows.allSatisfy { $0.endedAt != nil })
        #expect(rows.reduce(0) { $0 + $1.focusedSec } == 140 * 60) // 150 minutes less the 10-minute break

        // The phone finds nothing left to give way to, and sees the same.
        var feed = SessionFeed(); feed.rows = rows
        #expect(try PhoneLedger.settle(phone, mac: feed.others(than: [seen.id]), now: .now, calendar: cal) == false)
        try await client.auth.signOut()
    }

    @Test func shareLinkLifecycleAndPage() async throws {
        let (client, _) = try await signedInClient()
        let engine = SyncEngine(client: client, context: try ctx(), defaults: defaults())
        let link = try await engine.createShareLink(label: "Sam")
        #expect(link.token.count == 43 && link.friendLabel == "Sam")
        #expect(try await engine.shareLinks().map(\.id) == [link.id])

        // The page is anonymous: no session, anon key only.
        let env = ProcessInfo.processInfo.environment
        let anon = SupabaseClient(supabaseURL: URL(string: env["STINT_SUPABASE_URL"]!)!, supabaseKey: env["STINT_SUPABASE_ANON_KEY"]!,
                                  options: .init(auth: .init(storage: MemoryStorage(), emitLocalSessionAsInitialSession: true)))
        func page() async throws -> String {
            String(decoding: try await anon.rpc("share_data", params: ["p_token": link.token]).execute().data, as: UTF8.self)
        }
        #expect(try await page().contains("\"projects\""))
        #expect(!(try await page().contains("Sam")))

        try await engine.revokeShareLink(id: link.id)
        #expect(try await engine.shareLinks().isEmpty)
        #expect(try await page() == "null")
    }

    // MARK: added time

    private func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }

    @Test func addedTimeSyncsBothWays() async throws {
        let (client, uid) = try await signedInClient()
        let mac = try ctx(), phone = try ctx()
        let em = SyncEngine(client: client, context: mac, defaults: defaults())
        let ep = SyncEngine(client: client, context: phone, defaults: defaults(), pushesProfile: false, device: Ledger.phone)
        let p = Project(name: "Northwind"); mac.insert(p); try mac.save()
        let start = Date.now.addingTimeInterval(-7200)
        let made = try #require(try Ledger.addTime(mac, projectID: p.id, in: DateInterval(start: start, duration: 3600), taken: [], device: Ledger.mac, now: .now).first)
        try await em.push(userID: uid)
        try await ep.pull()
        let r = try #require(Ledger.addedRows(phone).first)
        #expect(r.focusedSec == 3600 && !r.isDirty)
        #expect(r.id == made.id && r.device == Ledger.added)
        #expect(r.updatedAt == made.updatedAt && ms(r.updatedAt) % 2 == 0) // the stamp survives the wire bit for bit
        #expect(abs(r.createdAt.timeIntervalSince(made.createdAt)) < 0.001)
        let first = r.createdAt
        r.createdAt = first.addingTimeInterval(-1000) // the server copy the Mac gets differs from the one it holds
        try Ledger.removeAdded(phone, r, device: Ledger.phone, now: .now)
        let stamp = r.updatedAt
        #expect(ms(stamp) % 2 == 1)
        try await ep.pull() // an older copy must not bring it back
        #expect(Ledger.addedRows(phone).isEmpty && r.updatedAt == stamp && r.isDirty)
        try await ep.push(userID: uid)
        try await em.pull()
        #expect(Ledger.addedRows(mac).isEmpty)
        #expect(made.updatedAt == stamp && ms(made.updatedAt) % 2 == 1 && !made.isDirty) // onto an existing row
        #expect(abs(made.createdAt.timeIntervalSince(r.createdAt)) < 0.001 && abs(made.createdAt.timeIntervalSince(first) + 1000) < 0.001)
        #expect(try await ep.runningSession() == nil)
        try await client.auth.signOut()
    }

    @Test func addedRowsPullEquallyOldOrOlderChangesNothing() async throws {
        let (client, uid) = try await signedInClient()
        let mac = try ctx(), phone = try ctx()
        let em = SyncEngine(client: client, context: mac, defaults: defaults())
        let ep = SyncEngine(client: client, context: phone, defaults: defaults(), pushesProfile: false, device: Ledger.phone)
        let p = Project(name: "Northwind"); mac.insert(p); try mac.save()
        try Ledger.addTime(mac, projectID: p.id, in: DateInterval(start: .now.addingTimeInterval(-7200), duration: 3600), taken: [], device: Ledger.mac, now: .now)
        try await em.push(userID: uid)
        try await ep.pull()
        let r = try #require(Ledger.addedRows(phone).first)
        // Same stamp, different content (a copy that is not strictly newer): the local row stays.
        r.endedAt = r.startedAt.addingTimeInterval(600)
        let before = (r.endedAt, r.updatedAt, r.syncedAt)
        let fresh = SyncEngine(client: client, context: phone, defaults: defaults(), pushesProfile: false, device: Ledger.phone)
        try await fresh.pull() // fresh defaults: reads everything again
        #expect(r.endedAt == before.0 && r.updatedAt == before.1 && r.syncedAt == before.2)
        // A newer local edit survives the older server copy and is then pushed.
        try Ledger.removeAdded(phone, r, device: Ledger.phone, now: .now)
        try await fresh.pull()
        #expect(r.focusedSec == 0 && r.isDirty)
        try await fresh.push(userID: uid)
        try await em.pull()
        #expect(Ledger.addedRows(mac).isEmpty)
        try await client.auth.signOut()
    }

    @Test func addedTimePushesFromEitherDeviceAndStintsStayAsTheyWere() async throws {
        let (client, uid) = try await signedInClient()
        let mac = try ctx(), phone = try ctx()
        let em = SyncEngine(client: client, context: mac, defaults: defaults())
        let ep = SyncEngine(client: client, context: phone, defaults: defaults(), pushesProfile: false, device: Ledger.phone)
        let p = Project(name: "Northwind"); mac.insert(p)
        func stint(_ device: String, _ at: Date) -> SessionRecord {
            let s = SessionRecord(projectID: p.id, firstTaskID: nil, plannedMin: 25, startedAt: at, allowData: Data("[]".utf8))
            s.device = device; s.endedAt = at.addingTimeInterval(1500); s.endKind = "completed"; return s
        }
        let ms1 = stint(Ledger.mac, .now.addingTimeInterval(-9000)); mac.insert(ms1); try mac.save()
        try await em.push(userID: uid)
        try await ep.pull()
        #expect(try phone.fetch(FetchDescriptor<SessionRecord>()).isEmpty) // the phone doesn't mirror Mac stints
        let ps1 = stint(Ledger.phone, .now.addingTimeInterval(-5000)); phone.insert(ps1)
        let foreignOnPhone = stint(Ledger.mac, .now.addingTimeInterval(-20000)); phone.insert(foreignOnPhone) // dirty, the Mac's
        let foreignOnMac = stint(Ledger.phone, .now.addingTimeInterval(-30000)); mac.insert(foreignOnMac); try mac.save() // dirty, the phone's
        // The phone adds time and the Mac never sees it as its own stint to push.
        let made = try #require(try Ledger.addTime(phone, projectID: p.id, in: DateInterval(start: .now.addingTimeInterval(-3600), duration: 1800), taken: [], device: Ledger.phone, now: .now).first)
        try await ep.push(userID: uid)
        try await em.push(userID: uid)
        let onServer = (try await client.from("session").select("id").execute().value as [IDRow]).map(\.id)
        #expect(!onServer.contains(foreignOnPhone.id) && !onServer.contains(foreignOnMac.id) && onServer.contains(made.id))
        try await em.pull()
        let rows = try mac.fetch(FetchDescriptor<SessionRecord>())
        #expect(rows.contains { $0.id == ps1.id && $0.device == Ledger.phone && !$0.isDirty }) // the Mac mirrors the phone's
        let got = try #require(Ledger.addedRows(mac).first)
        #expect(got.id == made.id && !got.isDirty && got.updatedAt == made.updatedAt && ms(got.updatedAt) % 2 == 1)
        #expect(abs(got.createdAt.timeIntervalSince(made.createdAt)) < 0.001)
        try await client.auth.signOut()
    }

    @Test func olderBuildsCursorIsResetOnceOnBothDevices() async throws {
        let (client, uid) = try await signedInClient()
        let mac = try ctx(), phone = try ctx(), mac2 = try ctx()
        let em = SyncEngine(client: client, context: mac, defaults: defaults())
        let p = Project(name: "Northwind"); mac.insert(p); try mac.save()
        let made = try #require(try Ledger.addTime(mac, projectID: p.id, in: DateInterval(start: .now.addingTimeInterval(-7200), duration: 3600), taken: [], device: Ledger.mac, now: .now).first)
        // And one from 10 days ago, which nothing but the reset brings. It was removed, so it isn't listed with the other.
        let old10 = try #require(try Ledger.addTime(mac, projectID: p.id, in: DateInterval(start: .now.addingTimeInterval(-10 * 86400), duration: 3600), taken: [], device: Ledger.mac, now: .now).first)
        try Ledger.removeAdded(mac, old10, device: Ledger.mac, now: .now)
        func held() -> SessionRecord? { Ledger.records(phone, device: Ledger.added, since: .distantPast).first { $0.id == old10.id } }
        try await em.push(userID: uid)
        // As an older build left it: cursor past the row and outside the overlap, new flag unset.
        func old() -> UserDefaults {
            let d = defaults(); d.set(true, forKey: "mirrorsPhone")
            d.set(Date.now.addingTimeInterval(3600).timeIntervalSince1970, forKey: "sync.watermark.session"); return d
        }
        let dp = old(), dm = old()
        let ep = SyncEngine(client: client, context: phone, defaults: dp, pushesProfile: false, device: Ledger.phone)
        let em2 = SyncEngine(client: client, context: mac2, defaults: dm)
        try await ep.pull(); try await em2.pull()
        #expect(Ledger.addedRows(phone).map(\.id) == [made.id] && Ledger.addedRows(mac2).map(\.id) == [made.id])
        #expect(dp.bool(forKey: "mirrorsAdded") && dp.double(forKey: "sync.watermark.session") < Date.now.addingTimeInterval(600).timeIntervalSince1970)
        // Spent: a cursor that has moved on again is not reset by the next pull.
        phone.delete(try #require(held()))
        for r in Ledger.addedRows(phone) { phone.delete(r) }; try phone.save()
        dp.set(Date.now.addingTimeInterval(3600).timeIntervalSince1970, forKey: "sync.watermark.session")
        let cursor = dp.double(forKey: "sync.watermark.session")
        try await ep.pull()
        #expect(dp.double(forKey: "sync.watermark.session") == cursor)
        #expect(held() == nil)
        try await client.auth.signOut()
    }

    /// Hours back from now, an hour long.
    private func add(_ hours: Double, _ c: ModelContext, _ p: Project) throws -> SessionRecord {
        try #require(try Ledger.addTime(c, projectID: p.id, in: DateInterval(start: .now.addingTimeInterval(-hours * 3600), duration: 3600),
                                        taken: [], device: Ledger.mac, now: .now).first)
    }
    /// As a build that skipped added time left it: past every row, and the one reset spent.
    private func skipped() -> UserDefaults {
        let d = defaults(); d.set(true, forKey: "mirrorsPhone"); d.set(true, forKey: "mirrorsAdded")
        d.set(Date.now.addingTimeInterval(3600).timeIntervalSince1970, forKey: "sync.watermark.session"); return d
    }

    /// A build installed again later skips rows after the one reset was spent. They arrive, however many there are,
    /// and a removal that was skipped does too.
    @Test func addedTimeArrivesWhateverTheCursor() async throws {
        let (client, uid) = try await signedInClient()
        let mac = try ctx(), phone = try ctx(), mac2 = try ctx()
        let em = SyncEngine(client: client, context: mac, defaults: defaults())
        let p = Project(name: "Northwind"); mac.insert(p); try mac.save()
        let made = try (1...5).map { try add(Double($0) * 2, mac, p) }
        try await em.push(userID: uid)
        let saved = SyncEngine.pageSize
        SyncEngine.pageSize = 2; defer { SyncEngine.pageSize = saved } // five rows need three pages
        let dp = skipped(), dm = skipped(), cursor = dp.double(forKey: "sync.watermark.session")
        let ep = SyncEngine(client: client, context: phone, defaults: dp, pushesProfile: false, device: Ledger.phone)
        let em2 = SyncEngine(client: client, context: mac2, defaults: dm)
        try await ep.pull(); try await em2.pull()
        #expect(Set(Ledger.addedRows(phone).map(\.id)) == Set(made.map(\.id)))
        #expect(Set(Ledger.addedRows(mac2).map(\.id)) == Set(made.map(\.id)))
        #expect(Ledger.addedRows(phone).allSatisfy { !$0.isDirty })
        #expect(dp.double(forKey: "sync.watermark.session") == cursor) // the cursor is not touched
        try Ledger.removeAdded(mac, made[2], device: Ledger.mac, now: .now)
        try await em.push(userID: uid); try await ep.pull()
        #expect(Set(Ledger.addedRows(phone).map(\.id)) == Set(made.map(\.id)).subtracting([made[2].id]))
        // An edit made here that the server has not heard of stays.
        try Ledger.removeAdded(phone, #require(Ledger.addedRows(phone).first { $0.id == made[0].id }), device: Ledger.phone, now: .now); try await ep.pull()
        #expect(!Ledger.addedRows(phone).map(\.id).contains(made[0].id))
        try await client.auth.signOut()
    }

    /// The read above looks back as far as the settling does. Older rows still need the one reset.
    @Test func addedTimeOlderThanTheWindowComesThroughTheReset() async throws {
        let (client, uid) = try await signedInClient()
        let mac = try ctx(), phone = try ctx()
        let em = SyncEngine(client: client, context: mac, defaults: defaults())
        let p = Project(name: "Northwind"); mac.insert(p); try mac.save()
        let made = try add(10 * 24, mac, p), recent = try add(2, mac, p)
        try await em.push(userID: uid)
        let d = skipped()
        let ep = SyncEngine(client: client, context: phone, defaults: d, pushesProfile: false, device: Ledger.phone)
        try await ep.pull()
        #expect(Ledger.addedRows(phone).map(\.id) == [recent.id])
        d.removeObject(forKey: "mirrorsAdded")
        try await ep.pull()
        #expect(Set(Ledger.addedRows(phone).map(\.id)) == [made.id, recent.id])
        try await client.auth.signOut()
    }

    /// Time added on the Mac while the phone is between its two reads rests on a Mac stint the first read had not listed yet.
    @Test func addedTimeIsNeverShownWithoutWhatItRestsOn() async throws {
        let (client, uid) = try await signedInClient()
        let mac = try ctx(), phone = try ctx()
        let em = SyncEngine(client: client, context: mac, defaults: defaults())
        let ep = SyncEngine(client: client, context: phone, defaults: defaults(), pushesProfile: false, device: Ledger.phone)
        let p = Project(name: "Northwind"); mac.insert(p); try mac.save()
        let week = Date.now.addingTimeInterval(-Ledger.settleWindow)
        var made: SessionRecord?, marker: SessionRecord?, reads = 0
        let rows = try await ep.totalsThenPull(since: week) {
            reads += 1
            guard made == nil else { return }
            let s = SessionRecord(projectID: p.id, firstTaskID: nil, plannedMin: 0, startedAt: .now.addingTimeInterval(-10800), allowData: Data("[]".utf8))
            s.endedAt = s.startedAt; s.endKind = StretchEnd.stopped.rawValue; s.updatedAt = .now; mac.insert(s); marker = s
            made = try add(2, mac, p)
            try await em.push(userID: uid)
        }
        let listed = Set(rows.map(\.sessionID))
        #expect(Ledger.addedRows(phone).map(\.id) == [made!.id])
        #expect(listed.contains(marker!.id) && listed.contains(made!.id))
        #expect(reads == 2)
        _ = try await ep.totalsThenPull(since: week) { reads += 1 }
        #expect(reads == 3) // nothing new, so no second look
        try Ledger.removeAdded(mac, made!, device: Ledger.mac, now: .now); try await em.push(userID: uid)
        try Ledger.removeAdded(phone, #require(Ledger.addedRows(phone).first), device: Ledger.phone, now: .now)
        _ = try await ep.totalsThenPull(since: week) { reads += 1 }
        #expect(reads == 4) // removed is not missing
        _ = try Ledger.addTime(phone, projectID: p.id, in: DateInterval(start: .now.addingTimeInterval(-18000), duration: 600), taken: [], device: Ledger.phone, now: .now)
        _ = try await ep.totalsThenPull(since: week) { reads += 1 }
        #expect(reads == 5) // nor is what the server hasn't been told yet
        try await client.auth.signOut()
    }
    // MARK: moves of recorded time (spec 2026-12-01)

    @Test func movesSyncBothWays() async throws {
        let (client, uid) = try await signedInClient()
        let mac = try ctx(), phone = try ctx(), dm = defaults(), dp = defaults()
        let p = Project(name: "P"), f = Project(name: "F"); mac.insert(p); mac.insert(f)
        let s = SessionRecord(projectID: p.id, firstTaskID: nil, plannedMin: 0, startedAt: .now.addingTimeInterval(-7200), allowData: Data("[]".utf8))
        s.endedAt = .now.addingTimeInterval(-3600); s.endKind = "stopped"; s.setTotals(sessionTotals(start: s.startedAt, end: s.endedAt!, events: [])); mac.insert(s)
        try mac.save()
        let row = Credit.rows(Ledger.parts(mac, since: .distantPast))[0]
        #expect(try Ledger.whole(mac) { try Ledger.move($0, shown: row, range: DateInterval(start: row.start, end: row.end), to: f.id, fresh: [row], device: Ledger.mac, now: .now) } == .moved)
        try await SyncEngine(client: client, context: mac, defaults: dm).push(userID: uid)
        #expect(try mac.fetch(FetchDescriptor<TimeMove>()).allSatisfy { !$0.isDirty })
        try await SyncEngine(client: client, context: mac, defaults: dm).push(userID: uid) // again: ignored, no error
        try await SyncEngine(client: client, context: phone, defaults: dp, pushesProfile: false, device: Ledger.phone).pull()
        #expect(try phone.fetch(FetchDescriptor<TimeMove>()).map(\.toProject) == [f.id])
        let got = try #require(try phone.fetch(FetchDescriptor<TimeMove>()).first), made = try #require(try mac.fetch(FetchDescriptor<TimeMove>()).first)
        #expect(got.id == made.id && !got.isDirty && Credit.ms(got.createdAt) == Credit.ms(made.createdAt) && got.move.start == made.move.start)
        // R9: a store with no moves reads them from the start, whatever its cursor says
        dp.set(Date.now.timeIntervalSince1970 + 3600, forKey: "sync.watermark.time_move")
        try phone.delete(model: TimeMove.self); try phone.save()
        try await SyncEngine(client: client, context: phone, defaults: dp, pushesProfile: false, device: Ledger.phone).pull()
        #expect(try phone.fetchCount(FetchDescriptor<TimeMove>()) == 1)
        try await client.auth.signOut()
    }

    @Test func theMakerTakesTheServersStamps() async throws { // final review I1
        let (client, uid) = try await signedInClient()
        let mac = try ctx(), dm = defaults(), p = Project(name: "P"), f = Project(name: "F"); mac.insert(p); mac.insert(f)
        let t = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 * 1000).rounded(.down) / 1000 + 0.0006) // not whole ms
        let m = TimeMove(fromProject: p.id, toProject: f.id, startedAt: t - 3600.0004, endedAt: t - 0.0003, createdAt: t); mac.insert(m)
        try mac.save()
        let engine = SyncEngine(client: client, context: mac, defaults: dm)
        try await engine.push(userID: uid)
        try await engine.pull()
        let server: [TimeMoveRow] = try await client.from("time_move").select().execute().value
        let r = try #require(server.first)
        #expect(m.createdAt == r.createdAt && m.startedAt == r.startedAt && m.endedAt == r.endedAt && !m.isDirty)
        try await client.auth.signOut()
    }

    private struct CreditedRow: Decodable {
        let sessionID: UUID, projectID: UUID?, partStart: Date, partEnd: Date
        let focusedSec: Int, offtaskSec: Int, breakSec: Int, idleSec: Int, sleepSec: Int
        enum CodingKeys: String, CodingKey {
            case sessionID = "session_id", projectID = "project_id", partStart = "part_start", partEnd = "part_end"
            case focusedSec = "focused_sec", offtaskSec = "offtask_sec", breakSec = "break_sec", idleSec = "idle_sec", sleepSec = "sleep_sec"
        }
    }

    /// Core and the server give the same parts for the same rows (spec §8 Server). Random stints, events and moves with
    /// whole-ms times; Core reads them back from the server, so both sides hold the same numbers.
    @Test func coreAndServerAgree() async throws {
        struct LCG: RandomNumberGenerator {
            var s: UInt64
            mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s }
        }
        let seed = UInt64(Date.now.timeIntervalSince1970 * 1000)
        print("coreAndServerAgree seed \(seed)")
        var g = LCG(s: seed)
        let (client, uid) = try await signedInClient()
        let mac = try ctx(), phone = try ctx(), dp = defaults()
        let p = Project(name: "P"), f = Project(name: "F"), q = Project(name: "Q")
        for x in [p, f, q] { mac.insert(x) }
        func ms(_ m: Int64) -> Date { Credit.date(m) }
        let today = Credit.ms(Calendar.current.startOfDay(for: .now))
        let types: [SessionEventType] = [.breakStart, .breakEnd, .offtaskStart, .offtaskEnd, .idleStart, .idleEnd, .sleep, .wake]
        var cases: [UUID: String] = [:]
        for i in 0..<40 {
            let a = today - Int64(40 - i) * 86_400_000 + 9 * 3_600_000 + Int64.random(in: 0...3_600_000, using: &g)
            let b = a + Int64.random(in: 60_000...7_200_000, using: &g)
            let ev = (0..<Int.random(in: 0...8, using: &g)).map { _ in Int64.random(in: a...b, using: &g) }.sorted()
                .map { SessionEvent(types.randomElement(using: &g)!, at: ms($0)) }
            let s = SessionRecord(projectID: p.id, firstTaskID: nil, plannedMin: 0, startedAt: ms(a), allowData: Data("[]".utf8))
            s.endedAt = ms(b); s.endKind = "stopped"; s.eventsData = try JSONEncoder().encode(ev)
            s.setTotals(sessionTotals(start: ms(a), end: ms(b), events: ev)); mac.insert(s)
            var said = "stint \(a)-\(b) events \(ev.map { "\($0.type.rawValue)@\(Credit.ms($0.at) - a)" })"
            let created = today - Int64(40 - i) * 86_400_000 + 20 * 3_600_000
            for _ in 0..<Int.random(in: 0...4, using: &g) {
                func edge() -> Int64 { // anywhere, or 0-3 ms off one of the stint's edges
                    Int.random(in: 0..<3, using: &g) == 0 ? [a, b].randomElement(using: &g)! + Int64.random(in: -3...3, using: &g)
                        : Int64.random(in: a - 600_000...b + 600_000, using: &g)
                }
                let x = edge(), y = edge()
                let from = Int.random(in: 0..<5, using: &g) == 0 ? [f, q].randomElement(using: &g)! : p
                let to = [p, f, q].randomElement(using: &g)!
                let m = TimeMove(fromProject: from.id, toProject: to.id, startedAt: ms(min(x, y)), endedAt: ms(max(x, y)),
                                 createdAt: ms(created + Int64.random(in: 0...2, using: &g))) // ties on purpose
                mac.insert(m)
                said += "; move \(m.id) \(from.name)->\(to.name) \(min(x, y) - a)...\(max(x, y) - a) at +\(Credit.ms(m.createdAt) - created)"
            }
            cases[s.id] = said
        }
        try mac.save()
        try await SyncEngine(client: client, context: mac, defaults: defaults()).push(userID: uid)

        let engine = SyncEngine(client: client, context: phone, defaults: dp, pushesProfile: false, device: Ledger.phone)
        try await engine.pull()
        let moves = Ledger.moves(phone)
        #expect(moves.count == (try mac.fetchCount(FetchDescriptor<TimeMove>())))
        let ids = Array(cases.keys)
        let sessions: [SessionRow] = try await client.from("session").select().in("id", values: ids).execute().value
        let events = Dictionary(grouping: try await engine.events(of: ids), by: \.sessionID)
        let server: [CreditedRow] = try await client.from("credited_totals")
            .select("session_id,project_id,part_start,part_end,focused_sec,offtask_sec,break_sec,idle_sec,sleep_sec")
            .in("session_id", values: ids).order("part_start").execute().value
        let name = [p.id: "P", f.id: "F", q.id: "Q"]
        func line(_ pr: UUID?, _ a: Date, _ b: Date, _ t: SessionTotals) -> String {
            "\(pr.flatMap { name[$0] } ?? "?") \(Credit.ms(a))-\(Credit.ms(b)) \(t.focusedSec)/\(t.offtaskSec)/\(t.breakSec)/\(t.idleSec)/\(t.sleepSec)"
        }
        #expect(sessions.count == 40)
        var parts = 0
        for s in sessions {
            let ev = SessionEvent.list(events[s.id] ?? [])
            let end = try #require(s.endedAt)
            let core = Credit.parts(Recorded(id: s.id, projectID: s.projectID, start: s.startedAt, end: end, events: ev,
                                             totals: sessionTotals(start: s.startedAt, end: end, events: ev)), moves: moves)
                .map { line($0.projectID, $0.start, $0.end, $0.totals) }
            let sql = server.filter { $0.sessionID == s.id }.map {
                line($0.projectID, $0.partStart, $0.partEnd, SessionTotals(focusedSec: $0.focusedSec, offtaskSec: $0.offtaskSec,
                                                                           breakSec: $0.breakSec, idleSec: $0.idleSec, sleepSec: $0.sleepSec))
            }
            #expect(core == sql, "seed \(seed): \(cases[s.id] ?? "")")
            parts += core.count
        }
        #expect(parts > 40, "seed \(seed): no stint was split")
        try await client.auth.signOut()
    }

    @Test func eventsArePaged() async throws { // R1: past one page, the newest events used to be dropped
        let (client, uid) = try await signedInClient()
        let mac = try ctx(), p = Project(name: "P"); mac.insert(p)
        let start = Date.now.addingTimeInterval(-7200)
        let ev: [SessionEvent] = (0..<7).map { (i: Int) -> SessionEvent in
            SessionEvent(i % 2 == 0 ? .breakStart : .breakEnd, at: start.addingTimeInterval(Double(60 * (i + 1))))
        }
        let s = SessionRecord(projectID: p.id, firstTaskID: nil, plannedMin: 0, startedAt: start, allowData: Data("[]".utf8))
        s.endedAt = start.addingTimeInterval(3600); s.endKind = "stopped"; s.eventsData = try JSONEncoder().encode(ev); mac.insert(s)
        try mac.save()
        let engine = SyncEngine(client: client, context: mac, defaults: defaults())
        try await engine.push(userID: uid)
        let saved = SyncEngine.pageSize
        SyncEngine.pageSize = 3; defer { SyncEngine.pageSize = saved }
        let got = try await engine.events(of: [s.id])
        let at = got.map { $0.at }
        #expect(got.count == 7 && at == at.sorted())
        #expect(SessionEvent.list(got).map { $0.type } == ev.map { $0.type })
        try await client.auth.signOut()
    }
}
