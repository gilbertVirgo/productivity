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
        /// PhoneSync.refresh. `between` runs once, after its first read: a push from the Mac can land there.
        func phoneSync(_ now: Date, between: () throws -> Void = {}) throws {
            for i in 0..<3 {
                try phone.push()
                let run = phone.running()
                if i == 0 { try between() }
                let rows = phone.totals()
                try phone.pull()
                let more = try phone.take(rows, SessionFeed.running(run, after: rows), now)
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

    // MARK: (c) five minutes of real use

    /// After the phone's stint or Stop the Mac needs 5 minutes of use to go on, the same evening and the next morning.
    @Test(arguments: How.allCases, [0.4, 2, 20, 290, 299, 300, 310, 3600]) func fiveMinutesOfUseAreNeeded(how: How, sec: Double) throws {
        for open in [600.0, 1440] where !(how == .open && open == 600) { // the phone still records on the same evening
            let p = try away(how), now = at(open, sec), stays = sec >= 300, what = "\(how), opened at \(open), +\(sec) s"
            let from = how == .stop ? 61.0 : 180
            if how != .open { try add(p, iv(400, 460), at(500)) }
            if open == 1440 { try add(p, iv(1000, 1060), at(1200)) } // at night
            try p.sleep(false, at(open))
            try p.sync(now)
            #expect(p.mac.tracker.isTracking == stays, "\(what)")
            let after = !stays ? [] : open == 600 ? [[from, .infinity]] : [[900, .infinity]] // goes on as the stint it was (item 5)
            #expect(p.held == [[0, 61]] + after, "\(what)")
            if !stays { #expect(p.added == (how == .open ? [] : [[400, 460]]) + (open == 600 ? [] : [[1000, 1060]]), "\(what)") }
            #expect(how != .open || p.phones == [[61, 900]])
        }
    }

    /// Midnight split the use in two: both parts count together, and what one of them lacks the other makes up.
    @Test(arguments: [How.stop, .stint], [0.4, 60, 179, 180, 600]) func theUseIsCountedOverMidnight(how: How, sec: Double) throws {
        for nap in [false, true] {
            let p = try away(how), from = how == .stop ? 61.0 : 180, stays = sec >= 180
            try p.sleep(false, at(898)) // 2 minutes, without a network
            if nap { try p.sleep(true, at(900)); try p.sleep(false, at(1440)) }
            let now = at(nap ? 1440 : 900, sec)
            try p.sync(now)
            #expect(p.held == [[0, 61]] + (stays ? [[from, 900], [900, .infinity]] : []), "\(how) +\(sec) s, \(nap)")
            #expect(p.mac.tracker.isTracking == stays)
            try p.sync(now + 60)
            #expect(p.held == [[0, 61]] + (stays ? [[from, 900], [900, .infinity]] : []), "\(how) +\(sec) s, \(nap)")
        }
    }

    /// A day in between is kept for what the days around it were used, and only if it was used itself.
    @Test(arguments: [How.stop, .stint]) func everyDaysUseCounts(how: How) throws {
        for (tue, wed, thu, stays) in [(100.0, 0.0, 200.0, true), (100, 0, 199, false), (100, 100, 100, true), (0, 0, 300, true)] {
            let p = try away(how)
            for (day, n) in [(1440.0, tue), (2880, wed)] where n > 0 { try p.sleep(false, at(day)); try p.sleep(true, at(day, n)) }
            try p.sleep(false, at(4320))
            try p.sync(at(4320, thu))
            var want: [[Double]] = [[0, 61]]
            if stays { want += (tue > 0 ? [[900, 2340]] : []) + (wed > 0 ? [[2340, 3780]] : []) + [[3780, .infinity]] }
            #expect(p.held == want, "\(how) \(tue) \(wed) \(thu)")
        }
    }

    /// Ended by hand in the end, before the first sync: then what was used is kept, as on one day, and what was slept through is not.
    @Test(arguments: [How.stop, .stint]) func endedByHandDaysLater(how: How) throws {
        let p = try away(how), from = how == .stop ? 61.0 : 180
        try p.sleep(false, at(800)); try p.sleep(true, at(802))
        try p.sleep(false, at(2880))
        try p.mac.stop(at(2880, 20))
        try p.sync(at(2881))
        #expect(p.held == [[0, 61], [from, 900], [2340, p.min(at(2880, 20))]], "\(how)")
    }

    /// Where a stint of the phone's cut it is no end by hand.
    @Test func aTakeoverDaysLaterIsNoEndByHand() throws {
        let p = try away(.stop)
        try p.sleep(false, at(100)); try p.sleep(true, at(101))
        try p.phone.act(.switchTo(projectID: b), at(200)); try p.phone.act(.stop, at(210))
        try p.sleep(false, at(1440)); try p.sleep(true, at(1446))
        try p.phone.act(.switchTo(projectID: b), at(1450)); try p.phoneSync(at(1451))
        try p.sleep(false, at(1455))
        try p.sync(at(1456))
        #expect(p.held == [[0, 61], [900, 1450]], "\(p.macs) \(p.phones)")
    }

    /// The phone tracks until midnight; the Mac sleeps on through two more. The first sync on waking zeroes Tuesday but can't judge
    /// the running Wednesday yet; Wednesday still follows back to Monday's start once Tuesday's end has moved (final review I1,
    /// MergeFuzz seed 60 case 254), so the phone's stint stays newer and a morning slept through isn't kept.
    @Test func aDayAfterAnEmptiedOneIsStillJudged() throws {
        let p = try away(.open)
        try p.phone.act(.switchTo(projectID: b), at(2400)); try p.phone.act(.stop, at(2500)); try p.phoneSync(at(2500.5))
        try p.sleep(false, at(2501))
        try p.sync(at(2502)) // 5 minutes since the phone's Stop haven't gone by: the running row waits
        try p.sync(at(2503))
        try p.mac.stop(at(2510)); try p.sync(at(2511))
        #expect(p.held == [[0, 61], [2500, 2510]]) // 9 minutes used after the Stop stay
        #expect(p.phones.filter { $0[1] > $0[0] } == [[61, 900], [2400, 2500]])
    }

    /// A switch taken back on the Mac (undoSwitch) leaves the suggested row empty, with the old project's row begun at the same
    /// instant. That empty row is no Stop: the phone's stint, ended by hand hours later, keeps its time after the Mac's (6d Minor 4).
    @Test func anUndoneSwitchIsNoStop() throws {
        let p = try Pair(t0)
        try p.mac.switchTo(a, at: at(0), now: at(0)); try p.macSync(at(1))
        try p.phone.act(.switchTo(projectID: b), at(10)); try p.phoneSync(at(11))
        try p.mac.switchTo(offMac, at: at(30), now: at(30)); try p.mac.switchTo(a, at: at(30), now: at(30, 5)) // taken back
        try p.mac.stop(at(40))
        try p.phone.act(.stop, at(180))
        try p.sync(at(181)); try p.sync(at(182))
        #expect(p.phones.filter { $0[1] > $0[0] } == [[10, 30], [40, 180]], "\(p.phones)") // the Mac's newer start takes 30 to 40
        #expect(p.held == [[0, 10], [30, 40]], "\(p.macs)")
    }

    // MARK: a stint that yields and goes on (item 5)

    /// The Mac yields to the phone's P1 (10 to 20) and goes on, in use. That is no new start: P2, begun on the phone at 30 before the
    /// Mac heard of it, is newer than the Mac's stint and keeps all its time (newest start wins), on both devices.
    @Test func goingOnAfterAYieldIsNoNewStart() throws {
        let p = try Pair(t0)
        try p.mac.switchTo(a, at: at(0), now: at(0)); try p.macSync(at(1))
        try p.phone.act(.switchTo(projectID: b), at(10)); try p.phone.act(.stop, at(20)); try p.phoneSync(at(21))
        try p.phone.act(.switchTo(projectID: b), at(30))
        try p.macSync(at(40)) // hears of P1 only
        #expect(p.mac.tracker.isTracking && p.held.first == [0, 10])
        try p.phone.act(.stop, at(100)); try p.mac.stop(at(100))
        try p.sync(at(101)); try p.sync(at(102))
        #expect(p.phones.filter { $0[1] > $0[0] } == [[10, 20], [30, 100]], "\(p.phones)")
        #expect(p.held == [[0, 10], [20, 30]], "\(p.macs)")
    }

    /// An end the Mac gave the phone's stint (its own switch, while it hadn't heard the phone stop) cuts nothing from a Mac stint
    /// ended by hand until the phone's own end arrives: then the Mac's use after it is kept (item 4: the Mac waits, nothing lost).
    @Test func anEndGivenHereWaitsForThePhonesOwn() throws {
        let p = try Pair(t0)
        try p.mac.switchTo(a, at: at(0), now: at(0)); try p.macSync(at(1))
        try p.phone.act(.switchTo(projectID: b), at(60)); try p.phoneSync(at(61))
        try p.phone.act(.stop, at(100)) // no signal
        try p.mac.switchTo(offMac, at: at(120), now: at(120)) // offline, in use all along
        try p.macSync(at(121)); try p.macSync(at(122)) // ends the phone's stint at 120 itself
        #expect(p.held.first == [0, 120], "\(p.macs)") // counted on both devices for now
        try p.phoneSync(at(125)); try p.macSync(at(126))
        try p.mac.stop(at(130)); try p.sync(at(131))
        #expect(p.phones.filter { $0[1] > $0[0] } == [[60, 100]], "\(p.phones)")
        #expect(p.held == [[0, 60], [100, 120], [120, 130]], "\(p.macs)")
    }

    /// The same with an end midnight gave the phone's stint, on a Mac stopped by hand (MergeFuzz seed 21 case 296).
    @Test func aMidnightGivenHereWaitsForThePhonesOwn() throws {
        let p = try Pair(t0)
        try p.mac.switchTo(a, at: at(0), now: at(0)); try p.macSync(at(1))
        try p.phone.act(.switchTo(projectID: b), at(63)); try p.phoneSync(at(64))
        try p.phone.act(.stop, at(91)) // no signal
        try p.mac.stop(at(113)); try p.macSync(at(117))
        try p.mac.switchTo(b, at: at(1315), now: at(1315)) // continue here, the next day
        try p.macSync(at(3340))
        #expect(p.held.first == [0, 113], "\(p.macs)")
        try p.phoneSync(at(3658)); try p.macSync(at(3693))
        #expect(p.held.prefix(2) == [[0, 63], [91, 113]], "\(p.macs)")
    }

    /// And a Mac stint that midnight closed: the phone's stint, still running as far as the Mac knows, takes nothing from that day
    /// until its own end comes; then the Mac's use after it is kept (MergeFuzz seed 21 case 65).
    @Test func aDayEndedByMidnightWaitsForThePhonesOwn() throws {
        let p = try Pair(t0)
        try p.mac.switchTo(a, at: at(0), now: at(0)); try p.macSync(at(1))
        try p.phone.act(.switchTo(projectID: b), at(600)); try p.phoneSync(at(601))
        try p.phone.act(.stop, at(700)) // no signal
        try p.macSync(at(1000)) // the day was closed at midnight; the phone's stint runs as far as the Mac knows
        #expect(p.held.first == [0, 900], "\(p.macs)")
        try p.phoneSync(at(1001)); try p.macSync(at(1002))
        #expect(p.held.prefix(2) == [[0, 600], [700, 900]], "\(p.macs)")
    }

    /// A stint ended by hand whose last day a cut emptied (no use after the phone's stint there) is still ended by hand: its use
    /// on the day before is kept, without 5 minutes of it (MergeFuzz seed 57 case 131).
    @Test func aLastDayEmptiedIsStillAnEndByHand() throws {
        let p = try Pair(t0)
        try p.mac.switchTo(a, at: at(0), now: at(0)); try p.macSync(at(1))
        try p.sleep(true, at(10))
        try p.phone.act(.switchTo(projectID: b), at(100)); try p.phone.act(.stop, at(850)); try p.phoneSync(at(851))
        try p.sleep(false, at(2000)); try p.mac.apply(p.mac.tracker.setIdle(true, at: at(2000, 18)), now: at(2000, 18))
        try p.mac.switchTo(offMac, at: at(3800), now: at(3800)) // the next day, by hand
        try p.sync(at(3810)); try p.sync(at(3811)); try p.sync(at(3812))
        #expect(p.held.contains { $0[0] <= 2000 && $0[1] >= 2000.3 }, "\(p.macs)")
    }

    /// When the Mac's switch really was where the phone's stint ended, waiting for the phone's own end ends once the phone has
    /// synced: the double count doesn't stay.
    @Test func anEndGivenHereThatWasRightStillCuts() throws {
        let p = try Pair(t0)
        try p.mac.switchTo(a, at: at(0), now: at(0)); try p.macSync(at(1))
        try p.phone.act(.switchTo(projectID: b), at(60)); try p.phoneSync(at(61))
        try p.mac.switchTo(offMac, at: at(120), now: at(120))
        try p.macSync(at(121)); try p.macSync(at(122))
        try p.phoneSync(at(125)); try p.macSync(at(126)); try p.phoneSync(at(127)); try p.macSync(at(128))
        try p.mac.stop(at(130)); try p.sync(at(131))
        #expect(p.phones.filter { $0[1] > $0[0] } == [[60, 120]], "\(p.phones)")
        #expect(p.held == [[0, 60], [120, 130]], "\(p.macs)")
    }

    /// Going on after a yield, the Mac is still judged by its use after the phone's next stint: under 5 minutes, it stops, and keeps
    /// nothing after that stint (MergeFuzz seed 61 case 55).
    @Test func goingOnAfterAYieldStillNeedsFiveMinutes() throws {
        let p = try Pair(t0)
        try p.mac.switchTo(a, at: at(0), now: at(0)); try p.macSync(at(1))
        try p.phone.act(.switchTo(projectID: b), at(10)); try p.phone.act(.stop, at(20)); try p.phoneSync(at(21))
        try p.sleep(true, at(50))
        try p.phone.act(.switchTo(projectID: b), at(60)); try p.phone.act(.stop, at(70)) // P2, not heard of yet
        try p.sleep(false, at(72))
        try p.macSync(at(74.4)) // hears of P1 only, and goes on
        try p.phoneSync(at(75))
        try p.macSync(at(76)) // 4 minutes of use after P2
        #expect(!p.mac.tracker.isTracking)
        #expect(p.held == [[0, 10], [20, 60]], "\(p.macs)")
    }

    /// One stint is what midnight split, and nothing else that meets it: no other project's row, no empty one, and none that was begun anew.
    @Test func onlyMidnightMakesOneStintOfRows() throws {
        let c = try Pair(t0).mac.ctx
        func row(_ p: UUID, _ x: Double, _ y: Double?) throws -> SessionRecord {
            let r = try Ledger.openStretch(c, projectID: p, startedAt: at(x)); r.endedAt = y.map { at($0) }; return r
        }
        let mon = try row(a, 0, 900), tue = try row(a, 900, 1000), again = try row(a, 1000, nil)
        let all = [try row(b, 1, 900), mon, try row(a, 900, 900), try row(b, 900, 950), tue, again]
        let o: [Stint.Origin] = [mon, tue, again].map { Ledger.origin(of: $0, in: all, cal) }
        #expect(o.map { [$0.start] + ($0.before ?? []).map(\.startedAt) } == [[at(0)], [at(0), at(0)], [at(1000)]])
        #expect(o.map { $0.after.map(\.id) } == [[tue.id], [], []])
        #expect(o.map(\.ended) == [at(1000), nil, nil])
    }

    // MARK: (a) a piece is not a new start

    enum Lid: String, CaseIterable { case asleep, used, offMac }
    /// Seconds after the Mac's Stop or switch at 120 before its first sync; the last is at 300.
    nonisolated static let after = [0.4, 2, 20, 290, 310, 10800]

    /// The phone switches from P1 to P2 at 70, over a Mac stint that is ended by hand at 120, without a network. P2 goes on.
    @Test(arguments: Lid.allCases, after) func aSwitchOnThePhoneIsKept(lid: Lid, sec: Double) throws {
        for (switched, stopped) in [(false, 100.0), (false, 330), (true, 100), (true, 330)] {
            let p = try Pair(t0), what = "\(lid), \(switched ? "switch" : "Stop"), +\(sec) s, P2 to \(stopped)"
            let mac = lid == .offMac ? offMac : a, now = at(120, sec)
            try p.mac.switchTo(mac, at: at(0), now: at(0))
            if lid == .asleep { try p.sleep(true, at(60)) }
            try p.mac.push()
            try p.phone.act(.switchTo(projectID: b), at(60))
            try p.phone.act(.switchTo(projectID: a), at(70))
            try p.phoneSync(at(71))
            if stopped == 100 { try p.phone.act(.stop, at(100)) } // not heard of: no signal
            if lid == .asleep { try p.sleep(false, at(118)) }
            if switched { try p.mac.switchTo(lid == .offMac ? a : offMac, at: at(120), now: at(120)) } else { try p.mac.stop(at(120)) }
            try p.mac.tick(now); try p.mac.push(); try p.macSync(now)
            #expect(p.macs.filter { $0[0] < 120 } == [[0, 60], [70, 120]], "\(what): cut at once; the piece from 70 yields to P2 later")
            // phoneEnd takes the piece from 70 for a newer start and ends the Mac's copy of P2 at 70, so until P2's own end
            // reaches the Mac it shows no phone stint, even while P2 runs on. Nothing is lost: the phone's row wins later.
            #expect(p.mac.phone == nil, "\(what)")
            try p.phoneSync(now + 1)
            if stopped == 100 {
                #expect(p.phones == [[60, 70], [70, 100]], "\(what)")
            } else if switched {
                #expect(p.phones == [[60, 70], [70, 120]], "\(what)") // the Mac's newer start
            } else {
                #expect(p.phones == [[60, 70], [70, .infinity]], "\(what)")
                try p.phone.act(.stop, at(330))
            }
            #expect(p.mac.phone == nil, "\(what): P2's end hasn't reached the Mac")
            for n in [0.0, 60] { try p.sync(max(now, at(331)) + n) }
            // Each minute once, and what was used here after P2 is kept. Asleep or not: it was ended by hand.
            #expect(p.held == [[0, 60]] + (stopped == 100 ? [[100, 120]] : []) + (switched ? [[120, .infinity]] : []), "\(what)")
            #expect(p.phones == [[60, 70], [70, stopped == 100 ? 100 : switched ? 120 : 330]], "\(what)")
        }
    }

    /// Real use on the Mac to 120, by hand; the phone went from P1 (60 to 70) to P2 and stopped it with no signal. Nothing is waited for:
    /// the Mac's time after the phone's Stop stays, however the copy of P2 here is given an end.
    @Test func whatTheMacUsedAfterThePhonesStopStays() throws {
        for (lid, stop) in [(false, 100.0), (false, 80), (true, 100)] { for form in ["switch", "midnight"] {
            let p = try Pair(t0), what = "\(form), Stop at \(stop), lid closed: \(lid)"
            try p.mac.switchTo(a, at: at(0), now: at(0)); try p.macSync(at(1)); try p.phoneSync(at(2))
            if lid { try p.sleep(true, at(60)) }
            try p.phone.act(.switchTo(projectID: b), at(60)); try p.phone.act(.switchTo(projectID: a), at(70))
            try p.phoneSync(at(71)) // then no signal
            try p.phone.act(.stop, at(stop))
            if lid { try p.sleep(false, at(105)) }
            try p.mac.tick(at(120)); try p.mac.stop(at(120)); try p.macSync(at(121)); try p.macSync(at(122))
            if form == "switch" { try p.mac.switchTo(b, at: at(125), now: at(125)); try p.macSync(at(126)); try p.macSync(at(127)) }
            else { try p.macSync(at(1500)); try p.macSync(at(1501)) }
            for i in [0.0, 1, 2, 3] { try p.phoneSync(at(1510 + i)); try p.macSync(at(1510.5 + i)) }
            if p.mac.tracker.isTracking { try p.mac.stop(at(1520)); try p.sync(at(1521)) }
            let from = lid ? 105.0 : stop, used = Ledger.records(p.mac.ctx, device: Ledger.mac, since: .distantPast).filter { $0.startedAt < at(121) }.map(\.focusedSec).reduce(0, +)
            #expect(p.phones == [[60, 70], [70, stop]], "\(what)")
            #expect(p.held.filter { $0[0] < 121 } == [[0, 60], [stop, 120]], "\(what)")
            #expect(used == Int((60 + 120 - from) * 60), "\(what)")
        } }
    }

    /// Asleep from 5; the phone stops it at 10, tracks to 20, then P1 50 to 70 and P2 from 70, and adds 25 to 45: free. The Mac is opened
    /// at 118 and stopped or switched at 120, before it syncs. The added time stays.
    @Test func timeAddedWhileTheMacSleptStays() throws {
        for switched in [false, true] {
            let p = try Pair(t0)
            try p.mac.switchTo(a, at: at(0), now: at(0)); try p.macSync(at(1)); try p.phoneSync(at(2))
            try p.sleep(true, at(5)); try p.mac.push()
            try p.phone.act(.switchTo(projectID: b), at(10)); try p.phone.act(.stop, at(20)); try p.phoneSync(at(21))
            try p.phone.act(.switchTo(projectID: a), at(50)); try p.phone.act(.switchTo(projectID: b), at(70)); try p.phoneSync(at(71))
            try add(p, iv(25, 45), at(75))
            try p.sleep(false, at(118)); try p.mac.tick(at(120))
            if switched { try p.mac.switchTo(b, at: at(120), now: at(120)) } else { try p.mac.stop(at(120)) }
            try p.macSync(at(121))
            #expect(p.spans(p.mac.ctx, Ledger.added) == [[25, 45]], "switched: \(switched)")
            for i in [0.0, 1, 2] { try p.phoneSync(at(122 + i)); try p.macSync(at(122.5 + i)) }
            try p.phone.act(.stop, at(200)); for i in [0.0, 1, 2] { try p.phoneSync(at(201 + i)); try p.macSync(at(201.5 + i)) }
            #expect(p.added == [[25, 45]], "switched: \(switched)")
        }
    }

    /// The Mac's app is an older one and has cut a piece off that begins where P2 did: P2 goes on. Once the Mac has this version the piece gives way.
    @Test func aPieceOfTheMacsIsNoNewStart() throws {
        let p = try Pair(t0), m = UUID(), tail = SyncIDs.derived(m, "tail", Int(at(70).timeIntervalSince1970))
        try p.phone.act(.switchTo(projectID: b), at(60)); try p.phone.act(.switchTo(projectID: a), at(70))
        for (id, x, y) in [(m, 0.0, 60.0), (tail, 70, 120)] {
            let r = try Ledger.openStretch(p.mac.ctx, projectID: a, startedAt: at(x))
            r.id = id; r.endedAt = at(y); r.endKind = "stopped"; r.updatedAt = at(121)
        }
        try p.mac.ctx.save(); try p.mac.push()
        try p.phoneSync(at(130))
        #expect(p.phones == [[60, 70], [70, .infinity]])
        try p.phone.act(.stop, at(110))
        try p.sync(at(131)); try p.sync(at(132))
        #expect(p.phones == [[60, 70], [70, 110]] && p.held == [[0, 60], [110, 120]])
    }

    // MARK: Stop it first (add time §2, §4)

    enum Wake: String, CaseIterable { case sameDay, nextDay, crashed, crashedNextDay }

    /// The Mac tracks from 0 and goes quiet at 60: the lid is closed, or the app crashes. Until the phone ends its stint, by a Stop
    /// or a stint of its own, nothing after its start is free; time before it is. Then the time after that is added, and it stays
    /// when the Mac wakes, the same day or after midnight, or is opened again and recovers what the crash left open.
    @Test(arguments: [How.stop, .stint], Wake.allCases) func stopItFirst(how: How, wake: Wake) throws {
        let p = try Pair(t0), what = "\(how), \(wake)", crashed = wake == .crashed || wake == .crashedNextDay
        try p.mac.switchTo(a, at: at(0), now: at(0))
        if crashed { try p.mac.tick(at(60)) } else { try p.sleep(true, at(60)) }
        try p.mac.push()
        try p.phoneSync(at(200))
        func refused(_ span: DateInterval, _ now: Date) -> Bool { // asked only: nothing is added
            freeTime(in: span, occupied: p.phone.recorded(now, sure: false).map(\.span)).isEmpty
        }
        let quiet = p.phone.recorded(at(200), sure: false).filter { $0.projectID == a }
        #expect(quiet.map(\.span) == [DateInterval(start: at(0), end: at(200))] && quiet.map { p.min($0.seen) } == [60], "\(what)")
        #expect(refused(iv(100, 110), at(200)) && refused(iv(190, 199), at(200)), "\(what)")
        try add(p, iv(-30, -10), at(200)) // before it began
        try p.phone.act(how == .stop ? .stop : .switchTo(projectID: b), at(210))
        if how == .stint { try p.phone.act(.stop, at(230)) }
        try p.phoneSync(at(231))
        #expect(p.phone.recorded(at(231), sure: false).allSatisfy { $0.seen == nil }, "\(what)")
        #expect(refused(iv(150, 160), at(232)), "\(what)") // the Mac's still: when it wakes, its stint covers the sleep
        try p.phoneSync(at(233)) // and on the next refresh, which reads what that one told the server
        #expect(refused(iv(150, 160), at(234)), "\(what)")
        try add(p, iv(240, 300), at(310))
        let open = wake == .sameDay || wake == .crashed ? 400.0 : 1000
        if crashed { // opened again: what was running is closed where it was last saved
            p.mac.tracker = Tracker(calendar: cal); p.mac.record = nil
            #expect(try Ledger.recoverOrphans(p.mac.ctx, now: at(open), allowanceSec: 3600).count == 1, "\(what)")
        } else { try p.sleep(false, at(open)) }
        try p.sync(at(open, 5))
        #expect(p.added == [[-30, -10], [240, 300]], "\(what)")
        #expect(p.held.first == [0, crashed ? 60 : 210], "\(what)")
        try p.sync(at(open, 65)); try p.sync(at(open + 60))
        #expect(p.added == [[-30, -10], [240, 300]], "\(what)")
    }

    /// Time added before the phone heard of the quiet stint: until the Mac wakes or the phone ends it, only what it last said takes it back.
    @Test func aQuietStintTrimsOnlyWhatWasSeen() throws {
        let p = try Pair(t0)
        try p.mac.switchTo(a, at: at(0), now: at(0))
        try p.sleep(true, at(60)); try p.mac.push()
        #expect(try p.phone.add(iv(100, 110), project: b, taken: p.phone.recorded(at(120), sure: false), now: at(120)) == [iv(100, 110)])
        try p.phoneSync(at(200))
        #expect(p.spans(p.phone.ctx, Ledger.added) == [[100, 110]])
    }

    /// Seed 53 of the fuzz, case 241. An off-Mac stint goes quiet; time is added the day after, before the phone hears of the stint;
    /// the phone's next stint ends it on the server, past midnight. The Mac, waking, ends it at midnight, so the added time is nobody's.
    @Test func aQuietStintTheyEndedPastMidnightTrimsNothingAfterIt() throws {
        let p = try Pair(t0)
        try p.mac.switchTo(offMac, at: at(600), now: at(600))
        try p.sleep(true, at(870)); try p.mac.push()
        #expect(try p.phone.add(iv(950, 960), project: b, taken: p.phone.recorded(at(970), sure: false), now: at(970)) == [iv(950, 960)])
        try p.phone.act(.switchTo(projectID: b), at(1000))
        try p.phoneSync(at(1001)) // hears of the Mac's stint and ends it at 1000
        try p.phoneSync(at(1002))
        try p.phone.act(.stop, at(1010))
        try p.sleep(false, at(1100))
        for m in [1100.0, 1101, 1110] { try p.sync(at(m)) }
        #expect(p.held == [[600, 900]])
        #expect(p.added == [[950, 960]])
    }

    /// The same, with the Stop the next day: the sleep before and after midnight is the Mac's, the time after the Stop is free.
    @Test(arguments: [false, true]) func stopItFirstAfterMidnight(crashed: Bool) throws {
        let p = try Pair(t0)
        try p.mac.switchTo(a, at: at(0), now: at(0))
        if crashed { try p.mac.tick(at(60)) } else { try p.sleep(true, at(60)) }
        try p.mac.push()
        try p.phoneSync(at(1000))
        try p.phone.act(.stop, at(1000))
        try p.phoneSync(at(1001)); try p.phoneSync(at(1002))
        for x in [500.0, 950] {
            #expect(freeTime(in: iv(x, x + 10), occupied: p.phone.recorded(at(1003), sure: false).map(\.span)).isEmpty, "\(crashed) \(x)")
        }
        try add(p, iv(1010, 1020), at(1030))
        if crashed {
            p.mac.tracker = Tracker(calendar: cal); p.mac.record = nil
            _ = try Ledger.recoverOrphans(p.mac.ctx, now: at(1100), allowanceSec: 3600)
        } else { try p.sleep(false, at(1100)) }
        try p.sync(at(1100, 5)); try p.sync(at(1101)); try p.sync(at(1110))
        #expect(p.added == [[1010, 1020]], "\(crashed)")
    }

    /// Seed 31 of the fuzz. The Mac sleeps through the phone's stint to midnight and wakes the day after, with time added that
    /// morning; its push lands while the phone refreshes. Its piece from midnight must not read as a stint begun then.
    @Test func aWakePushDuringARefreshTrimsNothing() throws {
        let p = try Pair(t0)
        try p.mac.switchTo(a, at: at(2520), now: at(2520))
        try p.sleep(true, at(2660)); try p.mac.push()
        try p.phoneSync(at(2700))
        try p.phone.act(.switchTo(projectID: b), at(2850))
        try p.phoneSync(at(2851)) // closes the Mac's stint at 2850 on the server; the phone's runs to midnight (3780)
        try add(p, iv(4130, 4240), at(4250))
        try p.phone.act(.switchTo(projectID: b), at(4370))
        try p.phoneSync(at(4371))
        try p.sleep(false, at(4840)) // cut at midnight, a piece from 3780 runs
        try p.phoneSync(at(4960)) { try p.mac.tick(at(4960)); try p.mac.push() }
        #expect(p.spans(p.phone.ctx, Ledger.added) == [[4130, 4240]]) // the Mac hasn't pulled it yet
        for m in [4961.0, 4962, 4970] { try p.sync(at(m)) }
        #expect(p.added == [[4130, 4240]])
    }
}
