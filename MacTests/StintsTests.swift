import AppKit
import Foundation
import SwiftUI
import Testing
import Core
import StintData
@testable import Stint

@MainActor @Suite struct StintsTests {
    typealias Screen = AddTimeTests.Screen
    let p = UUID(), f = UUID(), q = UUID()
    /// 12:00 today, so the rows sit on the form's first day whenever it runs.
    var noon: Date { _ = afternoon; return Calendar.current.startOfDay(for: .now) + 43200 }

    /// A finished stint of `recorded`, shown as `project` (moved whole when they differ).
    func row(_ a: Date, _ b: Date, _ project: UUID, recorded: UUID? = nil, events: [SessionEvent]? = []) -> (Part, Recorded) {
        let r = Recorded(id: UUID(), projectID: recorded ?? project, start: a, end: b, events: events,
                         totals: sessionTotals(start: a, end: b, events: events ?? []))
        let moves = recorded.map { [Move(fromProject: $0, toProject: project, start: a, end: b, createdAt: b)] } ?? []
        return (Credit.parts(r, moves: moves)[0], r)
    }

    // MARK: menu

    @Test func theMenuListsActiveProjectsAndThisRowsOwn() {
        let acme = Project(name: "Acme"), old = Project(name: "Old"), gone = Project(name: "Gone"), other = Project(name: "Zeta"), shown = Project(name: "Bygone")
        for x in [old, gone, other, shown] { x.archivedAt = noon }
        let (r, _) = row(noon, noon + 3600, shown.id, recorded: old.id)
        #expect(StintsMenu.projects([other, acme, gone, old, shown], row: r).map(\.name) == ["Acme", "Bygone", "Old"])
        let (mine, _) = row(noon, noon + 3600, acme.id)
        #expect(StintsMenu.projects([other, acme, gone], row: mine).map(\.name) == ["Acme"])
    }

    // MARK: Move part's check

    @Test func moveCheckSays() {
        let a = noon + 37, b = noon + 72 * 60 + 37 // 12:00:37 to 13:12:37, a break 12:30:37 to 12:42:37
        let (r, rec) = row(a, b, p, events: [SessionEvent(.breakStart, at: a + 1800), SessionEvent(.breakEnd, at: a + 2520)])
        func check(_ from: Date, _ to: Date, known: Bool = true) -> MoveCheck {
            .make(row: r, from: from, to: to) { known ? Credit.totals(rec, from: $0.start, to: $0.end) : nil }
        }
        #expect(check(noon + 600, noon + 300).problem == "To must be after From")
        #expect(check(noon + 600, noon + 600).problem == "To must be after From")
        #expect(check(a + 1860, a + 2400).problem == "No focused time in this range.")
        #expect(check(noon + 600, noon + 1200, known: false).problem == notHere)
        // Picked minutes under a minute from the row's edges are its edges (R14 4.26).
        let whole = check(noon, noon + 72 * 60)
        #expect(whole.range == DateInterval(start: a, end: b) && whole.sec == 3600 && whole.problem == nil)
        // A minute in the middle stays; the figure is focused time only.
        let mid = check(noon + 600, noon + 3000)
        #expect(mid.range == DateInterval(start: noon + 600, end: noon + 3000) && mid.sec == 2400 - 720)
        // Outside the row is the row.
        #expect(check(noon - 3600, noon + 600).range?.start == a)
    }

    // MARK: on screen

    final class Box {
        var rows: [Part] = [], result: MoveResult? = .moved, moves: [(Part, DateInterval, UUID)] = [], said: [String] = [], closed = 0
        var totals: (Part, DateInterval) -> SessionTotals? = { _, _ in nil }
    }

    func form(_ b: Box, _ projects: [Project]) -> StintsForm {
        StintsForm(projects: projects, rows: { _ in b.rows }, movable: { b.totals($0, $1) },
                   move: { b.moves.append(($0, $1, $2)); return b.result },
                   name: { id in projects.first { $0.id == id }?.name ?? "Another project" }, close: { b.closed += 1 },
                   now: { self.noon }, say: { b.said.append($0) })
    }

    func twoRows() -> (Box, [Project]) {
        let acme = Project(name: "Acme"), halden = Project(name: "Halden"), b = Box()
        b.rows = [row(noon - 7200, noon - 3600, acme.id).0, row(noon - 3000, noon - 1200, halden.id).0]
        return (b, [acme, halden])
    }

    @Test func aDayListsItsRows() {
        let (b, projects) = twoRows()
        let s = Screen(form(b, projects))
        #expect(s.says.contains("Stints"))
        for w in [clockText(noon - 7200), clockText(noon - 3000), "Acme", "Halden", "1h 00m", "30m"] { #expect(s.says.contains(w), "\(w)") }
        #expect(s.menu(1).contains("Halden") && s.menu(1).contains("Move part"))
    }

    /// A row's project may be archived, or not known here (R8, 4.16): it still reads on the row.
    @Test func archivedAndUnknownProjectsAreNamed() {
        let acme = Project(name: "Acme"), old = Project(name: "Oldco"), b = Box()
        old.archivedAt = noon
        b.rows = [row(noon - 7200, noon - 3600, old.id).0, row(noon - 3000, noon - 1200, UUID()).0]
        let s = Screen(form(b, [acme, old]))
        #expect(s.chosen(1) == "Oldco" && s.chosen(2) == "Another project")
        #expect(s.menu(1).contains("Acme") && s.menu(1).contains("Oldco") && !s.menu(2).contains("Oldco"))
    }

    @Test func noRowsSaysSo() {
        let s = Screen(form(Box(), [Project(name: "Acme")]))
        #expect(s.says.contains("Nothing recorded on this day."))
    }

    @Test func choosingTheShownProjectSaysNothing() {
        let (b, projects) = twoRows(); b.result = .nothing
        let s = Screen(form(b, projects))
        s.choose(1, "Acme")
        #expect(b.moves.count == 1 && b.moves[0].2 == projects[0].id && b.moves[0].1 == DateInterval(start: noon - 7200, end: noon - 3600))
        #expect(b.said.isEmpty && !s.says.contains(cantSave))
    }

    @Test func aRowThatChangedIsSaid() {
        let (b, projects) = twoRows(); b.result = .gone
        let s = Screen(form(b, projects))
        b.rows = [b.rows[1]]
        s.choose(1, "Halden")
        #expect(b.said == [stintChanged] && !s.says.contains("Acme"))
    }

    @Test func aFailedMoveSaysSoUnderItsRow() {
        let (b, projects) = twoRows(); b.result = nil
        let s = Screen(form(b, projects))
        s.choose(1, "Halden")
        #expect(b.said == [cantSave] && s.says.contains(cantSave))
        b.result = .moved
        s.choose(1, "Halden")
        #expect(!s.says.contains(cantSave))
    }

    @Test func movePartSaysWhatMoves() {
        let (b, projects) = twoRows()
        b.totals = { _, r in SessionTotals(focusedSec: Int(r.duration) * 42 / 60, offtaskSec: 0, breakSec: 0, idleSec: 0, sleepSec: 0) }
        let s = Screen(form(b, projects))
        s.choose(1, "Move part")
        #expect(s.says.contains("Move part") && s.says.contains("\(clockText(noon - 7200)) to \(clockText(noon - 3600))"))
        #expect(s.buttons.contains("Move 42m") && s.buttons.contains("Cancel"))
        #expect(s.chosen(0) == "Halden")
        #expect(s.press("Move 42m") && b.moves.count == 1 && b.moves[0].2 == projects[1].id && b.moves[0].1.duration == 3600)
        #expect(s.says.contains("Stints") && !s.buttons.contains("Move 42m"))
    }

    @Test func movePartGivesAReason() {
        let (b, projects) = twoRows()
        let s = Screen(form(b, projects))
        s.choose(1, "Move part")
        #expect(s.says.contains(notHere) && !s.buttons.contains { $0.hasPrefix("Move ") })
        #expect(s.press("Cancel") && s.says.contains("Stints") && b.moves.isEmpty)
    }
}

