import Foundation
import Testing
import SwiftData
import Core
@testable import StintData

/// Added time against a Mac and a phone that record, take over, stop, sleep, cross midnight and sync in any order, steps interleaved:
/// no added second is lost unless the stints, once everything has settled, cover it (or what is left between them is under a minute).
/// Real: Ledger, PhoneLedger, Tracker, SessionFeed, Mapping and the wire's rounding. Copies of app code, kept as short as they can be:
/// AppState.settle/refreshPhone/apply (`Mac`), PhoneSync.take/refresh (`Phone`), SyncEngine.push/pull and the server's stale check.
@MainActor @Suite struct AddedSyncFuzzTests {
    nonisolated static let env = ProcessInfo.processInfo.environment
    nonisolated static let cases = env["STINT_FUZZ_CASES"].flatMap { Int($0) } ?? 60
    nonisolated static let seed = env["STINT_FUZZ_SEED"].flatMap { UInt64($0) } ?? 1
    static let overlap = 0.01
    static let cal = PeriodCalendar(timeZone: TimeZone(identifier: "Europe/London")!)
    static let uid = UUID(), projects = [UUID(), UUID(), UUID()] // the last is off-Mac

    struct Random { // SplitMix64
        var s: UInt64
        mutating func next() -> UInt64 {
            s &+= 0x9E3779B97F4A7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
        mutating func flip(_ p: Double) -> Bool { unit() < p }
        mutating func upTo(_ n: Double) -> Double { unit() * n }
    }

    /// The `session` and `session_event` tables.
    final class Server {
        var rows: [UUID: SessionRow] = [:], events: [UUID: [Int: SessionEvent]] = [:]
        static func wire<T: Codable>(_ v: T) -> T { try! SyncCoding.decoder.decode(T.self, from: SyncCoding.encoder.encode(v)) }
        func upsert(_ r: SessionRow, _ ev: [SessionEvent]) {
            let r = Self.wire(r)
            if let old = rows[r.id], r.updatedAt < old.updatedAt {} else { rows[r.id] = r } // reject_stale
            for (i, e) in ev.enumerated() where events[r.id]?[i] == nil { events[r.id, default: [:]][i] = SessionEvent(e.type, at: Self.wire([e.at])[0]) } // ignoreDuplicates
        }
        func events(_ id: UUID) -> [SessionEvent] { (events[id] ?? [:]).sorted { $0.key < $1.key }.map(\.value).sorted { $0.at < $1.at } }
        func close(_ id: UUID, _ end: Date) { // closeForeign
            if var r = rows[id], r.endedAt == nil { r.endedAt = Self.wire([end])[0]; r.endKind = "stopped"; rows[id] = r }
        }
    }

    @MainActor class Device {
        let ctx: ModelContext, name: String, server: Server
        init(_ name: String, _ server: Server) throws {
            self.name = name; self.server = server
            let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            AddedTests.keep.append(c); ctx = c.mainContext
            for (i, id) in AddedSyncFuzzTests.projects.enumerated() { let p = Project(name: "P\(i)"); p.id = id; p.offMac = i == 2; ctx.insert(p) }
            try ctx.save()
        }
        func all() throws -> [SessionRecord] { try ctx.fetch(FetchDescriptor<SessionRecord>()) }
        func push() throws { // SyncEngine.push
            for r in try all() where r.isDirty && (r.device == name || r.device == Ledger.added) {
                server.upsert(Mapping.row(r, userID: AddedSyncFuzzTests.uid), r.events)
                r.syncedAt = r.updatedAt
            }
            try ctx.save()
        }
        func pull() throws { // SyncEngine.pull
            let mine = Dictionary(uniqueKeysWithValues: try all().map { ($0.id, $0) })
            for r in server.rows.values {
                if r.device == Ledger.added || (name == Ledger.mac && r.device == Ledger.phone) {
                    if r.device == Ledger.added, let s = mine[r.id], s.updatedAt >= r.updatedAt { continue }
                    let s = mine[r.id] ?? SessionRecord(projectID: r.projectID, firstTaskID: nil, plannedMin: 0, startedAt: r.startedAt, allowData: Data("[]".utf8))
                    if mine[r.id] == nil { ctx.insert(s) }
                    Mapping.mirror(r, events: r.device == Ledger.added ? [] : server.events(r.id), into: s)
                } else if r.device == name, let s = mine[r.id] { _ = Mapping.apply(r, to: s) }
            }
            try ctx.save()
        }
        func trim(_ recorded: [Taken], now: Date) throws -> Bool {
            try Ledger.whole(ctx) { try Ledger.trimAdded($0, recorded: recorded.map(\.span), device: name, now: now) }
        }
        func add(_ span: DateInterval, project: UUID, taken: [Taken], now: Date) throws -> [DateInterval] {
            try Ledger.whole(ctx) { try Ledger.addTime($0, projectID: project, in: span, taken: taken.map(\.span), device: name, now: now).map { DateInterval(start: $0.startedAt, end: $0.endedAt!) } }
        }
    }

    /// AppState, without what it shows.
    final class Mac: Device {
        var tracker = Tracker(calendar: AddedSyncFuzzTests.cal), record: SessionRecord?, phone: SessionRecord?, toClose: [UUID: Date] = [:]
        var asleep = false
        /// What was recorded, as it was before the merge changed it, and whether the merge ended it.
        var truth: [(stint: StretchResult, merged: Bool)] = [], merging = false
        /// Stops of `truth` that the merge took back: the stint went on (AppState.goOn).
        var wentOn: Set<Int> = []
        func tracked(_ id: UUID) -> TrackedTask {
            TrackedTask(id: id, allowlist: Allowlist(entries: [], ownBundleID: "x"), offMac: id == AddedSyncFuzzTests.projects[2])
        }
        func apply(_ out: [Tracker.Output], now: Date) throws {
            for o in out {
                switch o {
                case let .ended(r):
                    truth.append((r, merging))
                    guard let rec = record else { continue }
                    try Ledger.closeStretch(ctx, record: rec, result: r, day: AddedSyncFuzzTests.cal.dayInterval(containing: r.startedAt), allowanceSec: 3600, now: now)
                    record = nil
                case let .started(id, at): record = try Ledger.openStretch(ctx, projectID: id, startedAt: at) // old stints: on projects
                default: break
                }
            }
            if let e = tracker.engine, let r = record { try Ledger.checkpoint(ctx, record: r, events: e.events, allowAdded: [], at: now) }
        }
        func tick(_ now: Date) throws { try apply(tracker.tick(at: now), now: now) }
        func switchTo(_ id: UUID, at when: Date, now: Date) throws {
            try apply(tracker.switchTo(tracked(id), at: when), now: now)
            if phone != nil { try refreshPhone(now) }
        }
        func stop(_ now: Date) throws {
            if tracker.isTracking { try apply(tracker.stop(at: now), now: now) }
            else if let p = phone { // stopPhone
                let m = try Ledger.openStretch(ctx, taskID: nil, projectID: p.projectID, startedAt: now)
                m.endedAt = m.startedAt; m.endKind = StretchEnd.stopped.rawValue
                try ctx.save(); try refreshPhone(now)
            }
        }
        func refreshPhone(_ now: Date) throws {
            let since = now.addingTimeInterval(-Ledger.settleWindow), cal = AddedSyncFuzzTests.cal
            let own = Ledger.records(ctx, device: Ledger.mac, since: since), phones = Ledger.records(ctx, device: Ledger.phone, since: since)
            phone = nil
            for r in phones where r.endedAt == nil {
                guard let e = Ledger.phoneEnd(r, own: own, phones: phones, now: now, calendar: cal) else { phone = r; continue }
                r.endedAt = e; r.endKind = StretchEnd.stopped.rawValue; toClose[r.id] = e
            }
            try ctx.save()
        }
        func recorded(_ now: Date, sure: Bool) -> [Taken] { Ledger.recordedOnMac(ctx, sure: sure, now: now, calendar: AddedSyncFuzzTests.cal) }
        func settle(_ now: Date, attended: Bool) throws {
            try tick(now)
            let since = now.addingTimeInterval(-Ledger.settleWindow), cal = AddedSyncFuzzTests.cal, offMac = AddedSyncFuzzTests.projects[2]
            let others = Ledger.records(ctx, device: Ledger.phone, since: since).map { $0.stint(asOf: now, cal) }
            var yielded: (project: UUID, piece: SessionRecord, onBreak: Bool)?
            if let r = record, let e = tracker.engine, let p = tracker.currentID,
               let pieces = Stint(id: r.id, startedAt: e.startedAt, endedAt: nil, events: e.events)
                   .yielding(to: others, origin: Ledger.origin(of: r, in: Ledger.records(ctx, device: Ledger.mac, since: since), cal),
                             now: now, auto: true, tailMin: p == offMac ? nil : 300, othersWinTies: false) {
                let onBreak = e.onBreak
                merging = true; try apply(tracker.stop(at: now), now: now); merging = false
                let made = try Ledger.cut(ctx, r, into: pieces, now: now)
                if pieces.count > 1, pieces.last?.end == now, let last = made.last, last.startedAt == pieces.last?.start { yielded = (p, last, onBreak) }
            }
            try Ledger.settleClosed(ctx, device: Ledger.mac, others: others, now: now, calendar: cal) { $0.projectID != offMac }
            try refreshPhone(now)
            if let y = yielded, phone == nil { // AppState.goOn
                let out = tracker.resume(tracked(y.project), from: y.piece.startedAt, events: y.piece.events, onBreak: y.onBreak, at: now)
                if out.contains(where: { if case .started = $0 { true } else { false } }) { ctx.delete(y.piece); wentOn.insert(truth.count - 1); try apply(out, now: now) }
                else { try apply(out, now: now); try switchTo(y.project, at: now, now: now) }
            }
            _ = try trim(recorded(now, sure: true), now: now)
            if attended, let p = phone, let pid = p.projectID, now.timeIntervalSince(p.startedAt) < 60, p.events.isEmpty { try switchTo(pid, at: p.startedAt, now: now) }
        }
    }

    final class Phone: Device {
        var feed = SessionFeed()
        var own: [SessionRecord] { Ledger.records(ctx, device: Ledger.phone, since: .distantPast) }
        var mine: Set<UUID> { Set((own + Ledger.records(ctx, device: Ledger.added, since: .distantPast)).map(\.id)) }
        func totals() -> [SessionTotalsRow] {
            server.rows.values.map { SessionTotalsRow(sessionID: $0.id, projectID: $0.projectID, startedAt: $0.startedAt, endedAt: $0.endedAt, focusedSec: 0, breakSec: 0) }
        }
        func unlisted(_ rows: [SessionTotalsRow]) -> Bool { // SyncEngine.totalsThenPull
            let listed = Set(rows.map(\.sessionID))
            return Ledger.records(ctx, device: Ledger.added, since: .distantPast).contains { !$0.isDirty && !listed.contains($0.id) }
        }
        func running() -> RunningSession? {
            let ids = Set(own.map(\.id))
            return server.rows.values.filter { $0.endedAt == nil && !ids.contains($0.id) }.max { $0.startedAt < $1.startedAt }
                .map { RunningSession(id: $0.id, projectID: $0.projectID, firstTaskID: nil, startedAt: $0.startedAt, lastSeen: $0.updatedAt, events: server.events($0.id), device: $0.device) }
        }
        func recorded(_ now: Date, sure: Bool) -> [Taken] { Ledger.recordedOnPhone(ctx, feed: feed, mine: mine, sure: sure, now: now, calendar: AddedSyncFuzzTests.cal) }
        func superseded(_ now: Date) -> (id: UUID, end: Date)? {
            guard let r = feed.running, let next = own.first(where: { $0.startedAt.timeIntervalSince(r.startedAt) > Stint.tie }) else { return nil }
            return (r.id, next.startedAt) // PhoneSync.superseded
        }
        func take(_ rows: [SessionTotalsRow], _ run: RunningSession?, _ now: Date) throws -> Bool {
            feed.rows = rows; feed.running = run
            let settled = try PhoneLedger.settle(ctx, mac: feed.others(than: mine), now: now, calendar: AddedSyncFuzzTests.cal)
            return try trim(recorded(now, sure: true), now: now) || settled
        }
        func act(_ cmd: SessionCommand, _ now: Date) throws {
            let mac = superseded(now) == nil ? feed.running : nil
            _ = try PhoneLedger.act(ctx, cmd, over: mac, now: now, calendar: AddedSyncFuzzTests.cal)
        }
    }

    /// One case. Times move forward by anything from seconds to hours; each device syncs in steps that the other's fall between.
    @MainActor final class World {
        var rnd: Random, now: Date, log: [String] = [], accepted: [DateInterval] = []
        let server = Server(), mac: Mac, phone: Phone
        var macStep = 0, phoneStep = 0, rows: [SessionTotalsRow] = [], run: RunningSession?, retried = false
        let start: Date
        init(_ seed: UInt64) throws {
            rnd = Random(s: seed)
            start = ISO8601DateFormatter().date(from: "2031-03-03T08:00:00Z")! // ahead of the clock: PhoneLedger stamps no earlier than now
            now = start
            mac = try Mac(Ledger.mac, server); phone = try Phone(Ledger.phone, server)
        }
        func note(_ s: String) { log.append("\(String(format: "%.1f", now.timeIntervalSince(start) / 60)) \(s)") }
        func macSync() throws {
            guard !mac.asleep else { macStep = 0; return }
            try mac.tick(now)
            switch macStep {
            case 0: try mac.push(); note("mac push"); macStep = 1
            default:
                try mac.pull(); try mac.settle(now, attended: rnd.flip(0.3)); note("mac pull, settle \(shown(mac))"); macStep = 0
                for (id, e) in mac.toClose { server.close(id, e) }
                mac.toClose = [:]
            }
        }
        func phoneSync() throws {
            switch phoneStep {
            case 0: try phone.push(); note("phone push"); phoneStep = 1; retried = false
            case 1: run = phone.running(); phoneStep = 2
            case 2: rows = phone.totals(); run = SessionFeed.running(run, after: rows); note("phone totals"); phoneStep = 3
            case 3:
                try phone.pull(); note("phone pull"); phoneStep = 4
                if !retried, phone.unlisted(rows) { retried = true; phoneStep = 2 }
            default:
                let changed = try phone.take(rows, run, now)
                note("phone take \(shown(phone))"); phoneStep = changed ? 0 : 9
                if let s = phone.superseded(now) { server.close(s.id, s.end) }
                if phoneStep == 9 { phoneStep = 0 }
            }
        }
        func shown(_ d: Device) -> String {
            let all = ((try? d.all()) ?? []).filter { $0.device == d.name || $0.device == Ledger.added }.sorted { $0.startedAt < $1.startedAt }
            return all.map { "\($0.device.prefix(1))[\(Int($0.startedAt.timeIntervalSince(start) / 60)),\($0.endedAt.map { "\(Int($0.timeIntervalSince(start) / 60))" } ?? "")]" }.joined(separator: " ")
        }
        func act() throws {
            let onMac = rnd.flip(0.5), p = AddedSyncFuzzTests.projects[Int(rnd.upTo(3))]
            if onMac {
                if mac.asleep { if rnd.flip(0.5) { mac.asleep = false; try mac.apply(mac.tracker.setAsleep(false, at: now), now: now); note("mac wakes") }; return }
                try mac.tick(now)
                switch rnd.upTo(10) {
                case ..<3: try mac.switchTo(p, at: now, now: now); note("mac switch")
                case ..<5: try mac.stop(now); note("mac stop")
                case ..<7.5: try mac.apply(mac.tracker.setAsleep(true, at: now), now: now); mac.asleep = true; note("mac sleeps"); if rnd.flip(0.5) { try mac.push() }
                case ..<8.5: let on = !(mac.tracker.engine?.idle ?? false); try mac.apply(mac.tracker.setIdle(on, at: now), now: now); note("mac idle \(on)")
                default: if let r = mac.phone, let p = r.projectID { try mac.switchTo(p, at: now, now: now); note("mac continue here") }
                }
            } else {
                switch rnd.upTo(10) {
                case ..<4: try phone.act(.switchTo(taskID: p), now); note("phone switch")
                case ..<7: try phone.act(.stop, now); note("phone stop")
                case ..<8.5: try phone.act(.breakStart, now); note("phone break")
                default: try phone.act(.breakEnd, now); note("phone resume")
                }
            }
        }
        func add() throws {
            let onMac = rnd.flip(0.5)
            guard !(onMac && mac.asleep) else { return }
            if onMac { try mac.tick(now) } else { try PhoneLedger.closeExpired(phone.ctx, now: now, calendar: AddedSyncFuzzTests.cal) }
            let end = now - rnd.upTo(rnd.flip(0.7) ? 4 * 3600 : 30 * 3600), from = max(start, end - 120 - rnd.upTo(2 * 3600))
            guard end > from else { return }
            let span = DateInterval(start: from, end: end), p = AddedSyncFuzzTests.projects[Int(rnd.upTo(3))]
            let taken = onMac ? mac.recorded(now, sure: false) : phone.recorded(now, sure: false)
            let made = try (onMac ? mac as Device : phone).add(span, project: p, taken: taken, now: now)
            accepted += made
            for m in made { note("\(onMac ? "mac" : "phone") adds [\(Int(m.start.timeIntervalSince(start) / 60)),\(Int(m.end.timeIntervalSince(start) / 60))]") }
        }
        func sleep(_ on: Bool) throws { mac.asleep = on; try mac.apply(mac.tracker.setAsleep(on, at: now), now: now); note(on ? "mac sleeps" : "mac wakes") }
        /// Away from a Mac that goes on: it sleeps while the phone tracks, switches, stops and adds; then it is opened, and may be
        /// stopped or switched before it syncs.
        func away() throws {
            let p = { AddedSyncFuzzTests.projects[Int(self.rnd.upTo(3))] }
            try mac.switchTo(p(), at: now, now: now); note("mac switch"); try mac.push()
            for _ in 0..<5 { now += 1; try phoneSync() }
            now += 1 + 600 * rnd.unit(); try sleep(true); try mac.push()
            for _ in 0..<Int(1 + rnd.upTo(4)) {
                now += 1 + 1800 * rnd.unit()
                let stop = rnd.flip(0.5)
                try phone.act(stop ? .stop : .switchTo(taskID: p()), now); note(stop ? "phone stop" : "phone switch")
                if stop { // added in the gap, before the phone goes on, in whole seconds as the forms give it
                    func s(_ d: Date) -> Date { Date(timeIntervalSinceReferenceDate: d.timeIntervalSinceReferenceDate.rounded()) }
                    let from = s(now + 30 + 300 * rnd.unit()); now = from + 60 + 1800 * rnd.unit()
                    let made = try phone.add(DateInterval(start: from, end: s(now - 30 * rnd.unit())), project: p(), taken: phone.recorded(now, sure: false), now: now)
                    accepted += made
                    for m in made { note("phone adds [\(Int(m.start.timeIntervalSince(start) / 60)),\(Int(m.end.timeIntervalSince(start) / 60))]") }
                }
                if rnd.flip(0.5) { for _ in 0..<5 { now += 1; try phoneSync() } }
            }
            if rnd.flip(0.5) { // still on the phone: one stint, then the next
                for _ in 0..<2 { now += 1 + 1800 * rnd.unit(); try phone.act(.switchTo(taskID: p()), now); note("phone switch") }
                for _ in 0..<5 { now += 1; try phoneSync() }
            }
            now += rnd.flip(0.7) ? 1 + 3600 * rnd.unit() : 86400 * (1 + rnd.unit())
            try sleep(false)
            for _ in 0..<Int(rnd.flip(0.2) ? 0 : 1 + rnd.upTo(2)) {
                now += 1 + 300 * rnd.unit(); try mac.tick(now)
                if rnd.flip(0.5) { try mac.stop(now); note("mac stop") } else { try mac.switchTo(p(), at: now, now: now); note("mac switch") }
            }
            macStep = 0; for _ in 0..<2 { now += 1; try macSync() }
        }
        func go() throws {
            if rnd.flip(0.5) { try away() }
            for _ in 0..<Int(20 + rnd.upTo(40)) {
                now += [1, 20, 400, 3600, 6 * 3600][Int(rnd.upTo(5))] * (0.05 + rnd.unit())
                switch rnd.upTo(10) {
                case ..<3: try act()
                case ..<4.5: try add()
                case ..<7: try macSync()
                case ..<9.5: try phoneSync()
                default: if rnd.flip(0.5) { macStep = 0 } else { phoneStep = 0 } // the network goes
                }
            }
            // Everybody awake, online and done.
            note("-- end")
            now += 60
            if mac.asleep { mac.asleep = false; try mac.apply(mac.tracker.setAsleep(false, at: now), now: now) }
            try settleAll()
            now += 60
            if mac.tracker.isTracking { try mac.stop(now) }
            try settleAll()
            if PhoneLedger.open(phone.ctx) != nil { try phone.act(.stop, now) }
            try settleAll()
        }
        func settleAll() throws {
            macStep = 0; phoneStep = 0
            for _ in 0..<4 { for _ in 0..<2 { now += 1; try macSync() }; for _ in 0..<15 { now += 1; try phoneSync() }; phoneStep = 0 }
        }
        /// Accepted time that neither added rows nor stints hold in the end, pieces under a minute left out.
        func lost() throws -> [DateInterval] {
            let held = try mac.all().filter { $0.device != Ledger.phone }.map { ($0.startedAt, $0.endedAt ?? now) }
                + phone.own.map { ($0.startedAt, $0.endedAt ?? now) }
            return accepted.flatMap { freeTime(in: $0, occupied: held.map { DateInterval(start: $0, end: max($0, $1)) }) }
                .filter { $0.duration > 60.01 }
        }
        /// Added time that a settled stint or other added time holds too, and for how long.
        func twice() -> [DateInterval] {
            func span(_ r: SessionRecord) -> DateInterval { DateInterval(start: r.startedAt, end: max(r.startedAt, r.endedAt ?? now)) }
            let rows = Ledger.addedRows(mac.ctx)
            let stints = (Ledger.records(mac.ctx, device: Ledger.mac, since: .distantPast) + phone.own).map(span)
            return rows.enumerated().flatMap { i, r in (stints + rows[(i + 1)...].map(span)).compactMap { span(r).intersection(with: $0) } }
                .filter { $0.duration > AddedSyncFuzzTests.overlap }
        }
    }

    @Test func noAddedSecondIsLostUnlessAStintHoldsIt() throws {
        var bad = 0, added = 0
        for i in 0..<Self.cases {
            let w = try World(Self.seed &* 1_000_003 &+ UInt64(i))
            try w.go()
            added += w.accepted.count
            let lost = try w.lost()
            if !lost.isEmpty {
                bad += 1
                if bad <= 3 {
                    Issue.record("case \(i): lost \(lost.map { "[\($0.start.timeIntervalSince(w.start) / 60), \($0.end.timeIntervalSince(w.start) / 60)]" })\n\(w.log.prefix(90).joined(separator: "\n"))")
                }
            }
            // As the server stores them: a device keeps the sub-millisecond time it made, the other has the wire's.
            func rows(_ c: ModelContext) -> Set<[String]> {
                Set(Ledger.addedRows(c).map { r in [r.id.uuidString] + Server.wire([r.startedAt, r.endedAt!]).map { "\($0.timeIntervalSince(w.start))" } })
            }
            #expect(rows(w.mac.ctx) == rows(w.phone.ctx), "case \(i): the devices differ")
            let twice = w.twice()
            #expect(twice.isEmpty, "case \(i): held twice \(twice.map { [$0.start.timeIntervalSince(w.start) / 60, $0.end.timeIntervalSince(w.start) / 60] })\n\(w.log.prefix(90).joined(separator: "\n"))")
            // It settles down: another full exchange changes no added row.
            let stamps = { Dictionary(uniqueKeysWithValues: Ledger.records(w.mac.ctx, device: Ledger.added, since: .distantPast).map { ($0.id, $0.updatedAt) }) }
            let before = stamps()
            try w.settleAll()
            #expect(stamps() == before, "case \(i): still changing")
            AddedTests.keep.removeLast(2)
        }
        print("fuzz: \(Self.cases) cases, \(added) pieces added, \(bad) cases lost time, seed \(Self.seed)")
        #expect(bad == 0, "\(bad) of \(Self.cases) cases lost time, \(added) pieces added, seed \(Self.seed)")
    }
}
