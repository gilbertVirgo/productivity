import Foundation
import Testing
import SwiftData
import Core
@testable import StintData

/// Two devices from start to finish, with the fuzz's Mac, Phone and Server (real Tracker, Ledger, PhoneLedger, SessionFeed, Mapping).
/// Minutes count from Monday 9:00; 900 is midnight.
@MainActor @Suite struct MergeTests {
    typealias Fuzz = AddedSyncFuzzTests
    let cal = Fuzz.cal, a = Fuzz.projects[0], b = Fuzz.projects[1], offMac = Fuzz.projects[2]
    let t0 = ISO8601DateFormatter().date(from: "2031-03-03T09:00:00Z")! // ahead of the clock, see the fuzz
    func at(_ min: Double, _ sec: Double = 0) -> Date { t0 + min * 60 + sec }
    func iv(_ x: Double, _ y: Double) -> DateInterval { DateInterval(start: at(x), end: at(y)) }

    @MainActor final class Pair {
        let server = Fuzz.Server(), mac: Fuzz.Mac, phone: Fuzz.Phone, t0: Date
        init(_ t0: Date) throws {
            self.t0 = t0
            mac = try Fuzz.Mac(Ledger.mac, server); phone = try Fuzz.Phone(Ledger.phone, server)
        }
        func sleep(_ on: Bool, _ now: Date) throws { try mac.apply(mac.tracker.setAsleep(on, at: now), now: now) }
        func macSync(_ now: Date) throws {
            try mac.tick(now); try mac.push(); try mac.pull(); try mac.settle(now, attended: false)
            for (id, e) in mac.toClose { server.close(id, e) }
            mac.toClose = [:]
        }
        func phoneSync(_ now: Date) throws {
            for _ in 0..<3 {
                try phone.push()
                let rows = phone.totals()
                try phone.pull()
                let more = try phone.take(rows, phone.running(), now)
                if let s = phone.superseded(now) { server.close(s.id, s.end) }
                if !more { return }
            }
        }
        /// The way a first sync goes: each device pushes what it has before it settles, and the other may read that.
        func sync(_ now: Date) throws {
            try mac.tick(now); try mac.push()
            try phoneSync(now); try macSync(now); try macSync(now); try phoneSync(now); try macSync(now)
        }
        func min(_ d: Date?) -> Double { d.map { ($0.timeIntervalSince(t0) / 60 * 1000).rounded() / 1000 } ?? .infinity }
        func spans(_ c: ModelContext, _ device: String) -> [[Double]] {
            Ledger.records(c, device: device, since: .distantPast).map { [min($0.startedAt), min($0.endedAt)] }
        }
        var macs: [[Double]] { spans(mac.ctx, Ledger.mac) }
        var phones: [[Double]] { spans(phone.ctx, Ledger.phone) }
        var held: [[Double]] { macs.filter { $0[1] > $0[0] } }
        var added: [[Double]] { // the same on both, whole minutes
            let m = spans(mac.ctx, Ledger.added), p = spans(phone.ctx, Ledger.added)
            return m == p ? m.map { $0.map { $0.rounded() } } : [[-1]]
        }
    }

    enum How: String, CaseIterable { case stop, stint, open }
    /// The lid is closed at 60, and at 61 the phone stops what the Mac tracks, or tracks: to 180, or until midnight ends it.
    func away(_ how: How) throws -> Pair {
        let p = try Pair(t0)
        try p.mac.switchTo(a, at: at(0), now: at(0))
        try p.sleep(true, at(60)); try p.mac.push()
        try p.phoneSync(at(60.5))
        try p.phone.act(how == .stop ? .stop : .switchTo(projectID: b), at(61))
        if how == .stint { try p.phone.act(.stop, at(180)) }
        try p.phoneSync(at(how == .stint ? 181 : 62))
        return p
    }
    func add(_ p: Pair, _ span: DateInterval, _ now: Date) throws {
        let made = try p.phone.add(span, project: b, taken: p.phone.recorded(now, sure: false), now: now)
        #expect(made == [span]) // accepted as free
        try p.phoneSync(now)
    }

    // MARK: (b) several midnights

    /// Asleep over two or three nights: every day is cut like the first, and time added on one of them stays.
    @Test(arguments: How.allCases, [0.4, 2, 20, 290, 310, 3600]) func everyDayOfASleepingMacIsCut(how: How, sec: Double) throws {
        for nights in [2.0, 3] {
            let p = try away(how), day = nights * 1440, now = at(day, sec)
            try add(p, iv(1620, 1680), at(1700)) // Tuesday noon
            try p.sleep(false, at(day))
            try p.sync(now)
            #expect(p.held.filter { $0[0] < day - 540 } == [[0, 61]], "\(how) \(nights) nights, +\(sec) s")
            #expect(p.added == [[1620, 1680]], "\(how) \(nights) nights, +\(sec) s")
            let all = p.macs
            try p.sync(now + 60)
            #expect(p.macs.filter { $0[1] != .infinity }.allSatisfy { all.contains($0) || $0[0] >= day }) // and that is that
        }
    }

    /// Used for an hour after the phone's Stop: the days after that go on from there, however little they were used.
    @Test func theDaysAfterRealUseStay() throws {
        for how in [How.stop, .stint] {
            let p = try away(how)
            try p.sleep(false, at(190)); try p.sleep(true, at(250)) // no network yet
            try p.sleep(false, at(1440)); try p.sleep(true, at(1440, 200))
            try p.sleep(false, at(2880))
            try p.sync(at(2880, 1))
            let end = how == .stop ? 61.0 : 180
            #expect(p.held.filter { $0[0] < 2340 } == [[0, 61], [end, 900], [900, 2340]], "\(how)")
            try p.sync(at(2881))
            #expect(p.held.filter { $0[0] < 2340 } == [[0, 61], [end, 900], [900, 2340]], "\(how)")
        }
    }
}
