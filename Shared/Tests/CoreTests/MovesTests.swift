import Foundation
import Testing
@testable import Core

/// Shared vectors are in MoveVectorsTests.swift.
@Suite struct MovesTests: MoveCases {
    @Test func withoutEventsASplitShowsWholeOnTheRecordedProject() { // R1
        var s = stint(3); s.events = nil
        let whole = Credit.parts(s, moves: [mv(3, P, F, "08:40:00.000", "09:52:00.000")])
        #expect(whole.map(\.projectID) == [F] && whole[0].totals == s.totals && !whole[0].exact) // whole moves need no events
        let part = Credit.parts(s, moves: [mv(3, P, F, "09:00:00.000", "09:30:00.000")])
        #expect(part.map(\.projectID) == [P] && part[0].totals == s.totals && !part[0].exact)
        #expect(Credit.totals(s, from: at(3, "09:00:00.000"), to: at(3, "09:30:00.000")) == nil)
        #expect(Credit.totals(s, from: s.start, to: s.end) == s.totals)
    }

    @Test func partsKeepTheStintsStart() { // R5
        let p = Credit.parts(stint(3), moves: [mv(3, P, F, "09:00:00.000", "09:30:00.000")])
        #expect(p.allSatisfy { $0.stintStart == at(3, "08:40:00.000") && $0.summary.startedAt == at(3, "08:40:00.000") })
    }

    @Test func movesFigure() {
        #expect(Credit.totals(stint(3), from: at(3, "09:00:00.000"), to: at(3, "09:30:00.000")) == SessionTotals(focusedSec: 1080, breakSec: 720))
        #expect(Credit.totals(stint(3), from: at(3, "09:12:00.000"), to: at(3, "09:20:00.000"))?.focusedSec == 0)
    }

    @Test func aPartWithNothingInItIsNoPart() { // 4.22: under a second inside one whole second holds nothing
        let p = Credit.parts(stint(3), moves: [mv(3, P, F, "09:00:00.200", "09:00:00.700")])
        #expect(p.map(\.projectID) == [P, P] && p.allSatisfy { !$0.totals.isZero })
    }

    @Test func rowsFoldWhatHasNoFocusedTime() { // R14 4.23, 4.25
        let s = stint(3) // break 09:10-09:22 alone moved to F: no focused time, so it joins the row before it
        let rows = Credit.rows(Credit.parts(s, moves: [mv(3, P, F, "09:10:00.000", "09:22:00.000")]))
        #expect(rows.count == 1 && rows[0].projectID == P && rows[0].totals == s.totals && rows[0].start == s.start && rows[0].end == s.end)
        let all = Recorded(id: UUID(), projectID: P, start: at(3, "11:00:00.000"), end: at(3, "11:10:00.000"),
                           events: [SessionEvent(.idleStart, at: at(3, "11:00:00.000"))], totals: SessionTotals(idleSec: 600))
        #expect(Credit.rows(Credit.parts(all, moves: [])).isEmpty) // nothing focused: not shown
    }

    @Test func fuzz() { // sums, no negatives, order of moves doesn't matter, moving back restores
        var g = SplitMix(seed: 20261203)
        let day = at(1, "08:00:00.000")
        for _ in 0..<2000 {
            let t0 = day.addingTimeInterval(Double(g.next(1000)) / 1000) // sub-second start
            let len = Double(60 + g.next(7200))
            let ev: [SessionEvent] = (0..<g.next(8)).map { _ in
                SessionEvent([.breakStart, .breakEnd, .idleStart, .idleEnd, .offtaskStart, .offtaskEnd, .sleep, .wake][g.next(8)],
                             at: t0 + Double(g.next(Int(len * 1000))) / 1000)
            }
            let s = Recorded(id: UUID(), projectID: P, start: t0, end: t0 + len, events: ev, totals: sessionTotals(start: t0, end: t0 + len, events: ev))
            let moves: [Move] = (0..<g.next(5)).map { _ in
                let a = t0 + Double(g.next(Int(len * 1000)) - 3) / 1000, b = a + Double(g.next(Int(len * 1000))) / 1000
                return Move(fromProject: [P, P, Q][g.next(3)], toProject: [P, F, Q][g.next(3)], start: a, end: b,
                            createdAt: t0 + Double(g.next(3)) / 1000) // ties on purpose
            }
            let parts = Credit.parts(s, moves: moves)
            let sum = parts.reduce(SessionTotals()) { $0 + $1.totals }
            let split = Credit.segments(project: P, start: s.start, end: s.end, moves: moves).count > 1
            #expect(sum == (split ? sessionTotals(start: Credit.date(Credit.ms(s.start)), end: Credit.date(Credit.ms(s.end)), events: ev) : s.totals))
            #expect(parts.allSatisfy { [$0.totals.focusedSec, $0.totals.breakSec, $0.totals.idleSec, $0.totals.offtaskSec, $0.totals.sleepSec].allSatisfy { $0 >= 0 } })
            #expect(zip(parts, parts.dropFirst()).allSatisfy { $0.end <= $1.start })
            #expect(Credit.parts(s, moves: moves.reversed()) == parts)
            let back = Move(fromProject: P, toProject: P, start: s.start, end: s.end, createdAt: t0 + 1)
            #expect(Credit.parts(s, moves: moves + [back]).map(\.projectID) == [P])
        }
    }
}

/// Seeded, so a failure can be run again.
struct SplitMix { var s: UInt64; init(seed: UInt64) { s = seed }
    mutating func next(_ n: Int) -> Int { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return n <= 0 ? 0 : Int((z ^ (z >> 31)) % UInt64(n)) }
}
