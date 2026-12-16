import Foundation
import Testing
import SwiftData
import Core
@testable import StintData

/// Moves made on two devices with skewed clocks, synced in any order, end with both showing the same rows (spec §6, R3).
@MainActor @Suite struct MoveSyncTests {
    struct LCG: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s }
    }
    let P = UUID(), F = UUID(), Q = UUID(), uid = UUID()
    let day = ISO8601DateFormatter().date(from: "2026-11-30T00:00:00Z")!

    func store() throws -> ModelContainer {
        try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }
    func rows(_ c: ModelContext) -> [Part] { Credit.rows(Ledger.parts(c, since: day)) }
    func said(_ c: ModelContext) -> [String] {
        rows(c).map { "\($0.sessionID) \($0.projectID) \(Credit.ms($0.start))-\(Credit.ms($0.end)) \($0.totals)" }
    }

    /// Sends every dirty move of `from` to `to` over the wire format, as push then pull would.
    func sync(_ from: ModelContext, _ to: ModelContext) throws {
        let known = Set(try to.fetch(FetchDescriptor<TimeMove>()).map(\.id))
        for m in try from.fetch(FetchDescriptor<TimeMove>()).filter(\.isDirty) {
            let r = try SyncCoding.decoder.decode(TimeMoveRow.self, from: SyncCoding.encoder.encode(Mapping.row(m, userID: uid)))
            if !known.contains(r.id) { _ = Mapping.insert(r, in: to) }
            m.syncedAt = m.updatedAt
        }
        try from.save(); try to.save()
    }

    @Test func twoDevicesAgree() throws {
        let seed = UInt64(Date.now.timeIntervalSince1970 * 1000)
        var g = LCG(s: seed), checked = 0
        for n in 0..<300 {
            let mc = try store(), pc = try store(), mac = mc.mainContext, phone = pc.mainContext
            // 4-6 stints between 08:00 and 18:00, each with 0-3 random pauses, the same ids in both stores
            var t = day.addingTimeInterval(8 * 3600)
            for _ in 0..<Int.random(in: 4...6, using: &g) {
                t += Double(Int.random(in: 0...1_800_000, using: &g)) / 1000
                let s = t, e = s + Double(Int.random(in: 60_000...5_400_000, using: &g)) / 1000
                var ev: [SessionEvent] = [], u = s
                for _ in 0..<Int.random(in: 0...3, using: &g) {
                    let (a, b): (SessionEventType, SessionEventType) = [(.breakStart, .breakEnd), (.offtaskStart, .offtaskEnd), (.idleStart, .idleEnd)].randomElement(using: &g)!
                    u += Double(Int.random(in: 1...1_200_000, using: &g)) / 1000
                    let v = u + Double(Int.random(in: 1...900_000, using: &g)) / 1000
                    guard v < e else { break }
                    ev += [SessionEvent(a, at: u), SessionEvent(b, at: v)]; u = v
                }
                let id = UUID(), p = [P, F, Q].randomElement(using: &g)!
                for c in [mac, phone] {
                    let r = SessionRecord(projectID: p, firstTaskID: nil, plannedMin: 0, startedAt: s, allowData: Data("[]".utf8))
                    r.id = id; r.endedAt = e; r.endKind = "stopped"; r.eventsData = try JSONEncoder().encode(ev)
                    r.setTotals(sessionTotals(start: s, end: e, events: ev)); c.insert(r); try c.save()
                }
                t = e
            }
            let skew = Double(Int.random(in: -600_000...600_000, using: &g)) / 1000
            var now = day.addingTimeInterval(19 * 3600)
            for _ in 0..<20 {
                now += Double(Int.random(in: 0...30_000, using: &g)) / 1000
                switch Int.random(in: 0..<4, using: &g) {
                case 0: try sync(mac, phone)
                case 1: try sync(phone, mac)
                default:
                    let onMac = Bool.random(using: &g), c = onMac ? mac : phone
                    let shown = rows(c)
                    guard let row = shown.randomElement(using: &g) else { continue }
                    let len = Credit.ms(row.end) - Credit.ms(row.start)
                    var a = Int64.random(in: -3...len, using: &g), b = Int64.random(in: a...len + 3, using: &g)
                    if Int.random(in: 0..<4, using: &g) == 0 { (a, b) = (0, len) } // the whole row
                    let range = DateInterval(start: Credit.date(Credit.ms(row.start) + a), end: Credit.date(Credit.ms(row.start) + b))
                    let to = [P, F, Q].randomElement(using: &g)!
                    let res = try Ledger.whole(c) {
                        try Ledger.move($0, shown: row, range: range, to: to, fresh: shown, device: onMac ? Ledger.mac : Ledger.phone,
                                        now: onMac ? now : now + skew)
                    }
                    guard res == .moved else { continue }
                    // R3: this device now shows the range on `to`, whatever the other clock said before
                    // (over the whole stint: segments snap to the edges they are given)
                    let lo = Credit.ms(max(range.start, row.start)), hi = Credit.ms(min(range.end, row.end)), id = row.sessionID
                    let st = try #require(try c.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })).first)
                    let segs = Credit.segments(project: st.projectID!, start: st.startedAt, end: st.endedAt!, moves: Ledger.moves(c))
                    #expect(segs.filter { $0.start < hi && $0.end > lo }.allSatisfy { $0.project == to }, "seed \(seed) case \(n): \(lo)-\(hi) \(segs)")
                    checked += 1
                }
            }
            try sync(mac, phone); try sync(phone, mac)
            #expect(said(mac) == said(phone), "seed \(seed) case \(n)")
            #expect(try mac.fetchCount(FetchDescriptor<TimeMove>()) == phone.fetchCount(FetchDescriptor<TimeMove>()))
        }
        #expect(checked > 1000, "seed \(seed): only \(checked) moves made")
    }

    /// Final review I1: the wire keeps whole ms (floored); the device that made a move takes the server's stamps on pull, so every
    /// device and the server order moves alike (rule 1).
    @Test func aPulledMoveTakesTheServersStamps() throws {
        let mc = try store(), pc = try store(), mac = mc.mainContext, phone = pc.mainContext
        let t = Credit.date(Credit.ms(day) + 36_000_000) // 10:00:00.000
        let s = SessionRecord(projectID: P, firstTaskID: nil, plannedMin: 0, startedAt: t - 3600, allowData: Data("[]".utf8))
        s.endedAt = t; s.endKind = "stopped"; s.setTotals(sessionTotals(start: t - 3600, end: t, events: [])); mac.insert(s); try mac.save()
        // A on the Mac at 10:00:00.0006 (counts as .001 here, .000 on the wire); B on the phone at .001; A has the lower id
        let a = TimeMove(fromProject: P, toProject: F, startedAt: t - 3600, endedAt: t, createdAt: t + 0.0006)
        a.id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!; mac.insert(a); try mac.save()
        func floored(_ m: TimeMove) -> TimeMoveRow {
            func f(_ d: Date) -> Date { Date(timeIntervalSince1970: (d.timeIntervalSince1970 * 1000).rounded(.down) / 1000) }
            var r = Mapping.row(m, userID: uid); r.createdAt = f(r.createdAt); r.startedAt = f(r.startedAt); r.endedAt = f(r.endedAt)
            r.serverUpdatedAt = t; return r
        }
        let server = floored(a)
        a.syncedAt = a.updatedAt // pushed
        _ = Mapping.insert(server, in: phone)
        let b = TimeMove(fromProject: P, toProject: Q, startedAt: t - 3600, endedAt: t, createdAt: t + 0.001)
        b.id = UUID(uuidString: "FFFFFFFF-0000-0000-0000-000000000001")!; phone.insert(b); try phone.save()
        _ = Mapping.insert(floored(b), in: mac)
        Mapping.apply(server, to: a) // the Mac pulls A back
        try mac.save()
        #expect(a.createdAt == server.createdAt && a.startedAt == server.startedAt && a.endedAt == server.endedAt && !a.isDirty)
        let onMac = Credit.segments(project: P, start: t - 3600, end: t, moves: Ledger.moves(mac)).map(\.project)
        let onPhone = Credit.segments(project: P, start: t - 3600, end: t, moves: Ledger.moves(phone)).map(\.project)
        #expect(onMac == [Q] && onPhone == [Q])
    }

    // MARK: the phone's feed (R1, R20)

    func row(_ end: Date?) -> SessionTotalsRow {
        SessionTotalsRow(sessionID: UUID(), projectID: P, startedAt: day, endedAt: end, focusedSec: 3600, breakSec: 0)
    }
    func ev(_ s: UUID, _ m: Double, _ t: SessionEventType) -> SessionEventRow {
        SessionEventRow(id: UUID(), userID: uid, sessionID: s, at: day + m * 60, type: t.rawValue)
    }

    @Test func anOldFeedDecodes() throws {
        let f = try JSONDecoder().decode(SessionFeed.self, from: Data(#"{"rows":[],"events":[]}"#.utf8))
        #expect(f.fetched.isEmpty && f.rows.isEmpty && f.running == nil)
        var g = SessionFeed(); let id = UUID(); g.fetched = [id: day]
        #expect(try JSONDecoder().decode(SessionFeed.self, from: JSONEncoder().encode(g)).fetched == [id: day])
    }

    /// R20 (restated): read again until this device has read the stint at least 10 minutes after it first read it ended, by its own clock.
    @Test func eventsAreReadAgainUntilTenMinutesAfterTheFirstRead() {
        let end = day + 3600, r = row(end)
        var f = SessionFeed(); f.rows = [r]
        #expect(f.wantsEvents(r))
        f.keep([], of: [r.sessionID], at: end + 60)
        #expect(f.wantsEvents(r))
        f.keep([], of: [r.sessionID], at: end + 300)
        #expect(f.wantsEvents(r))
        f.keep([], of: [r.sessionID], at: end + 660)
        #expect(!f.wantsEvents(r))
        #expect(!f.wantsEvents(row(nil))) // running: the feed's `running` carries its events
    }

    @Test func aMacThatPushesLateIsReadAgain() { // review I1: the row arrives an hour after the end, its events after the first read
        let end = day + 3600, r = row(end)
        var f = SessionFeed(); f.rows = [r]
        f.keep([], of: [r.sessionID], at: end + 3600)
        #expect(f.wantsEvents(r))
        f.keep([ev(r.sessionID, 70, .breakStart)], of: [r.sessionID], at: end + 3900)
        #expect(f.wantsEvents(r) && f.recorded(r)?.events?.count == 1)
        f.keep([ev(r.sessionID, 70, .breakStart)], of: [r.sessionID], at: end + 4200)
        #expect(!f.wantsEvents(r))
    }

    /// Review I2: the row's totals changed since the read (its events reached the server later): read again, whatever the age.
    @Test func changedTotalsAreReadAgain() {
        let end = day + 3600, r = row(end)
        var f = SessionFeed(); f.rows = [r]
        f.keep([], of: [r.sessionID], at: end + 60)
        f.keep([], of: [r.sessionID], at: end + 700)
        #expect(!f.wantsEvents(r))
        var later = r; later.focusedSec = 3300; later.breakSec = 300; f.rows = [later]
        #expect(f.wantsEvents(later))
        f.keep([ev(r.sessionID, 70, .breakStart), ev(r.sessionID, 75, .breakEnd)], of: [r.sessionID], at: end + 7200)
        #expect(!f.wantsEvents(later) && f.recorded(later)?.events?.count == 2)
    }

    @Test func aPhoneClockAheadStillReadsAgain() { // review I1: the phone's clock 11 min ahead of the Mac's, read at once
        let end = day + 3600, r = row(end)
        var f = SessionFeed(); f.rows = [r]
        f.keep([], of: [r.sessionID], at: end + 660)
        #expect(f.wantsEvents(r))
        f.keep([], of: [r.sessionID], at: end + 1260)
        #expect(!f.wantsEvents(r))
    }

    @Test func keepReplacesWhatWasReadAndDropsWhatIsGone() {
        let a = row(day + 3600), b = row(day + 3600), gone = row(day + 3600)
        var f = SessionFeed(); f.rows = [a, b, gone]
        f.keep([ev(a.sessionID, 10, .breakStart), ev(b.sessionID, 20, .breakStart), ev(gone.sessionID, 5, .breakStart)],
               of: [a.sessionID, b.sessionID, gone.sessionID], at: day)
        f.rows = [a, b]
        let newer = day + 7200
        f.keep([ev(a.sessionID, 30, .breakStart), ev(a.sessionID, 40, .breakEnd)], of: [a.sessionID], at: newer)
        #expect(f.events.filter { $0.sessionID == a.sessionID }.map(\.at) == [day + 1800, day + 2400]) // replaced
        #expect(f.events.filter { $0.sessionID == b.sessionID }.count == 1) // kept
        #expect(!f.events.contains { $0.sessionID == gone.sessionID }) // no longer listed
        #expect(f.fetched == [a.sessionID: newer, b.sessionID: day])
        #expect(f.firstRead == [a.sessionID: day, b.sessionID: day]) // the first read stays
    }

    @Test func recordedHasEventsOnlyOnceRead() {
        let a = row(day + 3600), b = row(day + 3600)
        var f = SessionFeed(); f.rows = [a, b, row(nil)]
        #expect(f.recorded(a)?.events == nil)
        f.keep([ev(b.sessionID, 10, .breakStart)], of: [a.sessionID, b.sessionID], at: day + 4000)
        #expect(f.recorded(a)?.events == [])
        #expect(f.recorded(b)?.events == [SessionEvent(.breakStart, at: day + 600)])
        #expect(f.recorded(a)?.totals == SessionTotals(focusedSec: 3600) && f.recorded(a)?.end == day + 3600)
        #expect(f.recorded(row(nil)) == nil)
    }
}
