import AppKit
import Foundation
import SwiftUI
import Testing
import SwiftData
import Core
import StintData
@testable import Stint

@MainActor @Suite struct AddTimeTests {
    let t0 = ISO8601DateFormatter().date(from: "2026-11-30T09:00:00Z")!
    func iv(_ a: Double, _ b: Double) -> DateInterval { DateInterval(start: t0 + a * 60, end: t0 + b * 60) }
    let acme = UUID()
    func all(_ t: [DateInterval]) -> [Taken] { t.map { Taken(projectID: acme, span: $0) } }
    func check(_ a: Double, _ b: Double, _ taken: [DateInterval] = [], now: Double = 600) -> AddTimeCheck {
        .make(from: t0 + a * 60, to: t0 + b * 60, taken: all(taken), now: t0 + now * 60) { _ in "Acme" }
    }
    var london: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!; return c }
    func earlier(_ at: Double?, _ taken: [DateInterval], start: Double = 0) -> EarlierCheck {
        .make(start: t0 + start * 60, at: at.map { t0 + $0 * 60 }, taken: all(taken), cal: london)
    }

    @Test func says() {
        #expect(check(0, 75).sec == 4500 && check(0, 75).problem == nil)
        #expect(check(60, 60).problem == "To must be after From")
        #expect(check(0, 60, now: 30).problem == "That time is still to come")
        #expect(check(0, 60, [iv(-5, 70)]).problem == "All of this time is already recorded.")
        let part = check(0, 75, [iv(30, 45)])
        #expect(part.sec == 3600 && part.problem == nil)
        #expect(part.note == "Acme was recorded \(clockText(t0 + 1800)) to \(clockText(t0 + 2700)).")
    }

    /// A stint that ends or begins where the range does doesn't touch it, even when the wire has moved its edge a little.
    @Test func neighboursAreNotMentioned() {
        #expect(check(0, 60, [iv(-30, 0), iv(60, 90)]).note == nil)
        #expect(check(0, 60, [DateInterval(start: t0 - 1800, end: t0 + 0.001)]).note == nil)
        #expect(check(0, 60, [DateInterval(start: t0 - 1800, end: t0 + 1)]).note != nil)
        #expect(check(0, 60, [iv(40, 50), iv(10, 20)]).note == "Acme was recorded \(clockText(t0 + 600)) to \(clockText(t0 + 1200)). Acme was recorded \(clockText(t0 + 2400)) to \(clockText(t0 + 3000)).")
    }

    @Test func neverInTheFuture() {
        #expect(check(0, 60, now: 60).problem == nil && check(0, 60, now: 60).sec == 3600)
        #expect(check(0, 60, now: 60 + 1.0 / 60).problem == nil)
        #expect(check(0, 60, now: 60 - 1.0 / 60).problem == "That time is still to come")
    }

    /// What the form says it adds is what the rows `addTime` saves count in the day's totals: each from whole second to whole second.
    @Test func showsWhatIsSaved() throws {
        func saved(_ a: Double, _ b: Double, _ taken: [DateInterval]) throws -> (rows: Int, sec: Int) {
            let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let r = try Ledger.addTime(c.mainContext, projectID: acme, in: iv(a, b), taken: taken, device: Ledger.mac, now: t0 + 36000)
            return (r.count, r.reduce(0) { $0 + $1.focusedSec })
        }
        func sec(_ a: Double, _ b: Double) -> DateInterval { DateInterval(start: t0 + a, end: t0 + b) }
        let cases: [(taken: [DateInterval], rows: Int, sec: Int)] = [
            ([sec(-60, 0.6)], 1, 3600), // 0.6 counts from 0
            ([sec(600.25, 900.5)], 2, 3300), // 600, and 900 to 3600
            ([sec(600.75, 900.25)], 2, 3300), // 600, and 900 to 3600, though 600.75 + 2699.75 is 3300.5
            ([sec(-60, 0.9), sec(600.9, 900.9)], 2, 3300), // 0 to 600, and 900 to 3600, though it is 600 + 2699.1
            ([sec(59.5, 900)], 1, 2700), // the piece before it is under a minute, and dropped
            ([sec(60, 900)], 2, 2760),
        ]
        for c in cases {
            let shown = check(0, 60, c.taken), s = try saved(0, 60, c.taken)
            #expect(shown.sec == c.sec && s.sec == c.sec && s.rows == c.rows && shown.free.count == c.rows)
        }
        for at in [-30.0, -20.01] {
            let taken = [sec(-3000, -1200.6), sec(0.0015, 60)]
            let e = earlier(at, taken)
            let s = try saved(e.at.timeIntervalSince(t0) / 60, 0, taken)
            #expect(e.sec == 1201 && s.sec == 1201 && s.rows == 1) // -1200.6 counts from -1201
        }
    }

    @Test func theButtonsSayWhatIsCounted() {
        let b = Box(); b.now = noon; b.taken = all([DateInterval(start: noon - 7200, end: noon - 4499.4)]) // counts from -4500
        let s = Screen(addForm(b))
        #expect(s.buttons.contains("Add 1h 15m") && s.says.contains("1h 15m"))
        b.taken = all([DateInterval(start: noon - 7200, end: noon - 1799.4)])
        let e = Screen(earlierForm(b, at: noon - 3600))
        #expect(e.buttons.contains("Add 30m") && e.says.contains("30m"))
    }

    // MARK: started earlier

    @Test func whatEndedBefore() {
        let e = earlier(-30, [iv(-90, -60), iv(-200, -100)])
        #expect(e.before?.span == iv(-90, -60) && e.earliest == t0 - 3600 && e.at == t0 - 1800 && e.sec == 1800 && !e.nothing)
        #expect(earlier(nil, []).sec == 0 && earlier(nil, []).at == t0)
        // No time before it that day: from the day's start. Yesterday's doesn't count, unless it ran past midnight.
        #expect(earlier(nil, [iv(-700, -600)]).before == nil && earlier(nil, []).earliest == t0 - 9 * 3600)
        #expect(earlier(nil, [iv(-700, -530)]).earliest == t0 - 530 * 60)
        #expect(earlier(-0.5, []).sec == 0) // under a minute adds nothing
    }

    /// The running stint, or its own added time, moved a little by the wire, is not what ended before it.
    @Test func theStintItselfIsNotBefore() {
        let me = DateInterval(start: t0 - 0.0015, end: t0 + 1800)
        let e = earlier(-30, [me, iv(-90, -60)])
        #expect(e.before?.span == iv(-90, -60) && e.sec == 1799 && !e.nothing)
        #expect(earlier(nil, [DateInterval(start: t0 - 0.003, end: t0 + 1800)]).nothing) // further off, it is another one
    }

    @Test func underAMinuteIsNothing() {
        #expect(earlier(nil, [iv(-90, -59.0 / 60)]).nothing)
        #expect(!earlier(nil, [iv(-90, -1)]).nothing)
    }

    /// Spec §6: only what is on screen is saved.
    @Test func addSavesOnlyWhatIsShown() {
        let shown = earlier(-30, [iv(-90, -60)])
        var saves = 0
        func press(_ now: [DateInterval], works: Bool = true) -> (AddPress, EarlierCheck) {
            let fresh = earlier(-30, [iv(-90, -60)] + now)
            return (.make(shown: shown.free, fresh: fresh.free) { saves += 1; return works }, fresh)
        }
        #expect(press([]).0 == .saved && saves == 1)
        #expect(press([], works: false).0 == .failed && saves == 2)
        #expect(press([iv(-60, -30)]).0 == .saved && saves == 3) // taken outside what is asked
        saves = 0
        let start = press([iv(-60, -20)]) // its start
        #expect(start.0 == .changed && start.1.at == t0 - 1200 && start.1.sec == 1200 && !start.1.nothing)
        let middle = press([iv(-20, -10)]) // only what leads into the stint is left
        #expect(middle.0 == .changed && middle.1.at == t0 - 600 && middle.1.sec == 600 && middle.1.before?.span == iv(-20, -10))
        let end = press([iv(-20, -0.5)]) // under a minute left
        #expect(end.0 == .changed && end.1.nothing && end.1.before?.span == iv(-20, -0.5))
        let every = press([iv(-40, 0)])
        #expect(every.0 == .changed && every.1.nothing && every.1.sec == 0)
        let half = press([DateInterval(start: t0 - 2000, end: t0 - 1799.5)]) // even half a second
        #expect(half.0 == .changed && half.1.at == t0 - 1799.5 && half.1.sec == 1800)
        #expect(saves == 0)
        // Pressed again, what is now shown is saved.
        #expect(AddPress.make(shown: middle.1.free, fresh: press([iv(-20, -10)]).1.free) { saves += 1; return true } == .saved && saves == 1)
        // Freed time changes nothing that was asked for.
        #expect(AddPress.make(shown: shown.free, fresh: earlier(-30, []).free) { true } == .saved)
        // Nothing left is never saved, even if nothing is what was shown.
        #expect(AddPress.make(shown: [], fresh: []) { saves += 1; return true } == .changed && saves == 1)
        // Add time, the same: a piece gone, all gone, still to come.
        let asked = check(0, 75)
        for other in [check(0, 75, [iv(30, 45)]), check(0, 75, [iv(0, 75)]), check(0, 75, now: 60)] {
            #expect(AddPress.make(shown: asked.free, fresh: other.free) { saves += 1; return true } == .changed)
        }
        #expect(saves == 1)
        // The same amount, but not the same time.
        #expect(AddPress.make(shown: check(0, 75, [iv(0, 15)]).free, fresh: check(0, 75, [iv(30, 45)]).free) { true } == .changed)
    }

    /// The start can move while the sheet is open: the stint is cut at midnight, or time added elsewhere leads into it.
    @Test func theChosenStartFollows() {
        let cut = earlier(-30, [iv(-90, -60)], start: 15 * 60) // midnight
        #expect(cut.nothing && cut.at == t0 + 15 * 3600 && cut.sec == 0)
        let moved = earlier(-30, [iv(-90, -60)], start: -40)
        #expect(moved.at == t0 - 2400 && moved.sec == 0)
    }

    // MARK: days

    @Test func todayAndTheSixDaysBefore() {
        let d = AddTimeForm.days(now: t0, cal: london)
        #expect(d.count == 7 && d.first == t0 - 9 * 3600 && d.last == t0 - 9 * 3600 - 6 * 86400)
        #expect(AddTimeForm.day(d[3], in: d) == d[3])
        // Past midnight, the day that fell off the list gives way to today. The others stay.
        let next = AddTimeForm.days(now: t0 + 15 * 3600, cal: london)
        #expect(next.first == t0 + 15 * 3600 && next.last == d[5])
        #expect(AddTimeForm.day(d[6], in: next) == next[0] && AddTimeForm.day(d[0], in: next) == d[0])
    }

    @Test func clockChanges() {
        func at(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
        let spring = AddTimeForm.days(now: at("2026-03-31T10:00:00Z"), cal: london), autumn = AddTimeForm.days(now: at("2026-10-27T10:00:00Z"), cal: london)
        #expect(spring[1] == at("2026-03-29T23:00:00Z") && spring[2] == at("2026-03-29T00:00:00Z"))
        #expect(autumn[1] == at("2026-10-26T00:00:00Z") && autumn[2] == at("2026-10-24T23:00:00Z"))
        #expect(AddTimeForm.span(of: spring[2], cal: london).duration == 23 * 3600 && AddTimeForm.span(of: autumn[2], cal: london).duration == 25 * 3600)
        // Where the clocks change at midnight, that day begins at 01:00, and the days before it at 00:00.
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/Santiago")!
        let d = AddTimeForm.days(now: at("2026-09-06T15:00:00Z"), cal: cal)
        #expect(d == d.map { cal.startOfDay(for: $0) } && cal.component(.hour, from: d[0]) == 1 && cal.component(.hour, from: d[1]) == 0)
        #expect(AddTimeForm.span(of: d[0], cal: cal).end == at("2026-09-07T03:00:00Z"))
        // The minute is cut off in the hour it was picked in, both times 01:30 comes round.
        for s in ["2026-10-25T00:30:00Z", "2026-10-25T01:30:00Z"] { #expect(AddTimeForm.picked(at(s) + 42, in: at(s) - 9999...at(s) + 9999) == at(s)) }
    }

    /// A picker shows minutes, and so must what it gives. Otherwise this very minute can be "still to come".
    @Test func pickedTimesAreWholeMinutesInsideTheRange() {
        let r = t0...(t0 + 3600.5)
        #expect(AddTimeForm.picked(t0 + 125.7, in: r) == t0 + 120)
        #expect(AddTimeForm.picked(t0 - 60, in: r) == t0 && AddTimeForm.picked(t0 + 9999, in: r) == t0 + 3600.5)
    }

    // MARK: on screen

    /// A view in a window that is never shown, read and pressed through accessibility as VoiceOver does.
    @MainActor final class Screen {
        let window: NSWindow
        init(_ v: some View) {
            // SwiftUI only builds what VoiceOver reads when something asks for it. In this process only.
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
            window = NSWindow(contentRect: .init(x: 0, y: 0, width: 380, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: v.frame(width: 380))
            settle()
        }
        func settle() { for _ in 0..<5 { window.contentView?.layoutSubtreeIfNeeded(); RunLoop.main.run(until: .now + 0.02) } }
        private func ask(_ o: NSObject, _ k: String) -> Any? { o.responds(to: NSSelectorFromString(k)) ? o.value(forKey: k) : nil }
        private var elements: [NSObject] {
            func walk(_ o: NSObject) -> [NSObject] { [o] + ((ask(o, "accessibilityChildren") as? [NSObject]) ?? []).flatMap(walk) }
            return walk(window.contentView!)
        }
        private func words(_ o: NSObject) -> [String] {
            ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { ask(o, $0) as? String }.filter { !$0.isEmpty }
        }
        private var pressable: [NSObject] { elements.filter { (ask($0, "accessibilityRole") as? String) == "AXButton" } }
        var says: [String] { elements.flatMap(words) }
        var buttons: [String] { pressable.flatMap(words) }
        func press(_ s: String) -> Bool {
            let sel = NSSelectorFromString("accessibilityPerformPress")
            guard let e = pressable.first(where: { words($0).contains(s) }), let m = e.method(for: sel), e.responds(to: sel) else { return false }
            _ = unsafeBitCast(m, to: (@convention(c) (NSObject, Selector) -> Bool).self)(e, sel)
            settle()
            return true
        }
    }
    final class Box { var taken: [Taken] = [], works = true, saved: [DateInterval] = [], removed: [UUID] = [], closed = 0, now = Date.now }
    let sorry = "Couldn’t save. Try again."

    /// 12:00 today, so nothing here depends on when it runs.
    var noon: Date { Calendar.current.startOfDay(for: .now) + 43200 }
    func noons(_ a: Double, _ b: Double) -> DateInterval { DateInterval(start: noon + a * 60, end: noon + b * 60) }

    func addForm(_ b: Box, added: @escaping () -> [SessionRecord] = { [] }, projects: [Project] = [], tracked: UUID? = nil) -> AddTimeForm {
        AddTimeForm(projects: projects.isEmpty ? [Project(name: "Acme")] : projects, trackedID: tracked, taken: { b.taken }, added: added, name: { _ in "Acme" },
                    add: { _, s in b.saved.append(s); return b.works }, remove: { b.removed.append($0.id); return b.works }, close: { b.closed += 1 }, now: { b.now })
    }

    @Test func addTimeIsPrefilledAndSavedOnce() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(addForm(b))
        #expect(s.says.contains("Add time") && s.says.contains("1h 15m"))
        #expect(s.buttons.contains("Add 1h 15m") && s.buttons.contains("Cancel"))
        #expect(Set(["Project", "Day", "From", "To"]).isSubset(of: s.says))
        #expect(s.press("Add 1h 15m"))
        #expect(b.saved == [noons(-75, 0)] && b.closed == 1)
    }

    @Test func aFailedSaveKeepsTheFormOpen() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)]); b.works = false
        let s = Screen(addForm(b))
        #expect(s.press("Add 1h 15m"))
        #expect(b.closed == 0 && s.says.contains(sorry))
        b.works = true
        #expect(s.press("Add 1h 15m") && b.closed == 1 && b.saved.count == 2)
    }

    /// The apology for one press doesn't stay for the next.
    @Test func theApologyGoes() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)]); b.works = false
        let s = Screen(addForm(b))
        #expect(s.press("Add 1h 15m") && s.says.contains(sorry))
        b.taken += all([noons(-40, -25)])
        #expect(s.press("Add 1h 15m") && s.buttons.contains("Add 1h 00m") && !s.says.contains(sorry))
    }

    /// A hidden picker label still reads out: once for the row, once for the picker.
    @Test func hiddenLabelsReadOut() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
        let add = Screen(addForm(b)).says
        for l in ["Project", "Day", "From", "To"] { #expect(add.filter { $0 == l }.count == 2, "\(l)") }
        #expect(Screen(earlierForm(b, at: noon - 1800)).says.filter { $0 == "Started" }.count == 2)
    }

    @Test func changedTimeIsShownBeforeItIsSaved() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(addForm(b))
        b.taken += all([noons(-40, -25)]) // synced in, and nothing has drawn it yet
        #expect(s.press("Add 1h 15m"))
        #expect(b.saved.isEmpty && b.closed == 0 && s.buttons.contains("Add 1h 00m"))
        #expect(s.says.contains("Acme was recorded \(clockText(noon - 2400)) to \(clockText(noon - 1500))."))
        #expect(s.press("Add 1h 00m") && b.saved == [noons(-75, 0)] && b.closed == 1)
    }

    @Test func allOfItTakenLeavesNoAdd() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(addForm(b))
        b.taken += all([noons(-80, 0)])
        #expect(s.press("Add 1h 15m"))
        #expect(b.saved.isEmpty && s.says.contains("All of this time is already recorded.") && !s.buttons.contains { $0.hasPrefix("Add ") })
    }

    @Test func aDayWithoutStintsStartsEmpty() {
        let b = Box(); b.now = noon
        let s = Screen(addForm(b))
        #expect(s.buttons.contains("Choose From") && s.buttons.contains("Choose To") && !s.buttons.contains { $0.hasPrefix("Add ") })
        #expect(s.press("Choose From") && !s.buttons.contains("Choose From") && s.buttons.contains("Choose To"))
        #expect(s.press("Choose To") && s.says.contains("To must be after From"))
    }

    /// Open over midnight: the range stays on its own day, now Yesterday.
    @Test func pastMidnightTheRangeStaysOnItsDay() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(addForm(b))
        b.now = noon + 13 * 3600
        #expect(s.press("Add 1h 15m") && b.saved == [noons(-75, 0)] && b.closed == 1)
        #expect(s.says.contains("Yesterday") && !s.says.contains("Today"))
    }

    /// The same when it is drawn again before anyone presses Add.
    @Test func aDayThatFellOffIsLeft() throws {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(addForm(b)), keep = try store()
        b.now = noon + 7 * 86400
        keep.mainContext.insert(Project(name: "Halden")); try keep.mainContext.save(); s.settle()
        #expect(s.says.contains("Today") && s.buttons.contains("Choose From") && !s.buttons.contains { $0.hasPrefix("Add ") })
    }

    /// Seven days later the day has fallen off the list: nothing is saved, and the form goes to today.
    @Test func aDayThatFellOffIsNotSaved() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(addForm(b))
        b.now = noon + 7 * 86400
        #expect(s.press("Add 1h 15m") && b.saved.isEmpty && b.closed == 0)
        #expect(s.buttons.contains("Choose From")) // today, without stints
    }

    /// Switching projects elsewhere doesn't change the project chosen here.
    @Test func startsOnTheTrackedProjectAndStaysThere() {
        let a = Project(name: "Acme"), h = Project(name: "Halden"), b = Box()
        b.now = noon; b.taken = all([noons(-120, -75)])
        var got: UUID?
        @MainActor final class M: ObservableObject { @Published var tracked: UUID?; init(_ t: UUID?) { tracked = t } }
        struct Host: View { @ObservedObject var m: M; let form: (UUID?) -> AddTimeForm; var body: some View { form(m.tracked) } }
        let m = M(h.id)
        let s = Screen(Host(m: m) { t in
            AddTimeForm(projects: [a, h], trackedID: t, taken: { b.taken }, added: { [] }, name: { _ in "" }, add: { p, _ in got = p; return true },
                        remove: { _ in true }, close: {}, now: { b.now })
        })
        m.tracked = a.id; s.settle()
        #expect(s.press("Add 1h 15m") && got == h.id)
        let first = Screen(AddTimeForm(projects: [a, h], trackedID: nil, taken: { b.taken }, added: { [] }, name: { _ in "" }, add: { p, _ in got = p; return true },
                                       remove: { _ in true }, close: {}, now: { b.now }))
        #expect(first.press("Add 1h 15m") && got == a.id)
    }

    func store() throws -> ModelContainer {
        try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @Test func addedRowsAreToldApartAndRemoved() throws {
        let keep = try store(), c = keep.mainContext, b = Box()
        b.now = noon
        for (x, y) in [(-100.0, -90.0), (-60, -45), (-60 - 1440, -45 - 1440)] { // the last one is yesterday's
            try Ledger.addTime(c, projectID: acme, in: noons(x, y), taken: [], device: Ledger.mac, now: noon)
        }
        let s = Screen(addForm(b, added: { Ledger.addedRows(c) }))
        func line(_ x: Double, _ y: Double) -> String { "Remove Acme, \(clockText(noon + x * 60)) to \(clockText(noon + y * 60))" }
        #expect(s.says.contains("Added") && s.buttons.filter { $0.hasPrefix("Remove") } == [line(-100, -90), line(-60, -45)])
        b.works = false
        #expect(s.press(line(-60, -45)) && s.says.contains(sorry) && b.removed.count == 1)
        b.works = true
        #expect(s.press(line(-60, -45)) && !s.says.contains(sorry) && b.removed.count == 2)
        #expect(b.removed.first == Ledger.addedRows(c).first { $0.startedAt == noon - 3600 }?.id && b.closed == 0)
    }

    /// Another context changes the row the list is showing, or it goes altogether.
    @Test func rowsChangedUnderneath() throws {
        let keep = try store(), c = keep.mainContext, b = Box()
        b.now = noon
        for (x, y) in [(-100.0, -90.0), (-60, -45)] { try Ledger.addTime(c, projectID: acme, in: noons(x, y), taken: [], device: Ledger.mac, now: noon) }
        let rows = Ledger.addedRows(c).sorted { $0.startedAt < $1.startedAt }, ids = rows.map(\.id)
        let s = Screen(addForm(b, added: { Ledger.addedRows(c) }))
        func removes() -> [String] { s.buttons.filter { $0.hasPrefix("Remove") } }
        let shown = removes()
        #expect(shown.count == 2)
        try Ledger.whole(c) { try Ledger.removeAdded($0, $0.model(for: rows[0].persistentModelID) as! SessionRecord, device: Ledger.mac, now: noon) }
        s.settle()
        #expect(removes() == [shown[1]]) // removed elsewhere
        #expect(Ledger.addedRows(c).map(\.id) == [ids[1]])
        c.delete(rows[1]); try c.save(); s.settle()
        // If the list still shows it, pressing finds nothing to remove and draws it afresh.
        if removes() == [shown[1]] { #expect(s.press(shown[1])) }
        #expect(b.removed.isEmpty && removes().isEmpty && !s.says.contains("Added") && ids.count == 2)
    }

    // MARK: started earlier on screen

    func earlierForm(_ b: Box, at: Date?) -> StartedEarlierForm {
        StartedEarlierForm(projectID: acme, start: noon, taken: { b.taken }, name: { _ in "Acme" }, add: { _, s in b.saved.append(s); return b.works },
                           close: { b.closed += 1 }, at: at)
    }

    @Test func startedEarlierSaysWhatItAdds() {
        let b = Box(); b.taken = all([noons(-90, -60)])
        let none = Screen(earlierForm(b, at: nil))
        #expect(none.says.contains("Started") && none.says.contains("\(clockText(noon - 3600)), when Acme ended") && none.says.contains("0m"))
        #expect(none.buttons == ["Cancel"])
        let s = Screen(earlierForm(b, at: noon - 1800))
        #expect(s.says.contains("Started earlier") && s.says.contains("30m"))
        #expect(s.press("Add 30m") && b.saved == [noons(-30, 0)] && b.closed == 1)
        b.taken = all([noons(-90, -0.5)])
        let nothing = Screen(earlierForm(b, at: nil))
        #expect(nothing.says.contains("Nothing to add: Acme ended at \(clockText(noon - 30)).") && nothing.buttons == ["Cancel"])
    }

    @Test func startedEarlierShowsTheNewAmountFirst() {
        let b = Box(); b.taken = all([noons(-90, -60)]); b.works = false
        let s = Screen(earlierForm(b, at: noon - 1800))
        #expect(s.press("Add 30m") && s.says.contains(sorry) && b.saved.count == 1 && b.closed == 0)
        b.works = true; b.saved = []
        b.taken += all([noons(-20, -10)])
        #expect(s.press("Add 30m") && b.saved.isEmpty && b.closed == 0 && s.buttons.contains("Add 10m") && !s.says.contains(sorry))
        #expect(s.press("Add 10m") && b.saved == [noons(-10, 0)] && b.closed == 1)
    }

    /// A save elsewhere (a pull, the other form) draws both forms again without a press.
    @Test func aSaveDrawsBothFormsAgain() throws {
        let keep = try store(), c = keep.mainContext, b = Box(), e = Box()
        b.now = noon; b.taken = all([noons(-120, -75)]); e.taken = all([noons(-90, -60)])
        let add = Screen(addForm(b)), early = Screen(earlierForm(e, at: noon - 1800))
        b.taken += all([noons(-40, -25)]); e.taken += all([noons(-20, -10)])
        c.insert(Project(name: "Halden")); try c.save(); add.settle(); early.settle()
        #expect(add.buttons.contains("Add 1h 00m") && early.buttons.contains("Add 10m") && b.saved.isEmpty && e.saved.isEmpty)
    }

    /// A row removed elsewhere while its Remove is still on screen: pressing it removes nothing and draws the list afresh.
    @Test func pressingARowThatHasGone() throws {
        let keep = try store(), c = keep.mainContext, b = Box()
        b.now = noon
        try Ledger.addTime(c, projectID: acme, in: noons(-60, -45), taken: [], device: Ledger.mac, now: noon)
        var gone = false
        let s = Screen(addForm(b, added: { gone ? [] : Ledger.addedRows(c) }))
        let line = try #require(s.buttons.first { $0.hasPrefix("Remove") })
        gone = true
        #expect(s.press(line) && b.removed.isEmpty && !s.says.contains(sorry) && !s.buttons.contains(line))
    }

    /// The stint's own start moved a little by the wire, so the chosen start stays: pressing must still draw what there is now.
    @Test func startedEarlierIsDrawnAgainWhenTheChoiceStays() {
        let b = Box(); b.taken = all([noons(-90, -60)])
        let s = Screen(earlierForm(b, at: noon - 1800))
        b.taken += all([DateInterval(start: noon - 0.0015, end: noon + 1800)])
        #expect(s.press("Add 30m") && b.saved.isEmpty && s.buttons.contains("Add 29m"))
        #expect(s.press("Add 29m") && b.saved == [noons(-30, 0)] && b.closed == 1)
    }

    @Test func startedEarlierLosesEverything() {
        let b = Box(); b.taken = all([noons(-90, -60)])
        let s = Screen(earlierForm(b, at: noon - 1800))
        b.taken += all([noons(-60, 0)])
        #expect(s.press("Add 30m") && b.saved.isEmpty && s.says.contains("Nothing to add: Acme ended at \(clockText(noon)).") && s.buttons == ["Cancel"])
    }
}
