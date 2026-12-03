import Foundation
import Testing
import SwiftData
import Core
@testable import StintData

/// The merge itself, without added time: a Mac and a phone record, switch, stop, sleep and cross up to three midnights, and sync in any
/// order. What was recorded is kept aside as it was, and held against what both devices have once everything has settled:
/// - no focused second is lost unless a settled stint covers it, or the spec (track from phone §3) takes it;
/// - no second is held by both devices, and a Mac settle leaves none held by both that a finished phone stint it knew of takes;
/// - after the phone's stint or Stop a Mac that went on by itself is kept only for 5 minutes of use.
/// The same devices and server as `AddedSyncFuzzTests`, with its copies of app code.
@MainActor @Suite struct MergeFuzzTests {
    typealias Fuzz = AddedSyncFuzzTests

    @MainActor final class World {
        /// A stint as it was recorded. On the Mac it is all its days; on the phone a day is all there is.
        struct Was { var start: Date, end: Date, focused: [DateInterval], project: UUID, byHand: Bool, id: UUID?, goesOn = false }
        /// Where a person began or, with nothing recorded, stopped something.
        struct Start { var id: UUID, at: Date, stop: Bool }

        var rnd: Fuzz.Random, now: Date, log: [String] = []
        let server = Fuzz.Server(), mac: Fuzz.Mac, phone: Fuzz.Phone, start: Date, cal = Fuzz.cal
        var macStep = 0, phoneStep = 0, rows: [SessionTotalsRow] = [], run: RunningSession?
        var macStarts: [Start] = [], phoneStarts: [Start] = [], seen: Set<UUID> = []
        var phoneWas: [UUID: Was] = [:]
        /// Phone stints the Mac settled with while they ran, and when. Rows of either device that the other one ended.
        var ranAtSettle: [UUID: [Date]] = [:], macSettles: [Date] = [], given: [UUID: Date] = [:]
        /// Rows a Mac settle didn't cut although it knew the phone's stint that cuts them.
        var uncut: [String] = []

        init(_ seed: UInt64) throws {
            rnd = Fuzz.Random(s: seed)
            start = ISO8601DateFormatter().date(from: "2031-03-03T08:00:00Z")!
            now = start
            mac = try Fuzz.Mac(Ledger.mac, server); phone = try Fuzz.Phone(Ledger.phone, server)
        }
        func min(_ d: Date) -> String { String(format: "%.2f", d.timeIntervalSince(start) / 60) }
        func note(_ s: String) { log.append("\(min(now)) \(s)") }
        func shown(_ d: Fuzz.Device) -> String {
            Ledger.records(d.ctx, device: d.name, since: .distantPast).map { "[\(min($0.startedAt)),\($0.endedAt.map(min) ?? "")]\($0.id.uuid.6 >> 4 == 5 ? "'" : "")" }.joined(separator: " ")
        }
        func midnight(_ d: Date) -> Bool { d == cal.dayInterval(containing: d).start }

        /// New rows, and how far the phone's reach before they are settled.
        func look() {
            for (d, isMac) in [(mac as Fuzz.Device, true), (phone, false)] {
                for r in Ledger.records(d.ctx, device: d.name, since: .distantPast) where !seen.contains(r.id) && r.id.uuid.6 >> 4 == 4 {
                    seen.insert(r.id)
                    let s = Start(id: r.id, at: r.startedAt, stop: r.endedAt == r.startedAt)
                    if !isMac { phoneStarts.append(s) } else if !midnight(r.startedAt) { macStarts.append(s) }
                }
            }
            for r in phone.own where r.id.uuid.6 >> 4 == 4 {
                let end = r.end(asOf: now, cal) ?? now
                guard end >= phoneWas[r.id]?.end ?? .distantPast else { continue }
                phoneWas[r.id] = Was(start: r.startedAt, end: end, focused: focusedStretches(start: r.startedAt, end: end, events: r.events), project: r.projectID,
                                     byHand: r.endedAt != nil && !midnight(end), id: r.id)
            }
        }
        func macSync() throws {
            guard !mac.asleep else { macStep = 0; return }
            try mac.tick(now); look()
            switch macStep {
            case 0: try mac.push(); note("mac push"); macStep = 1
            default:
                try mac.pull()
                for r in Ledger.records(mac.ctx, device: Ledger.phone, since: .distantPast) {
                    if r.end(asOf: now, cal) == nil { ranAtSettle[r.id, default: []].append(now) }
                    if let e = r.end(asOf: now, cal), r.updatedAt < e { given[r.id] = max(e, given[r.id] ?? e) }
                }
                macSettles.append(now)
                let phones = Ledger.records(mac.ctx, device: Ledger.phone, since: .distantPast), all = phones + Ledger.records(mac.ctx, device: Ledger.mac, since: .distantPast)
                let finished = phones.compactMap { r in r.end(asOf: now, cal).map { (r.startedAt, $0, r.endedAt.map { Ledger.endGiven(r, at: $0, among: all, cal) } ?? true) } }
                try mac.settle(now, attended: rnd.flip(0.2)); look()
                // What it knew had ended it cuts now: waiting until that stint's end is known for sure lets an end given meanwhile cut instead.
                // But an end given here waits for the phone's own before it cuts a stint ended by hand (item 4).
                for r in Ledger.records(mac.ctx, device: Ledger.mac, since: .distantPast) {
                    guard let e = r.endedAt, e > r.startedAt else { continue }
                    let midnight = e == cal.dayInterval(containing: e).start
                    for (s, f, g) in finished where (midnight || !g) && s.timeIntervalSince(r.startedAt) > Stint.tie && Swift.min(e, f).timeIntervalSince(Swift.max(s, r.startedAt)) > 0.01 {
                        uncut.append("[\(min(r.startedAt)),\(min(e))] is left whole over the phone's [\(min(s)),\(min(f))] after the settle at \(min(now))")
                    }
                }
                note("mac settle \(shown(mac))"); macStep = 0
                for (id, e) in mac.toClose { server.close(id, e); given[id] = max(e, given[id] ?? e) }
                mac.toClose = [:]
            }
        }
        func phoneSync() throws {
            look()
            switch phoneStep {
            case 0: try phone.push(); note("phone push"); phoneStep = 1
            case 1: run = phone.running(); phoneStep = 2
            case 2: rows = phone.totals(); run = SessionFeed.running(run, after: rows); try phone.pull(); phoneStep = 3
            default:
                let changed = try phone.take(rows, run, now)
                note("phone settle \(shown(phone))"); phoneStep = 0
                if let s = phone.superseded(now) { server.close(s.id, s.end); given[s.id] = max(s.end, given[s.id] ?? s.end) }
                if changed { try phone.push() }
            }
        }
        func act() throws {
            let p = Fuzz.projects[Int(rnd.upTo(3))]
            if rnd.flip(0.5) {
                if mac.asleep { if rnd.flip(0.5) { try sleep(false) }; return }
                try mac.tick(now); look()
                switch rnd.upTo(10) {
                case ..<3: try mac.switchTo(p, at: now, now: now); note("mac switch")
                case ..<4.5: try mac.stop(now); note("mac stop")
                case ..<8: try sleep(true); if rnd.flip(0.5) { try mac.push() }
                case ..<9: let on = !(mac.tracker.engine?.idle ?? false); try mac.apply(mac.tracker.setIdle(on, at: now), now: now); note("mac idle \(on)")
                default: if let r = mac.phone { try mac.switchTo(r.projectID, at: now, now: now); note("mac continue here") }
                }
            } else {
                look()
                switch rnd.upTo(10) {
                case ..<5: try phone.act(.switchTo(projectID: p), now); note("phone switch")
                case ..<8: try phone.act(.stop, now); note("phone stop")
                case ..<9: try phone.act(.breakStart, now); note("phone break")
                default: try phone.act(.breakEnd, now); note("phone resume")
                }
            }
            look()
        }
        func wait() { now += [2, 20, 200, 400, 3600, 5 * 3600, 14 * 3600][Int(rnd.upTo(7))] * (0.05 + rnd.unit()) }
        func sleep(_ on: Bool) throws { mac.asleep = on; try mac.apply(mac.tracker.setAsleep(on, at: now), now: now); note(on ? "mac sleeps" : "mac wakes"); look() }
        /// What random steps seldom bring about: away from a Mac that goes on, on the phone meanwhile, then back for a moment.
        func away() throws {
            let p = { Fuzz.projects[Int(self.rnd.upTo(3))] }
            try mac.switchTo(p(), at: now, now: now); note("mac switch"); try mac.push(); look()
            for _ in 0..<3 { try phoneSync() }
            now += 3600 * rnd.unit()
            if rnd.flip(0.7) { try sleep(true) }
            for _ in 0..<Int(1 + rnd.upTo(3)) {
                now += 1 + 1800 * rnd.unit(); look()
                if rnd.flip(0.3) { try phone.act(.stop, now); note("phone stop") } else { try phone.act(.switchTo(projectID: p()), now); note("phone switch") }
                look()
                if rnd.flip(0.5) { for _ in 0..<4 { try phoneSync() } }
            }
            if rnd.flip(0.5) { for _ in 0..<4 { try phoneSync() } } // or what it did last isn't heard of
            if rnd.flip(0.6) { wait() } else { now += 86400 * (1 + 1.5 * rnd.unit()) }
            if mac.asleep { try sleep(false) }
            for _ in 0..<Int(rnd.upTo(3)) {
                now += 400 * rnd.unit(); try mac.tick(now); look()
                if rnd.flip(0.6) { try mac.stop(now); note("mac stop") } else { try mac.switchTo(p(), at: now, now: now); note("mac switch") }
                look()
            }
            now += 400 * rnd.unit()
            for _ in 0..<2 { try macSync() }
        }
        func go() throws {
            let end = start + 3.5 * 86400
            if rnd.flip(0.5) { try away() }
            for _ in 0..<Int(15 + rnd.upTo(40)) where now < end {
                wait()
                switch rnd.upTo(10) {
                case ..<5: try act()
                case ..<7: try macSync()
                case ..<9.5: try phoneSync()
                default: if rnd.flip(0.5) { macStep = 0 } else { phoneStep = 0 }
                }
            }
            note("-- end")
            now += 60
            if mac.asleep { try sleep(false) }
            try settleAll()
            now += 60
            if mac.tracker.isTracking { try mac.stop(now); look() }
            try settleAll()
            if PhoneLedger.open(phone.ctx) != nil { try phone.act(.stop, now); look() }
            try settleAll()
        }
        func settleAll() throws {
            macStep = 0; phoneStep = 0
            for _ in 0..<4 { for _ in 0..<2 { now += 1; try macSync() }; for _ in 0..<8 { now += 1; try phoneSync() } }
        }

        // MARK: what must hold

        struct Row { var from: Date, to: Date, project: UUID }
        func left(_ d: Fuzz.Device) -> [Row] {
            Ledger.records(d.ctx, device: d.name, since: .distantPast).map { Row(from: $0.startedAt, to: $0.endedAt ?? now, project: $0.projectID) }.filter { $0.to > $0.from }
        }
        /// The Mac's stints over all their days.
        var macWas: [Was] {
            var out: [Was] = []
            for (i, (r, merged)) in mac.truth.enumerated() {
                let f = focusedStretches(start: r.startedAt, end: r.endedAt, events: r.events), hand = !merged && !midnight(r.endedAt)
                // Stopped by the merge and gone on from the piece after the phone's stint: one stint.
                if let j = out.lastIndex(where: { $0.goesOn && $0.project == r.projectID && $0.end >= r.startedAt }) {
                    out[j].focused = out[j].focused.compactMap { $0.start < r.startedAt ? DateInterval(start: $0.start, end: Swift.min($0.end, r.startedAt)) : nil } + f
                    out[j].end = r.endedAt; out[j].byHand = hand; out[j].goesOn = mac.wentOn.contains(i)
                } else if midnight(r.startedAt), let k = out.lastIndex(where: { $0.end == r.startedAt && $0.project == r.projectID }) {
                    out[k].end = r.endedAt; out[k].focused += f; out[k].byHand = hand; out[k].goesOn = mac.wentOn.contains(i)
                } else {
                    out.append(Was(start: r.startedAt, end: r.endedAt, focused: f, project: r.projectID, byHand: hand, id: nil, goesOn: mac.wentOn.contains(i)))
                }
            }
            return out
        }
        static func minus(_ a: [DateInterval], _ b: [Row]) -> [DateInterval] {
            var out = a
            for r in b { out = out.flatMap { i in
                guard r.from < i.end, r.to > i.start else { return [i] }
                return (r.from > i.start ? [DateInterval(start: i.start, end: r.from)] : []) + (r.to < i.end ? [DateInterval(start: r.to, end: i.end)] : [])
            } }
            return out.filter { $0.duration > 2 } // whole seconds at either end
        }
        /// Use of a Mac stint after the phone's, up to the next of them.
        func used(_ w: Was, after o: Start) -> Double {
            let from = phoneWas[o.id]?.end ?? o.at, to = phoneStarts.map(\.at).filter { $0 > o.at }.min() ?? .distantFuture
            return w.focused.reduce(0) { $0 + max(0, Swift.min($1.end, to).timeIntervalSince(max($1.start, from))) }
        }
        func usedInAll(_ w: Was, after o: Start) -> Double {
            let from = phoneWas[o.id]?.end ?? o.at
            return w.focused.reduce(0) { $0 + max(0, $1.end.timeIntervalSince(max($1.start, from))) }
        }
        func say(_ d: DateInterval) -> String { "[\(min(d.start)),\(min(d.end))]" }

        /// What broke, and what was lost only because the other device had given a stint an end it didn't have.
        func broken() -> (wrong: [String], given: [String]) {
            let m = left(mac), p = left(phone), all = m + p
            var wrong = uncut, late: [String] = []
            let began = Dictionary(macStarts.map { ($0.id, $0.at) }) { a, _ in a }
            for w in macWas {
                let offMac = w.project == Fuzz.projects[2]
                for d in Self.minus(w.focused, all) {
                    let newer = phoneStarts.filter { $0.at.timeIntervalSince(w.start) > Stint.tie && $0.at <= d.start + 1 }.sorted { $0.at < $1.at }
                    let what = "the Mac's \(say(d)) of [\(min(w.start)),\(min(w.end))]\(w.byHand ? "" : "*")"
                    guard let o = newer.last else {
                        // The phone gave it too early an end, and took what is after it.
                        if given.contains(where: { $0.value <= d.start + 2 && began[$0.key].map { abs($0.timeIntervalSince(w.start)) <= Stint.tie } ?? false }) { late.append(what) } else { wrong.append("\(what) is lost") }
                        continue
                    }
                    if !w.byHand || macSettles.contains(where: { $0 > d.start && $0 < w.end }), offMac || used(w, after: o) < 301 || newer.contains(where: { ranAtSettle[$0.id]?.contains { $0 > d.start } ?? false }) { continue }
                    if newer.contains(where: { o in given[o.id].map { $0 >= d.end - 2 } ?? false && phoneWas[o.id].map { $0.end <= d.start + 2 } ?? false }) { late.append(what) } else { wrong.append("\(what) is lost, begun over at \(min(o.at))") }
                }
            }
            for w in phoneWas.values {
                for d in Self.minus(w.focused, all) {
                    let newer = macStarts.filter { $0.at.timeIntervalSince(w.start) >= -Stint.tie && $0.at <= d.start + 1 }
                    let what = "the phone's \(say(d)) of [\(min(w.start)),\(min(w.end))]\(w.byHand ? "" : "*")"
                    if newer.contains(where: { $0.stop }) || (!w.byHand && !newer.isEmpty) { continue }
                    if newer.contains(where: { given[$0.id].map { $0 >= d.end - 2 } ?? false }) { late.append(what) } else { wrong.append("\(what) is lost") }
                }
            }
            for a in m { for b in p where Swift.min(a.to, b.to).timeIntervalSince(max(a.from, b.from)) > 0.01 {
                wrong.append("[\(min(a.from)),\(min(a.to))] on the Mac and [\(min(b.from)),\(min(b.to))] on the phone")
            } }
            for r in m {
                guard let w = macWas.first(where: { $0.project == r.project && $0.start <= r.from + 1 && $0.end >= r.to - 1 }), !w.byHand,
                      let o = phoneStarts.filter({ $0.at.timeIntervalSince(w.start) > Stint.tie && $0.at.timeIntervalSince(r.from) <= Stint.tie }).max(by: { $0.at < $1.at }),
                      usedInAll(w, after: o) < 299, !phoneStarts.contains(where: { $0.at > w.start && $0.at <= o.at && given[$0.id] != nil }) else { continue }
                wrong.append("[\(min(r.from)),\(min(r.to))] is kept for \(Int(usedInAll(w, after: o))) s of use")
            }
            return (wrong, late)
        }
    }

    @Test func nothingRecordedIsLost() throws {
        var bad = 0, late = 0, stints = 0
        for i in 0..<Fuzz.cases {
            let w = try World(Fuzz.seed &* 1_000_003 &+ UInt64(i))
            try w.go()
            let (wrong, given) = w.broken()
            stints += w.macWas.count + w.phoneWas.count; late += given.count
            if !wrong.isEmpty {
                bad += 1
                if bad <= 3 { Issue.record("case \(i): \(wrong.joined(separator: "; "))\nmac \(w.shown(w.mac))\nphone \(w.shown(w.phone))\n\(w.log.prefix { !$0.hasSuffix("-- end") }.joined(separator: "\n"))") }
            }
            let before = [w.shown(w.mac), w.shown(w.phone)]
            try w.settleAll()
            #expect([w.shown(w.mac), w.shown(w.phone)] == before, "case \(i): still changing")
            AddedTests.keep.removeLast(2)
        }
        print("fuzz: merge, \(Fuzz.cases) cases, \(stints) stints, \(bad) wrong, \(late) pieces lost to an end given by the other device, seed \(Fuzz.seed)")
        #expect(bad == 0, "\(bad) of \(Fuzz.cases) cases, seed \(Fuzz.seed)")
    }
}
