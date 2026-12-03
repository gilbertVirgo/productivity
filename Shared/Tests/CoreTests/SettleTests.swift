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
        #expect(run(stint(0, nil), [stint(60, 90)], now: 94, auto: true, tail: 300) == nil) // under 5 minutes since: not known yet (ruling JJ)
        #expect(run(stint(0, nil, [SessionEvent(.sleep, at: at(90))]), [stint(60, 90)], now: 95, auto: true, tail: 300) == [[0, 60]])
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

    /// The 5 minutes are counted between two of the other device's stints, over all days. Monday is [0, 900]; used from `x` for `sec`, else asleep.
    @Test func fiveMinutesCountOverAllDaysUpToTheNextStint() {
        func used(_ a: Double, _ b: Double?, _ x: Double, _ sec: Double) -> Stint {
            stint(a, b, (x > a ? [SessionEvent(.sleep, at: at(a)), SessionEvent(.wake, at: at(x))] : []) + [SessionEvent(.sleep, at: at(x) + sec)])
        }
        func tue(_ own: Stint, mon: Stint, _ others: [Stint]) -> [[Double]]? {
            spans(own.yielding(to: others, origin: Stint.Origin(start: at(0), before: [mon]), now: at(1200), auto: true, tailMin: 300, othersWinTies: false))
        }
        let p = stint(61, 180), day = used(900, 1200, 900, 250)
        #expect(tue(day, mon: used(0, 900, 200, 50), [p]) == nil && tue(day, mon: used(0, 900, 200, 49), [p]) == [[900, 900]])
        #expect(tue(day, mon: used(0, 900, 40, 600), [stint(20, 30), p]) == [[900, 900]]) // before the last of them
        #expect(tue(day, mon: used(0, 900, 200, 50), [p, stint(950, 960)]) == [[900, 900], [900, 950]]) // before the next
        #expect(tue(used(900, 1200, 970, 250), mon: used(0, 900, 200, 50), [p, stint(950, 960)]) == [[900, 900]]) // after it
        #expect(tue(day, mon: used(0, 900, 200, 50), [p, stint(900, 900)]) == [[900, 900]]) // a Stop at midnight
        #expect(tue(used(900, 1200, 900, 0), mon: used(0, 900, 200, 300), [p]) == nil) // it goes on, used or not
        // Monday, for which Tuesday's use up to the next stint counts.
        func mon(_ next: [Stint]) -> [[Double]]? {
            spans(used(0, 900, 200, 50).yielding(to: [p] + next, origin: Stint.Origin(start: at(0), before: [], after: [used(900, 1200, 1000, 250)]),
                                                 now: at(1200), auto: true, tailMin: 300, othersWinTies: false))
        }
        #expect(mon([]) == [[0, 61], [180, 900]] && mon([stint(950, 960)]) == [[0, 61]] && mon([stint(900, 900)]) == [[0, 61]])
        #expect(mon([stint(950, 960), stint(2000, 2010)]) == [[0, 61]]) // the next, not a later one
        // Ended by hand: a later piece needs only to have been used.
        #expect(run(stint(0, 120, [SessionEvent(.sleep, at: at(50))]), [stint(60, 70)]) == [[0, 60]])
        #expect(run(stint(0, 120, [SessionEvent(.sleep, at: at(50)), SessionEvent(.wake, at: at(119))]), [stint(60, 70)]) == [[0, 60], [70, 120]])
    }

    /// An offline Mac in use syncs just after midnight, under 5 minutes after the phone's stint ended: that can't be told from
    /// a Mac that slept, so neither of its rows is judged until 5 minutes have gone by (review 6d M2, ruling JJ).
    @Test func aRunningStintIsJudgedFiveMinutesAfterThePhonesEnds() {
        let p = stint(600, 898), asleep = [SessionEvent(.sleep, at: at(900))]
        func tue(_ now: Double, _ ev: [SessionEvent] = []) -> [[Double]]? {
            spans(stint(900, nil, ev).yielding(to: [p], origin: Stint.Origin(start: at(0), before: [stint(0, 900)]), now: at(now),
                                               auto: true, tailMin: 300, othersWinTies: false))
        }
        #expect(tue(901) == nil && tue(902.9) == nil && tue(902.9, asleep) == nil) // not known yet
        #expect(tue(903) == nil) // 5 minutes of use: it goes on
        #expect(tue(903, asleep) == [[900, 900]] && tue(960, asleep) == [[900, 900]]) // asleep since midnight: the phone's
        func mon(_ now: Double, _ ev: [SessionEvent] = []) -> [[Double]]? {
            spans(stint(0, 900).yielding(to: [p], origin: Stint.Origin(start: at(0), before: [], after: [stint(900, nil, ev)]), now: at(now),
                                         auto: true, tailMin: 300, othersWinTies: false))
        }
        #expect(mon(901) == nil && mon(902.9, asleep) == nil)
        #expect(mon(903) == [[0, 600], [898, 900]] && mon(903, asleep) == [[0, 600]])
    }

    /// What is cut off a stint has a derived id (version 5). It is no new start: it loses a tie to one, whichever device's it is.
    @Test func aPieceLosesATie() {
        func piece(_ a: Double, _ b: Double?) -> Stint { Stint(id: UUID(uuidString: "00000000-0000-5000-8000-000000000001")!, startedAt: at(a), endedAt: b.map(at)) }
        #expect(piece(0, 1).cutOff && !stint(0, 1).cutOff)
        #expect(run(stint(70, nil), [piece(70, 120)], auto: true, ties: true) == nil) // the phone's stint
        #expect(run(stint(70, nil), [stint(70, 120)], auto: true, ties: true) == [[70, 70]])
        #expect(run(piece(70, 120), [stint(70, 100)]) == [[70, 70], [100, 120]]) // the Mac's piece
        #expect(run(stint(70, 120), [stint(70, 100)]) == nil)
        #expect(run(piece(70, 120), [stint(60, 70)]) == nil && run(piece(70, 120), [stint(60, 65)]) == nil) // what cut it off
        #expect(run(piece(70, 120), [stint(70, 70)], auto: true, tail: 6000) == nil) // neither did the Stop that did
        #expect(run(piece(70, 180), [stint(70, 100)], ties: true) == [[70, 70], [100, 180]]) // the phone's piece
        #expect(run(stint(70, 180), [piece(70, 100)]) == nil)
        let other = Stint(id: UUID(uuidString: "00000000-0000-5000-8000-000000000002")!, startedAt: at(70), endedAt: at(100)) // two pieces: the Mac's wins
        #expect(run(piece(70, 180), [other]) == nil && run(piece(70, 180), [other], ties: true) == [[70, 70], [100, 180]])
        // Midnight split the piece: the next day is no new start either.
        let tue = Stint(id: UUID(), startedAt: at(900), endedAt: at(1200), events: [SessionEvent(.sleep, at: at(900))])
        // Two days later: what counts is the day it was begun on.
        let wed = Stint(id: UUID(), startedAt: at(2340), endedAt: at(2640), events: [SessionEvent(.sleep, at: at(2340))])
        let days = [Stint(id: UUID(), startedAt: at(900), endedAt: at(2340), events: [SessionEvent(.sleep, at: at(900))]),
                    Stint(id: piece(0, 0).id, startedAt: at(70), endedAt: at(900), events: [SessionEvent(.sleep, at: at(70))])]
        #expect(spans(wed.yielding(to: [stint(70, 100)], origin: Stint.Origin(start: at(70), before: days), now: at(2640), auto: true, tailMin: 300, othersWinTies: false)) == [[2340, 2340]])
        for (was, want) in [(piece(70, 900), [[900.0, 900]]), (stint(70, 900), nil)] {
            var was = was
            was.events = [SessionEvent(.sleep, at: at(70))]
            #expect(spans(tue.yielding(to: [stint(70, 100)], origin: Stint.Origin(start: at(70), before: [was]), now: at(1200), auto: true, tailMin: 300, othersWinTies: false)) == want)
        }
    }

    /// What still runs over there is no reason to wait: the piece is cut now, from where it began, and yields to it once it is over.
    @Test func aPieceIsCutWhileAStintStillRuns() {
        #expect(run(stint(0, 120), [stint(60, 70), stint(70, nil)]) == [[0, 60], [70, 120]])
        #expect(run(stint(0, 120), [stint(20, 30), stint(60, 70), stint(70, nil)]) == [[0, 20], [30, 60], [70, 120]])
        #expect(run(stint(0, 120), [stint(60, 70), stint(70, 100)]) == [[0, 60], [100, 120]])
        #expect(run(stint(0, 120), [stint(60, 70), stint(70, 70)]) == [[0, 60], [70, 120]])
        #expect(run(stint(70, 120), [stint(70, nil), stint(80, 90)]) == [[70, 80], [90, 120]])
        #expect(run(stint(0, 120), [stint(60, 70), stint(75, nil)]) == [[0, 60], [70, 120]]) // no tie: as before
        #expect(run(stint(0, 120), [stint(60, 70), stint(70, nil)], ties: true) == [[0, 60], [70, 120]]) // the phone's loses the tie anyway
    }
}
