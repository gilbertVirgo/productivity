import Foundation
import Testing
@testable import Core

@Suite struct SettleTests {
    let t0 = date("2026-11-30T08:00:00Z")
    func at(_ min: Double) -> Date { t0 + min * 60 }
    func stint(_ a: Double, _ b: Double?, _ ev: [SessionEvent] = []) -> Stint { Stint(id: UUID(), startedAt: at(a), endedAt: b.map(at), events: ev) }
    func spans(_ p: [Stint.Piece]?) -> [[Double]]? { p?.map { [$0.start.timeIntervalSince(t0) / 60, $0.end.timeIntervalSince(t0) / 60] } }

    func run(_ own: Stint, _ others: [Stint], now: Double = 600, auto: Bool = false, tail: Int? = nil, ties: Bool = false, origin: Double? = nil) -> [[Double]]? {
        spans(own.yielding(to: others, origin: origin.map(at), now: at(now), auto: auto, tailMin: tail, othersWinTies: ties))
    }

    @Test func runningEndsWhereANewerOneStarted() {
        #expect(run(stint(0, nil), [stint(60, nil)], auto: true, tail: 300) == [[0, 60]])
        #expect(run(stint(60, nil), [stint(0, nil)], auto: true) == nil) // ours is the newer one
        #expect(run(stint(0, nil), [], auto: true) == nil)
    }

    @Test func aStopMarkerEndsARunningStint() {
        #expect(run(stint(0, nil), [stint(60, 60)], auto: true) == [[0, 60]])
        // Asleep since before the marker: nobody used the Mac after it.
        #expect(run(stint(0, nil, [SessionEvent(.sleep, at: at(30))]), [stint(60, 60)], auto: true, tail: 300) == [[0, 60]])
        #expect(run(stint(0, 120), [stint(60, 60)]) == nil) // the Mac's, ended by hand: the time was real
        #expect(run(stint(0, 120), [stint(60, 60)], ties: true) == [[0, 60]]) // the phone's: Stop on the Mac was meant for it
        #expect(run(stint(0, 60), [stint(60, 60)], ties: true) == nil)
    }

    @Test func realUseAfterAFinishedStintIsKept() {
        #expect(run(stint(0, nil), [stint(60, 90)], now: 120, auto: true, tail: 300) == [[0, 60], [90, 120]])
        #expect(run(stint(0, nil), [stint(60, 90)], now: 94, auto: true, tail: 300) == [[0, 60]])
        #expect(run(stint(0, nil), [stint(60, 90)], now: 120, auto: true, tail: nil) == [[0, 60]]) // off-Mac or phone
    }

    @Test func overlapOfFinishedStintsGoesToTheLaterStart() {
        let a = stint(0, 180), b = stint(60, 90)
        #expect(run(a, [b]) == [[0, 60], [90, 180]])
        #expect(run(b, [a]) == nil)
        #expect(run(stint(0, 80), [b]) == [[0, 60]])
        #expect(run(stint(0, 180), [stint(60, 90), stint(80, 100), stint(120, 130)]) == [[0, 60], [100, 120], [130, 180]])
        #expect(run(a, [stint(60, nil)]) == nil) // wait until it has finished
        #expect(run(a, [stint(180, 200)]) == nil) // touching isn't overlapping
    }

    @Test func settlingTwiceChangesNothing() {
        let b = stint(60, 90)
        for p in [stint(0, 60), stint(90, 180)] { #expect(run(p, [b]) == nil && run(p, [b], auto: true, tail: 300) == nil) }
    }

    @Test func theMinutesAddUp() {
        let a = stint(0, 180, [SessionEvent(.breakStart, at: at(50)), SessionEvent(.breakEnd, at: at(100))]), b = stint(60, 90)
        let p = a.yielding(to: [b], now: at(600), auto: false, tailMin: nil, othersWinTies: false)!
        #expect(p.map(\.totals.breakSec) == [600, 600])
        #expect(p.map(\.totals.focusedSec) == [50 * 60, 80 * 60])
        #expect(p[1].events.first == SessionEvent(.breakStart, at: at(90)))
    }

    @Test func tiesGoToTheMac() {
        let phone = stint(0, nil), mac = Stint(id: UUID(), startedAt: t0 - 0.0007, endedAt: nil)
        #expect(run(phone, [mac], auto: true, ties: true) == [[0, 0]])
        #expect(mac.yielding(to: [phone], now: at(10), auto: true, tailMin: 300, othersWinTies: false) == nil)
    }

    @Test func aMidnightSplitIsNotANewStart() {
        // Begun at 0, split off at 100; the phone was told to stop at 50.
        #expect(run(stint(100, nil), [stint(50, 50)], now: 101, auto: true, tail: 300, origin: 0) == [[100, 100]])
        #expect(run(stint(100, nil), [stint(50, 50)], now: 101, auto: true, tail: 300) == nil)
        #expect(run(stint(100, nil), [stint(50, 70)], now: 103, auto: true, tail: 300, origin: 0) == nil) // in use since 70
        #expect(run(stint(100, nil), [stint(50, 70)], now: 103, auto: true, tail: nil, origin: 0) == [[100, 100]])
        #expect(run(stint(100, nil), [stint(50, 70)], now: 160, auto: true, tail: 300, origin: 0) == nil)
    }

    @Test func aFastClockStillEndsUs() {
        #expect(run(stint(0, nil), [stint(61, nil)], now: 60, auto: true, ties: true) == [[0, 60]])
    }
}
