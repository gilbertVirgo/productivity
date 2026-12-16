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
        let head = Credit.parts(s, moves: [mv(3, P, F, "08:40:00.000", "09:00:00.000")]) // first stretch moved: still the recorded project
        #expect(head.map(\.projectID) == [P] && head[0].totals == s.totals && !head[0].exact)
    }

    @Test func msRoundsToTheNearest() { // as the wire and Postgres do
        #expect(Credit.ms(Date(timeIntervalSince1970: 1.9996)) == 2000 && Credit.ms(Date(timeIntervalSince1970: 1.0004)) == 1000)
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
        let ev = [SessionEvent(.breakStart, at: at(3, "08:40:00.000")), SessionEvent(.breakEnd, at: at(3, "08:50:00.000"))]
        let early = Recorded(id: UUID(), projectID: P, start: at(3, "08:40:00.000"), end: at(3, "09:52:00.000"), events: ev,
                             totals: sessionTotals(start: at(3, "08:40:00.000"), end: at(3, "09:52:00.000"), events: ev))
        let first = Credit.rows(Credit.parts(early, moves: [mv(3, P, F, "08:40:00.000", "08:50:00.000")])) // a break first joins the row after it
        #expect(first.count == 1 && first[0].projectID == P && first[0].start == early.start && first[0].totals == early.totals)
    }

    @Test func fuzz() { // sums, no negatives, order of moves doesn't matter, moving back restores
        var g = SplitMix(seed: 20261203)
        let day = at(1, "08:00:00.000")
        for _ in 0..<2000 {
            let t0 = g.next(4) == 0 ? day + Double(g.next(1000)) + 0.9996 // sub-ms edges that round up a second
                                    : day.addingTimeInterval(Double(g.next(1000)) / 1000) // sub-second start
            let len = Double(60 + g.next(7200))
            let ev: [SessionEvent] = (0..<g.next(8)).map { _ in
                SessionEvent([.breakStart, .breakEnd, .idleStart, .idleEnd, .offtaskStart, .offtaskEnd, .sleep, .wake][g.next(8)],
                             at: t0 + Double(g.next(Int(len * 1000))) / 1000)
            }
                + (g.next(3) == 0 ? [SessionEvent(.breakStart, at: t0)] : []) // in the stint's first part-second: counted from its whole-ms start
            let computed = sessionTotals(start: t0, end: t0 + len, events: ev)
            let stored = g.next(4) == 0 ? computed + SessionTotals(focusedSec: 1) : computed // one project over all: the stored totals stand
            let s = Recorded(id: UUID(), projectID: P, start: t0, end: t0 + len, events: ev, totals: stored)
            let moves: [Move] = (0..<g.next(5)).map { _ in
                let a = t0 + Double(g.next(Int(len * 1000)) - 3) / 1000, b = a + Double(g.next(Int(len * 1000))) / 1000
                return Move(fromProject: [P, P, Q][g.next(3)], toProject: [P, F, Q][g.next(3)], start: a, end: b,
                            createdAt: t0 + Double(g.next(3)) / 1000) // ties on purpose
            }
            let parts = Credit.parts(s, moves: moves)
            let sum = parts.reduce(SessionTotals()) { $0 + $1.totals }
            let split = Credit.isSplit(task: nil, project: P, start: s.start, end: s.end, moves: moves)
            #expect(sum == (split ? sessionTotals(start: Credit.date(Credit.ms(s.start)), end: Credit.date(Credit.ms(s.end)), events: ev) : s.totals))
            #expect(parts.allSatisfy { [$0.totals.focusedSec, $0.totals.breakSec, $0.totals.idleSec, $0.totals.offtaskSec, $0.totals.sleepSec].allSatisfy { $0 >= 0 } })
            #expect(zip(parts, parts.dropFirst()).allSatisfy { $0.end <= $1.start })
            #expect(Credit.parts(s, moves: moves.reversed()) == parts)
            let back = Move(fromProject: P, toProject: P, start: s.start, end: s.end, createdAt: t0 + 1)
            #expect(Credit.parts(s, moves: moves + [back]).map(\.projectID) == [P])
        }
    }
}

extension Credit { // stints with no task: groups never asked
    static func parts(_ r: Recorded, moves: [Move]) -> [Part] { parts(r, moves: moves, group: { _ in nil }) }
}

@Suite struct MoveKindsTests: MoveCases {
    @Test func aRemovalWithoutEventsShowsWhole() { // R1
        var s = tstint(20, 1); s.events = nil
        let p = Credit.parts(s, moves: [km(20, .remove, "09:00:00.000", "09:30:00.000")], group: { groups[$0] })
        #expect(p.count == 1 && p[0].taskID == T(1) && p[0].projectID == P && p[0].totals == s.totals && !p[0].exact)
        #expect(Credit.parts(s, moves: [km(20, .remove, "08:40:00.000", "09:52:00.000")], group: { groups[$0] }).isEmpty) // all of it: none
    }

    @Test func cancellingWhatIsntThereDoesNothing() {
        let m = [km(17, .task, "09:00:00.000", "09:30:00.000", task: 2)]
        #expect(told(tstint(17, 1), m + [km(17, .cancel, "09:00:00.000", "09:30:00.000", cancels: UUID())]) == told(tstint(17, 1), m))
        #expect(told(tstint(17, 1), m + [km(17, .cancel, "09:00:00.000", "09:30:00.000", cancels: m[0].id)]) == told(tstint(17, 1), []))
    }

    @Test func aTaskMoveOverAWholeStintNeedsNoEvents() {
        var s = tstint(17, 1); s.events = nil
        let p = Credit.parts(s, moves: [km(17, .task, "08:40:00.000", "09:52:00.000", task: 2)], group: { groups[$0] })
        #expect(p.map(\.taskID) == [T(2)] && p[0].projectID == F && p[0].totals == s.totals)
    }

    @Test func undoGivesBackTheSameTotals() { // spec §6: every gesture undoes to identical credited totals
        let before = [km(17, .task, "08:40:00.000", "09:20:00.000", task: 2)]
        let gesture = [km(17, .task, "09:00:00.000", "09:40:00.000", "10:01:00.000", task: 4), km(17, .remove, "09:40:00.000", "09:52:00.000", "10:01:00.000")]
        let undo = gesture.map { km(17, .cancel, "08:40:00.000", "09:52:00.000", "10:02:00.000", cancels: $0.id) }
        #expect(told(tstint(17, 1, idle: true), before + gesture + undo) == told(tstint(17, 1, idle: true), before))
    }
}

/// Seeded, so a failure can be run again.
struct SplitMix { var s: UInt64; init(seed: UInt64) { s = seed }
    mutating func next(_ n: Int) -> Int { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return n <= 0 ? 0 : Int((z ^ (z >> 31)) % UInt64(n)) }
}
