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
        return (Credit.parts(r, moves: moves, group: { _ in nil })[0], r)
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
        // On the Mac, nil means the row has gone: never a word about the iPhone (review M4).
        #expect(check(noon + 600, noon + 1200, known: false).problem == stintChanged)
        // Picked minutes under a minute from the row's edges are its edges (R14 4.26).
        let whole = check(noon, noon + 72 * 60)
        #expect(whole.range == DateInterval(start: a, end: b) && whole.sec == 3600 && whole.problem == nil)
        // A minute in the middle stays; the figure is focused time only.
        let mid = check(noon + 600, noon + 3000)
        #expect(mid.range == DateInterval(start: noon + 600, end: noon + 3000) && mid.sec == 2400 - 720)
        // Outside the row is the row.
        #expect(check(noon - 3600, noon + 600).range?.start == a)
    }

    /// From snaps only to the start and To only to the end (review M3): a one-minute part by the start is still a range.
    @Test func snapNeverPutsToBeforeFrom() {
        let a = noon + 37, (r, rec) = row(a, a + 3600, p)
        let c = MoveCheck.make(row: r, from: noon, to: noon + 60) { Credit.totals(rec, from: $0.start, to: $0.end) }
        #expect(c.problem == nil && c.range == DateInterval(start: a, end: noon + 60) && c.sec == 23)
        let e = MoveCheck.make(row: r, from: noon + 3540, to: noon + 3600) { Credit.totals(rec, from: $0.start, to: $0.end) }
        #expect(e.problem == nil && e.range == DateInterval(start: noon + 3540, end: a + 3600))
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
        #expect(s.says.contains("Group for \(clockText(noon - 7200)) stint") && s.says.contains("Group for \(clockText(noon - 3000)) stint"))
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
        #expect(s.chosen(0) == "Halden" && !s.menu(0).contains("Acme") && b.said == ["Move part"])
        #expect(s.press("Move 42m") && b.moves.count == 1 && b.moves[0].2 == projects[1].id && b.moves[0].1.duration == 3600)
        #expect(s.says.contains("Stints") && !s.buttons.contains("Move 42m"))
    }

    @Test func movePartGivesAReason() {
        let (b, projects) = twoRows()
        let s = Screen(form(b, projects))
        s.choose(1, "Move part")
        #expect(s.says.contains(stintChanged) && !s.says.contains(notHere) && !s.buttons.contains { $0.hasPrefix("Move ") })
        #expect(s.press("Cancel") && s.says.contains("Stints") && b.moves.isEmpty)
    }

    // MARK: Move part on screen (review I1, M2, M6)

    /// Sets a time picker as a person does: only the hour and minute change, on the date it shows, and the picker keeps to its limits.
    func type(_ s: Screen, _ i: Int, _ h: Int, _ m: Int) {
        let t = s.times[i], cal = Calendar.current
        var d = cal.date(bySettingHour: h, minute: m, second: 0, of: t.dateValue)!
        if let lo = t.minDate { d = max(d, lo) }
        if let hi = t.maxDate { d = min(d, hi) }
        t.dateValue = d; t.sendAction(t.action, to: t.target); s.settle()
    }

    func moving(_ b: Box, _ r: (Part, Recorded)) {
        b.rows = [r.0]; b.totals = { _, x in Credit.totals(r.1, from: x.start, to: x.end) }
    }

    @Test func movePartsPickersMoveWhatTheyShow() {
        let acme = Project(name: "Acme"), halden = Project(name: "Halden"), b = Box()
        moving(b, row(noon - 7200, noon - 3600, acme.id))
        let s = Screen(form(b, [acme, halden]))
        s.choose(1, "Move part")
        let h = { Calendar.current.component(.hour, from: noon - 7200) }()
        type(s, 0, h, 15); type(s, 1, h, 45)
        #expect(s.buttons.contains("Move 30m"))
        #expect(s.press("Move 30m") && b.moves.first?.1 == DateInterval(start: noon - 7200 + 900, end: noon - 7200 + 2700) && b.moves.first?.2 == halden.id)
    }

    /// A stint cut at midnight ends at the next day's 00:00: To can still be moved back into its own day.
    @Test func toLeavesMidnight() {
        let acme = Project(name: "Acme"), halden = Project(name: "Halden"), b = Box()
        let midnight = Calendar.current.startOfDay(for: noon)
        moving(b, row(midnight - 6600, midnight, acme.id)) // 22:10 to 00:00
        let s = Screen(form(b, [acme, halden]))
        s.choose(1, "Move part")
        #expect(s.buttons.contains("Move 1h 50m"))
        type(s, 1, 23, 30)
        #expect(s.buttons.contains("Move 1h 20m"))
        type(s, 1, 0, 0)
        #expect(s.buttons.contains("Move 1h 50m"))
    }

    /// The shown project isn't offered; the first active one is chosen, not an archived recorded one (review M2).
    @Test func movePartOffersOtherProjects() {
        let acme = Project(name: "Acme"), bygone = Project(name: "Bygone"), halden = Project(name: "Halden"), b = Box()
        bygone.archivedAt = noon
        moving(b, row(noon - 7200, noon - 3600, acme.id, recorded: bygone.id))
        let s = Screen(form(b, [acme, bygone, halden]))
        s.choose(1, "Move part")
        #expect(s.menu(0) == ["Bygone", "Halden"] && s.chosen(0) == "Halden")
    }

    @Test func movePartFailsOrFindsItChanged() {
        let (b, projects) = twoRows(); b.result = nil
        b.totals = { _, r in SessionTotals(focusedSec: Int(r.duration), offtaskSec: 0, breakSec: 0, idleSec: 0, sleepSec: 0) }
        let s = Screen(form(b, projects))
        s.choose(1, "Move part")
        #expect(s.press("Move 1h 00m") && s.says.contains(cantSave) && s.says.contains("Move part") && b.said.last == cantSave)
        b.result = .gone
        #expect(s.press("Move 1h 00m") && !s.says.contains(cantSave) && s.says.contains("Stints") && b.said.last == stintChanged)
    }

    @Test func anotherDayClearsTheApology() {
        let (b, projects) = twoRows(); b.result = nil
        let s = Screen(form(b, projects))
        s.choose(1, "Halden")
        #expect(s.says.contains(cantSave))
        s.choose(0, "Yesterday")
        #expect(!s.says.contains(cantSave))
    }

    // MARK: in the Day list (T8)

    /// The day line opens Stints, on the panel and in the window, in place of the tasks; the line itself stays.
    @Test(arguments: [true, false]) func stintsOpensFromTheDayList(inPanel: Bool) throws {
        let t = AddTimeTests(), (app, _, _, keep) = try t.appState(), s = inPanel ? t.panel(app, keep) : t.window(app, keep)
        let b = s.buttons
        #expect(b.filter { $0 == "Stints" }.count == 1 && b.firstIndex(of: "Stints")! < b.firstIndex(of: "Add time")!)
        #expect(s.press("Stints") && s.says.contains("Nothing recorded on this day.") && s.buttons.contains("Close"))
        #expect(!s.buttons.contains("Add time") && s.buttons.contains("Stints"))
        #expect(s.press("Close") && s.buttons.contains("Stints") && !s.says.contains("Nothing recorded on this day."))
    }

    @Test func noProjectsNoStints() throws {
        let keep = try AddTimeTests().store(), app = AppState(context: keep.mainContext), s = AddTimeTests().panel(app, keep)
        #expect(s.enabled("Stints") == false)
    }

    /// R12: an added row moved half to another project names both, in order, each once.
    @Test func addedRowsNameTheirCreditedProjects() throws {
        _ = afternoon
        let t = AddTimeTests(), keep = try t.store(), c = keep.mainContext, stint = Project(name: "Stint"), free = Project(name: "Freelance")
        c.insert(stint); c.insert(free); try c.save()
        let app = AppState(context: c), day = Calendar.current.startOfDay(for: .now), a = day + 8 * 3600 + 40 * 60, z = day + 9 * 3600 + 52 * 60
        #expect(app.addTime(stint.id, DateInterval(start: a, end: z)))
        let row = try #require(app.stintRows(day: day).first)
        #expect(app.moveTime(row, DateInterval(start: a + 1800, end: a + 3600), to: free.id) == .moved) // Stint, Freelance, Stint
        let s = t.panel(app, keep)
        #expect(s.press("Add time"))
        #expect(s.buttons.contains("Remove Stint and Freelance, \(clockText(a)) to \(clockText(z))"))
    }
}
