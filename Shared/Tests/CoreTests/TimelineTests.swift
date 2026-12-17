import Foundation
import Testing
@testable import Core

@Suite struct TimelineTests {
    static let day = date("2026-12-15T00:00:00Z")
    func t(_ h: Int, _ m: Int) -> Date { Self.day.addingTimeInterval(Double(h * 3600 + m * 60)) }
    var bars: [Timeline.Bar] { [.init(id: "a", start: t(10, 10), end: t(10, 20)), .init(id: "b", start: t(11, 29), end: t(11, 32))] }
    var bounds: DateInterval { DateInterval(start: Self.day, end: t(11, 35)) } // now is 11:35

    @Test func movingABarKeepsItsLengthPushesNeighboursAndStaysInBounds() {
        // Later, onto b: b keeps what's left after it.
        #expect(Timeline.move(bars, id: "a", to: t(11, 25), bounds: bounds) == [.init(id: "a", start: t(11, 25), end: t(11, 35)), .init(id: "b", start: t(11, 35), end: t(11, 32))].filter { $0.end > $0.start })
        // Earlier, clear of anything: just moves. Past the start of the day: held at it.
        #expect(Timeline.move(bars, id: "b", to: t(10, 45), bounds: bounds) == [bars[0], .init(id: "b", start: t(10, 45), end: t(10, 48))])
        #expect(Timeline.move(bars, id: "a", to: t(-1, 0), bounds: bounds)[0] == .init(id: "a", start: Self.day, end: t(0, 10)))
        // Never past now (the bounds' end).
        #expect(Timeline.move(bars, id: "b", to: t(11, 40), bounds: bounds)[1] == .init(id: "b", start: t(11, 32), end: t(11, 35)))
    }

    @Test func stretchingIntoANeighbourShrinksIt() {
        let out = Timeline.push(bars, id: "a", edge: .end, to: t(11, 30), bounds: bounds)
        #expect(out == [.init(id: "a", start: t(10, 10), end: t(11, 30)), .init(id: "b", start: t(11, 30), end: t(11, 32))])
    }

    @Test func coveringANeighbourDeletesItAndShrinkingBackBringsItBack() {
        let covered = Timeline.push(bars, id: "a", edge: .end, to: t(11, 33), bounds: bounds)
        #expect(covered.map(\.id) == ["a"])
        #expect(Timeline.push(bars, id: "a", edge: .end, to: t(10, 30), bounds: bounds) == [.init(id: "a", start: t(10, 10), end: t(10, 30)), bars[1]])
    }

    @Test func startEdgePushesTheBarBefore() {
        let out = Timeline.push(bars, id: "b", edge: .start, to: t(10, 15), bounds: bounds)
        #expect(out == [.init(id: "a", start: t(10, 10), end: t(10, 15)), .init(id: "b", start: t(10, 15), end: t(11, 32))])
        #expect(Timeline.push(bars, id: "b", edge: .start, to: t(9, 0), bounds: bounds).map(\.id) == ["b"])
    }

    @Test func staysInsideTheDayAndKeepsAMinute() {
        #expect(Timeline.push(bars, id: "a", edge: .end, to: t(12, 0), bounds: bounds).first?.end == t(11, 35)) // not past now
        #expect(Timeline.push(bars, id: "a", edge: .end, to: t(9, 0), bounds: bounds).first?.end == t(10, 11))
        #expect(Timeline.push(bars, id: "a", edge: .start, to: t(10, 30), bounds: bounds).first?.start == t(10, 19))
    }

    @Test func snapsToFiveMinutesEdgesAndNow() {
        #expect(Timeline.snap(t(10, 12), to: [], reach: 60) == t(10, 10))
        #expect(Timeline.snap(t(10, 13), to: [], reach: 60) == t(10, 15))
        let edge = t(10, 13).addingTimeInterval(20)
        #expect(Timeline.snap(t(10, 13), to: [edge, t(11, 0)], reach: 60) == edge)
        #expect(Timeline.snap(t(10, 13), to: [t(10, 20)], reach: 60) == t(10, 15)) // too far: the grid
    }

    @Test func whatAResizeSaves() {
        let old = DateInterval(start: t(10, 10), end: t(10, 20))
        let grow = Timeline.saves(from: old, to: DateInterval(start: t(10, 0), end: t(10, 40)))
        #expect(grow.claim == [DateInterval(start: t(10, 0), end: t(10, 10)), DateInterval(start: t(10, 20), end: t(10, 40))] && grow.remove.isEmpty)
        let shrink = Timeline.saves(from: old, to: DateInterval(start: t(10, 12), end: t(10, 15)))
        #expect(shrink.claim.isEmpty && shrink.remove == [DateInterval(start: t(10, 10), end: t(10, 12)), DateInterval(start: t(10, 15), end: t(10, 20))])
        #expect(Timeline.saves(from: old, to: old) == ([], []))
    }

    @Test func shortRowsHideBehindShow() {
        let id = UUID()
        func part(_ a: Date, _ b: Date) -> Part {
            Part(sessionID: id, recordedProject: nil, projectID: nil, taskID: nil, stintStart: a, start: a, end: b, totals: SessionTotals(focusedSec: 1), exact: true)
        }
        let rows = [part(t(10, 0), t(10, 0).addingTimeInterval(14)), part(t(10, 5), t(10, 30)), part(t(11, 0), t(11, 0).addingTimeInterval(44))]
        #expect(Timeline.shown(rows, all: false).bars == [rows[1]] && Timeline.shown(rows, all: false).hidden == 2)
        #expect(Timeline.shown(rows, all: true) == (rows, 0))
    }

    @Test func idleBoxesLeaveOutWhatIsCounted() { // the morning of 2026-12-15: 4026 s idle from its start
        let s = Recorded(id: UUID(), projectID: nil, taskID: UUID(), start: t(10, 20), end: t(11, 27),
                         events: [SessionEvent(.idleStart, at: t(10, 20)), SessionEvent(.idleEnd, at: t(11, 27))], totals: SessionTotals(idleSec: 4020))
        #expect(Timeline.idle([s], moves: []) == [.init(sessionID: s.id, span: DateInterval(start: t(10, 20), end: t(11, 27)), asleep: false)])
        let focus = Move(kind: .focus, start: t(10, 20), end: t(11, 0), createdAt: t(12, 0))
        #expect(Timeline.idle([s], moves: [focus]).map(\.span) == [DateInterval(start: t(11, 0), end: t(11, 27))])
        let remove = Move(kind: .remove, start: t(11, 0), end: t(11, 27), createdAt: t(12, 1))
        #expect(Timeline.idle([s], moves: [focus, remove]).isEmpty)
        var asleep = s; asleep.events = [SessionEvent(.sleep, at: t(10, 30)), SessionEvent(.wake, at: t(10, 50))]
        #expect(Timeline.idle([asleep], moves: []).map(\.asleep) == [true])
        asleep.events = nil
        #expect(Timeline.idle([asleep], moves: []).isEmpty) // events not known here
    }
}
