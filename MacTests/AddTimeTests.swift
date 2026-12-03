import AppKit
import Foundation
import SwiftUI
import Testing
import SwiftData
import Core
import StintData
@testable import Stint

/// It is between 14:00 and 15:00 in the tests' own time zone, whenever they run: hours of today are always behind.
let afternoon: Void = {
    let h = 14 - Int(Date.now.timeIntervalSince1970) % 86400 / 3600
    setenv("TZ", "Etc/GMT\(h > 0 ? "-" : "+")\(abs(h))", 1); tzset(); NSTimeZone.resetSystemTimeZone()
}()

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
        #expect(part.note == "Acme was recorded \(clockText(t0 + 1800)) to \(clockText(t0 + 2700)). Adds 1h 00m.")
        #expect(check(0, 75, [iv(30, 75)]).note?.hasSuffix(" Adds 30m.") == true && check(0, 90, [iv(80, 90)]).note?.hasSuffix(" Adds 1h 20m.") == true)
        #expect(check(0, 60, [iv(59.5, 70)]).note?.hasSuffix(" Adds 59m.") == true && check(0, 75).note == nil)
        #expect(check(0, 61, [iv(60.5, 70)]).note?.hasSuffix(" Adds 1h 00m.") == true) // an hour and half a minute is an hour, as on the button
    }

    /// A Mac stint that isn't responding, begun at 30 and last seen at 40 (spec §2): nothing is added past 40, even where earlier
    /// parts are free. Before it began adds as usual; between its start and last seen is recorded, as usual.
    @Test func aQuietMacSaysStopItFirst() {
        let quiet = Taken(projectID: acme, span: iv(30, 600), seen: t0 + 40 * 60), stop = "Acme is still running on your Mac. Stop it first."
        func check(_ a: Double, _ b: Double) -> AddTimeCheck { .make(from: t0 + a * 60, to: t0 + b * 60, taken: [quiet], now: t0 + 600 * 60) { _ in "Acme" } }
        #expect(check(0, 30).problem == nil && check(0, 30).sec == 1800)
        #expect(check(30, 40).problem == "All of this time is already recorded.")
        for (a, b) in [(0.0, 41.0), (0, 60), (35, 45), (100, 120)] { #expect(check(a, b).problem == stop && check(a, b).free.isEmpty, "\(a) \(b)") }
        #expect(check(0, 60).note == nil)
        #expect(AddTimeCheck.make(from: t0, to: t0 + 3600, taken: [quiet], now: t0 + 1800) { _ in "Acme" }.problem == "That time is still to come")
    }

    /// No piece lasts a minute, but not all of the time is recorded.
    @Test func gapsUnderAMinuteAreNotCalledRecorded() {
        let short = "No free time here lasts a minute."
        #expect(check(0, 60, [iv(-5, 59.5)]).problem == short && check(0, 60, [iv(0.5, 60)]).problem == short)
        #expect(check(0, 60, [iv(-5, 30), iv(30.9, 59.1)]).problem == short) // 1m 48s free, in two pieces
        #expect(check(0, 60, [iv(-5, 50), iv(10, 20), iv(50.5, 70)]).problem == short) // one inside another
        #expect(check(0, 0.5).problem == short) // nothing recorded in it at all
        // Not free at all: whole, in pieces that touch or overlap, or apart by no more than the wire moves an edge.
        for t in [[iv(0, 60)], [iv(0, 60), iv(90, 100)], [iv(-50, -40), iv(0, 60)], [iv(30, 60), iv(0, 30)], [iv(-5, 40), iv(20, 70)], [iv(-5, 50), iv(10, 20), iv(50, 70)],
                  [DateInterval(start: t0 - 60, end: t0 + 1799.999), DateInterval(start: t0 + 1800, end: t0 + 3600.5)],
                  [DateInterval(start: t0 + 0.001, end: t0 + 3599.999)]] {
            #expect(check(0, 60, t).problem == "All of this time is already recorded.")
        }
        #expect(check(0, 60, [DateInterval(start: t0 - 60, end: t0 + 1799.997), DateInterval(start: t0 + 1800, end: t0 + 3600)]).problem == short)
    }

    /// A stint that ends or begins where the range does doesn't touch it, even when the wire has moved its edge a little.
    @Test func neighboursAreNotMentioned() {
        #expect(check(0, 60, [iv(-30, 0), iv(60, 90)]).note == nil)
        #expect(check(0, 60, [DateInterval(start: t0 - 1800, end: t0 + 0.001)]).note == nil)
        #expect(check(0, 60, [DateInterval(start: t0 - 1800, end: t0 + 1)]).note != nil)
        #expect(check(0, 60, [iv(40, 50), iv(10, 20)]).note == "Acme was recorded \(clockText(t0 + 600)) to \(clockText(t0 + 1200)). Acme was recorded \(clockText(t0 + 2400)) to \(clockText(t0 + 3000)). Adds 40m.")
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

    /// An edge the wire has moved by under a millisecond doesn't stop a save, unless it changes the amount on screen.
    @Test func anEdgeMovedByTheWireStillSaves() {
        func p(_ a: Double, _ b: Double) -> DateInterval { DateInterval(start: t0 + a, end: t0 + b) }
        func press(_ shown: [DateInterval], _ fresh: [DateInterval]) -> AddPress { .make(shown: shown, fresh: fresh) { true } }
        #expect(press([p(0, 1830)], [p(0.0008, 1830)]) == .saved && press([p(0.0008, 1830)], [p(0, 1830)]) == .saved)
        #expect(press([p(0, 1830)], [p(0, 1829.9992)]) == .saved) // a second fewer counted, 30m all the same
        #expect(press([p(0, 1800)], [p(0, 1799.9992)]) == .changed) // 30m on screen, 29m now
        #expect(press([p(0, 1799.9992)], [p(0, 1800)]) == .changed)
        #expect(press([p(0, 1830)], [p(0.003, 1830)]) == .changed && press([p(0, 1830)], [p(0, 1829.997)]) == .changed)
        #expect(press([p(0.003, 1830)], [p(0, 1830)]) == .changed && press([p(0, 1830)], [p(0, 1830.003)]) == .changed)
        #expect(press([p(0, 600), p(900, 1500)], [p(0, 600), p(900.0008, 1500)]) == .saved)
        #expect(press([p(0, 600), p(900, 1500)], [p(0, 600)]) == .changed && press([p(0, 600)], [p(0, 600), p(900, 901)]) == .changed)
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

    /// To can reach the midnight that ends the day (final review M1): its 00:00 means that midnight.
    @Test func toReachesMidnight() {
        let span = AddTimeForm.span(of: t0 - 9 * 3600, cal: london) // Monday, 00:00 to 00:00 in London (GMT in winter)
        func to(_ d: Date) -> Date { AddTimeForm.pickedTo(d, in: span) }
        #expect(to(span.end - 60 + 30) == span.end - 60) // 23:59
        #expect(to(span.start + 59) == span.end && to(span.end) == span.end && to(span.end + 9999) == span.end) // 00:00
        #expect(to(span.start + 1800) == span.start + 1800) // 00:30 is early that day
        #expect(AddTimeCheck.make(from: span.end - 3600, to: span.end, taken: [], now: span.end + 60) { _ in "" }.sec == 3600)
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
        init(_ v: some View, width: CGFloat = 380) {
            // SwiftUI only builds what VoiceOver reads when something asks for it. In this process only.
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
            window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: v.frame(width: width))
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
        private var views: [NSView] {
            func walk(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(walk) }
            return walk(window.contentView!)
        }
        var times: [NSDatePicker] { views.compactMap { $0 as? NSDatePicker } }
        private var menus: [NSPopUpButton] { views.compactMap { $0 as? NSPopUpButton } }
        func menu(_ i: Int) -> [String] { menus[i].itemTitles }
        /// Picks a time as a person does, or one the picker's own limits wouldn't let through.
        func pick(_ i: Int, _ d: Date) {
            guard times.indices.contains(i) else { Issue.record("no time picker \(i)"); return }
            let t = times[i]
            t.minDate = nil; t.maxDate = nil; t.dateValue = d
            t.sendAction(t.action, to: t.target); settle()
        }
        func choose(_ i: Int, _ title: String) {
            guard menus.indices.contains(i), let item = menus[i].item(withTitle: title), let a = item.action else { Issue.record("no \(title)"); return }
            menus[i].select(item); NSApp.sendAction(a, to: item.target, from: item); settle()
        }
        func chosen(_ i: Int) -> String? { menus.indices.contains(i) ? menus[i].titleOfSelectedItem : nil }
        func enabled(_ s: String) -> Bool? {
            pressable.first { words($0).contains(s) }.map { (($0.value(forKey: "accessibilityEnabled") as? Bool) ?? true) }
        }
        /// Puts the keyboard in a time field, or nowhere in particular.
        /// Closes its window and opens it again. SwiftUI keeps a closed panel's or window's state, and tells it by appearing.
        func close() { shut = window.contentView; window.contentView = NSView(); settle() }
        func open() { window.contentView = shut; settle() }
        private var shut: NSView?
        func height(_ s: String) -> CGFloat? { pressable.first { words($0).contains(s) }.map { ($0.value(forKey: "accessibilityFrame") as! NSRect).height } }
        /// Text fields, also ones that can't be reached.
        private var texts: [NSTextField] { views.compactMap { $0 as? NSTextField }.filter { $0.isEditable && !($0 is NSDatePicker) } }
        func type(_ s: String, in placeholderOrText: String) {
            guard let f = texts.first(where: { $0.stringValue == placeholderOrText || $0.placeholderAttributedString?.string == placeholderOrText || $0.placeholderString == placeholderOrText })
            else { Issue.record("no field \(placeholderOrText)"); return }
            window.makeFirstResponder(f); settle()
            for c in s { key(String(c), 0) }
        }
        var written: [String] { texts.map(\.stringValue) }
        /// Picks `item` from what a right click on `text` brings up.
        func rightClick(_ text: String, _ item: String) {
            guard let e = elements.first(where: { words($0).contains { $0 == text } && ask($0, "accessibilityRole") as? String == "AXStaticText" }),
                  let f = e.value(forKey: "accessibilityFrame") as? NSRect, let host = window.contentView else { Issue.record("no \(text)"); return }
            let click = NSEvent.mouseEvent(with: .rightMouseDown, location: window.convertPoint(fromScreen: NSPoint(x: f.midX, y: f.midY)), modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            guard let i = host.menu(for: click)?.items.first(where: { $0.title == item }), let a = i.action else { Issue.record("no menu item \(item)"); return }
            NSApp.sendAction(a, to: i.target, from: i); settle()
        }
        func focus(_ i: Int?) {
            guard i.map(times.indices.contains) ?? true else { Issue.record("no time picker \(i!)"); return }
            window.makeFirstResponder(i.map { times[$0] }); settle()
        }
        func key(_ s: String, _ code: UInt16, draws: Bool = true) {
            window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code)!)
            if draws { settle() }
        }
        func press(_ s: String) -> Bool {
            let sel = NSSelectorFromString("accessibilityPerformPress")
            guard let e = pressable.first(where: { words($0).contains(s) }), let m = e.method(for: sel), e.responds(to: sel) else { return false }
            _ = unsafeBitCast(m, to: (@convention(c) (NSObject, Selector) -> Bool).self)(e, sel)
            settle()
            return true
        }
    }
    final class Box { var taken: [Taken] = [], works = true, saved: [DateInterval] = [], removed: [UUID] = [], closed = 0, now = Date.now, said: [String] = [] }
    let sorry = "Couldn’t save. Try again."

    /// 12:00 today, so nothing here depends on when it runs.
    var noon: Date { Calendar.current.startOfDay(for: .now) + 43200 }
    func noons(_ a: Double, _ b: Double) -> DateInterval { DateInterval(start: noon + a * 60, end: noon + b * 60) }

    func addForm(_ b: Box, added: @escaping () -> [SessionRecord] = { [] }, projects: [Project] = [], tracked: UUID? = nil) -> AddTimeForm {
        AddTimeForm(projects: projects.isEmpty ? [Project(name: "Acme")] : projects, trackedID: tracked, taken: { b.taken }, added: added, name: { _ in "Acme" },
                    add: { _, s in b.saved.append(s); return b.works }, remove: { b.removed.append($0.id); return b.works }, close: { b.closed += 1 }, now: { b.now }, say: { b.said.append($0) })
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
        #expect(s.says.contains("Acme was recorded \(clockText(noon - 2400)) to \(clockText(noon - 1500)). Adds 1h 00m."))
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
    @Test func pastMidnightTheRangeStaysOnItsDay() throws {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(addForm(b)), keep = try store()
        b.now = noon + 13 * 3600
        keep.mainContext.insert(Project(name: "Halden")); try keep.mainContext.save(); s.settle() // a save elsewhere draws it
        #expect(s.says.contains("Yesterday") && !s.says.contains("Today"))
        #expect(s.press("Add 1h 15m") && b.saved == [noons(-75, 0)] && b.closed == 1)
    }

    /// Pressed past midnight before anything has drawn it.
    @Test func pastMidnightUndrawnItIsSavedOnItsDay() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(addForm(b))
        b.now = noon + 13 * 3600
        #expect(s.press("Add 1h 15m") && b.saved == [noons(-75, 0)] && b.closed == 1)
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
        b.now = noon; b.taken = all([noons(-100, -90), noons(-60, -45)])
        for (x, y) in [(-100.0, -90.0), (-60, -45), (-60 - 1440, -45 - 1440)] { // the last one is yesterday's
            try Ledger.addTime(c, projectID: acme, in: noons(x, y), taken: [], device: Ledger.mac, now: noon)
        }
        let s = Screen(addForm(b, added: { Ledger.addedRows(c) }))
        func line(_ x: Double, _ y: Double) -> String { "Remove Acme, \(clockText(noon + x * 60)) to \(clockText(noon + y * 60))" }
        #expect(s.says.contains("Added") && s.buttons.filter { $0.hasPrefix("Remove") } == [line(-100, -90), line(-60, -45)])
        b.works = false
        #expect(s.press(line(-60, -45)) && s.says.contains(sorry) && b.removed.count == 1)
        // With the row it is about, wherever that is: read after it, and before the next.
        func order() -> [String] { s.says.filter { [sorry, line(-100, -90), line(-60, -45)].contains($0) } }
        #expect(order() == [line(-100, -90), line(-60, -45), sorry])
        #expect(s.press(line(-100, -90)) && order() == [line(-100, -90), sorry, line(-60, -45)])
        #expect(s.press(line(-60, -45)) && order() == [line(-100, -90), line(-60, -45), sorry] && b.removed.count == 3)
        // One apology at a time: Add's is said over the list, and goes when a row is pressed.
        let add = try #require(s.buttons.first { $0.hasPrefix("Add ") })
        #expect(s.press(add) && order() == [sorry, line(-100, -90), line(-60, -45)])
        #expect(s.press(line(-60, -45)) && order() == [line(-100, -90), line(-60, -45), sorry] && b.removed.count == 4)
        // Nor does either stay for another day, or wait on the first one.
        s.choose(1, "Yesterday"); s.choose(1, "Today")
        #expect(order() == [line(-100, -90), line(-60, -45)])
        #expect(s.press(add) && s.says.contains(sorry))
        s.choose(1, "Yesterday")
        #expect(!s.says.contains(sorry))
        s.choose(1, "Today")
        b.removed.removeLast(3)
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

    // MARK: read out

    /// Whatever pressing Add came to, unless the form closes, VoiceOver hears it in the words on screen.
    @Test func whatHappenedIsReadOut() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)]); b.works = false
        let s = Screen(addForm(b))
        #expect(b.said.isEmpty && s.press("Add 1h 15m") && b.said == [sorry])
        b.taken += all([noons(-40, -25)])
        #expect(s.press("Add 1h 15m") && b.said.count == 2 && s.says.contains(b.said[1]) && b.said[1].hasSuffix(" Adds 1h 00m."))
        b.taken += all([noons(-80, 0)])
        #expect(s.press("Add 1h 00m") && b.said.count == 3 && b.said[2] == "All of this time is already recorded." && s.says.contains(b.said[2]))
        let c = Box(); c.now = noon; c.taken = all([noons(-120, -75), noons(-75, -74.5)]) // nothing in the way any more: no note
        let t = Screen(addForm(c))
        #expect(t.press("Add 1h 14m") && c.said.isEmpty && c.closed == 1)
    }

    @Test func aFreedRangeIsReadOutWithoutANote() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)]); b.works = false
        let s = Screen(addForm(b))
        b.taken += all([noons(-40, -25)])
        #expect(s.press("Add 1h 15m"))
        b.taken.removeLast(); b.said = []
        #expect(s.press("Add 1h 00m") && b.said == ["Adds 1h 15m"] && b.saved.isEmpty)
    }

    @Test func aDayJumpIsReadOutOnce() throws {
        for pressed in [true, false] {
            let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
            let s = Screen(addForm(b)), keep = try store()
            b.now = noon + 7 * 86400
            if pressed { #expect(s.press("Add 1h 15m")) } else {
                keep.mainContext.insert(Project(name: "Halden")); try keep.mainContext.save(); s.settle()
            }
            #expect(b.said == ["Today"])
        }
        // Midnight alone moves nothing, so it says nothing.
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(addForm(b)), keep = try store()
        b.now = noon + 86400
        keep.mainContext.insert(Project(name: "Halden")); try keep.mainContext.save(); s.settle()
        #expect(s.says.contains("Yesterday") && b.said.isEmpty)
    }

    @Test func anArchivedProjectIsReadOut() {
        let a = Project(name: "Acme"), h = Project(name: "Halden"), b = Box()
        b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(twoProjects(b, a, h, Into()))
        h.archivedAt = .now
        #expect(s.press("Add 1h 15m") && b.said == ["Choose a project"])
    }

    @Test func aFailedRemoveIsReadOut() throws {
        let keep = try store(), c = keep.mainContext, b = Box()
        b.now = noon
        try Ledger.addTime(c, projectID: acme, in: noons(-60, -45), taken: [], device: Ledger.mac, now: noon)
        let s = Screen(addForm(b, added: { Ledger.addedRows(c) })), line = try #require(s.buttons.first { $0.hasPrefix("Remove") })
        #expect(s.press(line) && b.said.isEmpty)
        b.works = false
        #expect(s.press(line) && b.said == [sorry])
    }

    @Test func startedEarlierReadsOutWhatIsOnScreen() {
        let b = Box(); b.taken = all([noons(-90, -60)]); b.works = false
        let s = Screen(earlierForm(b, at: noon - 1800))
        #expect(b.said.isEmpty && s.press("Add 30m") && b.said == [sorry])
        b.taken += all([noons(-20, -10)])
        #expect(s.press("Add 30m") && b.said.last == "Adds 10m" && s.says.contains("10m"))
        b.taken += all([noons(-15, 0)])
        #expect(s.press("Add 10m") && b.said.count == 3 && b.said[2] == "Nothing to add: Acme ended at \(clockText(noon))." && s.says.contains(b.said[2]))
        let c = Box(); c.taken = all([noons(-90, -60)])
        #expect(Screen(earlierForm(c, at: noon - 1800)).press("Add 30m") && c.said.isEmpty)
    }

    /// Nothing else here uses what the forms say when nobody listens in: VoiceOver itself is told.
    @Test func voiceOverIsTold() {
        final class Heard { var all: [String] = [] }
        let heard = Heard()
        var o: AXObserver?
        _ = AXObserverCreateWithInfoCallback(getpid(), { _, _, _, info, me in
            guard let a = (info as NSDictionary)["AXAnnouncementKey"], let s = a as? String ?? (a as? NSAttributedString)?.string else { return }
            Unmanaged<Heard>.fromOpaque(me!).takeUnretainedValue().all.append(s)
        }, &o)
        guard let o, AXObserverAddNotification(o, AXUIElementCreateApplication(getpid()), "AXAnnouncementRequested" as CFString, Unmanaged.passUnretained(heard).toOpaque()) == .success
        else { Issue.record("can't listen in"); return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode)
        defer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode) }
        let taken = all([noons(-120, -75)])
        let s = Screen(AddTimeForm(projects: [Project(name: "Acme")], trackedID: nil, taken: { taken }, added: { [] }, name: { _ in "Acme" }, add: { _, _ in false },
                                   remove: { _ in false }, close: {}, now: { noon }))
        #expect(s.press("Add 1h 15m")); s.settle()
        #expect(heard.all == [sorry])
        let e = Screen(StartedEarlierForm(projectID: acme, start: noon, taken: { [] }, name: { _ in "Acme" }, add: { _, _ in false }, close: {}, at: noon - 1800))
        #expect(e.press("Add 30m")); e.settle()
        #expect(heard.all == [sorry, sorry])
    }

    // MARK: the pickers

    /// macOS 26 gives a field with a stepper less width than its text needs, and cuts off the last figure.
    @Test(arguments: ["en_GB", "en_US"]) func macTimesFit(_ locale: String) {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
        let l = Locale(identifier: locale)
        let times = Screen(addForm(b).environment(\.locale, l)).times + Screen(earlierForm(b, at: noon - 1800).environment(\.locale, l)).times
        #expect(times.count == 3)
        for t in times {
            let f = DateFormatter(); f.locale = l; f.setLocalizedDateFormatFromTemplate("jmm")
            let text = (f.string(from: t.dateValue) as NSString).size(withAttributes: [.font: t.font!]).width
            #expect(t.datePickerStyle == .textField && t.frame.width >= text + 5)
        }
    }

    /// From, To and Started: whole minutes, on the form's own day, and the apology goes.
    @Test func pickedTimesAreSaved() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)]); b.works = false
        let s = Screen(addForm(b))
        #expect(s.press("Add 1h 15m") && s.says.contains(sorry))
        s.pick(0, noon - 3600 + 42)
        #expect(!s.says.contains(sorry) && s.press("Add 1h 00m") && s.says.contains(sorry) && b.saved.last == noons(-60, 0))
        s.pick(1, noon - 600 + 42)
        #expect(!s.says.contains(sorry) && s.press("Add 50m") && b.saved.last == noons(-60, -10))
        s.pick(0, noon - 86400)
        #expect(s.press("Add 11h 05m") && b.saved.last?.start == noon - 43200) // the day's start, less what is recorded
        b.now = noon + 14 * 3600 // past midnight: the day after isn't still to come
        s.pick(1, noon + 13 * 3600)
        #expect(s.press("Add 23h 15m") && b.saved.last?.end == noon + 43200) // to midnight, its last minute too

        let e = Box(); e.taken = all([noons(-90, -60)]); e.works = false
        let t = Screen(earlierForm(e, at: noon - 1800))
        #expect(t.press("Add 30m") && t.says.contains(sorry))
        t.pick(0, noon - 1200 + 42)
        #expect(!t.says.contains(sorry) && t.press("Add 20m") && e.saved.last == noons(-20, 0))
        t.pick(0, noon - 7200)
        #expect(t.press("Add 1h 00m") && e.saved.last == noons(-60, 0)) // no further than the earliest
    }

    @Test func toStartsFromFromAndFromFromTo() {
        let b = Box(); b.now = noon
        let s = Screen(addForm(b))
        #expect(s.press("Choose From")); s.pick(0, noon - 5400)
        #expect(s.press("Choose To") && s.times.map(\.dateValue) == [noon - 5400, noon - 5400])
        let t = Screen(addForm(b))
        #expect(t.press("Choose To") && t.times.map(\.dateValue) == [noon - 10800]); t.pick(0, noon - 5400)
        #expect(t.press("Choose From") && t.times.map(\.dateValue) == [noon - 5400, noon - 5400])
    }

    @Test func theDaysByNameAndTheDayPicked() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75), noons(-1440 - 120, -1440 - 75), noons(-1440 - 60, -1440 - 30)])
        let s = Screen(addForm(b)), f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEdMMM")
        #expect(s.menu(1) == ["Today", "Yesterday"] + (2...6).map { f.string(from: Calendar.current.date(byAdding: .day, value: -$0, to: noon)!) })
        s.choose(1, "Yesterday")
        #expect(s.press("Add 15m") && b.saved == [noons(-1440 - 75, -1440 - 60)])
    }

    /// A form with two projects, and where what is added goes.
    final class Into { var ids: [UUID] = [] }
    func twoProjects(_ b: Box, _ a: Project, _ h: Project, _ into: Into) -> AddTimeForm {
        AddTimeForm(projects: [a, h], trackedID: h.id, taken: { b.taken }, added: { [] }, name: { _ in "Acme" },
                    add: { p, _ in into.ids.append(p); return b.works }, remove: { _ in true }, close: { b.closed += 1 }, now: { b.now }, say: { b.said.append($0) })
    }

    @Test func theProjectPickedIsTheOneSavedTo() {
        let a = Project(name: "Acme"), h = Project(name: "Halden"), b = Box(), into = Into()
        b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(twoProjects(b, a, h, into))
        #expect(s.menu(0) == ["Acme", "Halden"])
        s.choose(0, "Acme")
        #expect(s.press("Add 1h 15m") && into.ids == [a.id])
    }

    /// The chosen project is archived by a sync: nothing is saved to another one until it is picked.
    @Test func anArchivedProjectIsNotReplacedSilently() {
        let a = Project(name: "Acme"), h = Project(name: "Halden"), b = Box(), into = Into()
        b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(twoProjects(b, a, h, into))
        h.archivedAt = .now; s.settle()
        #expect(s.says.contains("Choose a project") && !s.buttons.contains { $0.hasPrefix("Add ") } && s.menu(0) == ["Choose", "Acme"])
        h.archivedAt = nil; s.settle()
        #expect(s.says.contains("Choose a project")) // it isn't chosen again by itself
        s.choose(0, "Acme")
        #expect(!s.says.contains("Choose a project") && s.press("Add 1h 15m") && into.ids == [a.id])
        #expect(!s.menu(0).contains("Choose"))
    }

    /// The same, and it has left the list altogether.
    @Test func aProjectThatLeftTheListIsNotReplacedSilently() {
        let a = Project(name: "Acme"), h = Project(name: "Halden"), b = Box(), into = Into()
        b.now = noon; b.taken = all([noons(-120, -75)])
        @MainActor final class M: ObservableObject { @Published var all: [Project]; init(_ p: [Project]) { all = p } }
        struct Host: View { @ObservedObject var m: M; let form: ([Project]) -> AddTimeForm; var body: some View { form(m.all) } }
        let m = M([a, h])
        let s = Screen(Host(m: m) { p in
            AddTimeForm(projects: p, trackedID: h.id, taken: { b.taken }, added: { [] }, name: { _ in "Acme" },
                        add: { p, _ in into.ids.append(p); return true }, remove: { _ in true }, close: {}, now: { b.now })
        })
        b.taken += all([noons(-40, -25)]); m.all = [a]; s.settle()
        #expect(s.says.contains("Choose a project") && !s.buttons.contains { $0.hasPrefix("Add ") } && into.ids.isEmpty)
        #expect(!s.says.contains { $0.contains("was recorded") }) // nothing is being added yet
        s.choose(0, "Acme")
        #expect(s.says.contains { $0.contains("was recorded") })
    }

    /// Archived, and pressed before anything has drawn it.
    @Test func anArchivedProjectIsNotSavedTo() {
        let a = Project(name: "Acme"), h = Project(name: "Halden"), b = Box(), into = Into()
        b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(twoProjects(b, a, h, into))
        h.archivedAt = .now
        #expect(s.press("Add 1h 15m") && into.ids.isEmpty && b.closed == 0 && s.says.contains("Choose a project"))
    }

    /// An archived project is never the one it starts on.
    @Test func doesNotStartOnAnArchivedProject() {
        let a = Project(name: "Acme"), h = Project(name: "Halden"), b = Box(), into = Into()
        b.now = noon; b.taken = all([noons(-120, -75)]); h.archivedAt = noon
        let s = Screen(twoProjects(b, a, h, into))
        #expect(s.press("Add 1h 15m") && into.ids == [a.id])
    }

    // MARK: after it is saved

    /// Saved, and sliding away: what it shows stays, whatever is drawn or saved meanwhile, and Add does nothing more.
    @Test func afterASaveNothingMoves() throws {
        let keep = try store(), c = keep.mainContext, b = Box(), acme = Project(name: "Acme")
        b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(AddTimeForm(projects: [acme], trackedID: nil, taken: { b.taken }, added: { Ledger.addedRows(c) }, name: { _ in "Acme" },
                                   add: { p, i in
                                       b.saved.append(i); b.taken += [Taken(projectID: p, span: i)]
                                       _ = try? Ledger.addTime(c, projectID: p, in: i, taken: [], device: Ledger.mac, now: noon)
                                       return true
                                   }, remove: { b.removed.append($0.id); return true }, close: { b.closed += 1 }, now: { b.now }))
        let before = s.says
        #expect(s.press("Add 1h 15m") && b.closed == 1 && s.says == before)
        b.taken.removeLast() // free again, so only having saved stops a second press
        #expect(s.press("Add 1h 15m") && b.saved.count == 1 && b.closed == 1)
        b.now = noon + 7 * 86400 // and the day falls off the list
        acme.archivedAt = noon
        c.insert(Project(name: "Halden")); try c.save(); s.settle()
        #expect(s.buttons == ["Add 1h 15m", "Cancel"] && s.says.contains("1h 15m") && !s.says.contains("Added"))
        #expect(s.times.map(\.dateValue) == [noon - 4500, noon])
        #expect(s.press("Add 1h 15m") && b.saved.count == 1 && b.closed == 1)
    }

    @Test func afterASaveRemoveDoesNothing() throws {
        let keep = try store(), c = keep.mainContext, b = Box()
        b.now = noon; b.taken = all([noons(-120, -75)])
        try Ledger.addTime(c, projectID: acme, in: noons(-60, -45), taken: [], device: Ledger.mac, now: noon)
        let s = Screen(addForm(b, added: { Ledger.addedRows(c) })), line = try #require(s.buttons.first { $0.hasPrefix("Remove") })
        #expect(s.press("Add 1h 15m") && b.closed == 1 && s.press(line) && b.removed.isEmpty)
    }

    @Test func afterASaveNothingMovesInStartedEarlier() throws {
        @MainActor final class M: ObservableObject { @Published var start: Date; init(_ d: Date) { start = d } }
        struct Host: View { @ObservedObject var m: M; let form: (Date) -> StartedEarlierForm; var body: some View { form(m.start) } }
        let b = Box(), m = M(noon); b.taken = all([noons(-90, -60)])
        let s = Screen(Host(m: m) { d in
            StartedEarlierForm(projectID: acme, start: d, taken: { b.taken }, name: { _ in "Acme" },
                               add: { p, i in b.saved.append(i); b.taken += [Taken(projectID: p, span: i)]; m.start = i.start; return true },
                               close: { b.closed += 1 }, at: noon - 1800)
        })
        let before = s.says
        #expect(s.press("Add 30m") && b.closed == 1 && s.says == before)
        m.start = noon - 7200; s.settle()
        #expect(s.says == before && s.times.map(\.dateValue) == [noon - 1800])
        #expect(s.press("Add 30m") && b.saved == [noons(-30, 0)] && b.closed == 1)
        b.taken.removeLast() // free again, so only having saved stops a second press
        #expect(s.press("Add 30m") && b.saved == [noons(-30, 0)] && b.closed == 1)
    }

    // MARK: started earlier on screen

    func earlierForm(_ b: Box, at: Date?) -> StartedEarlierForm {
        StartedEarlierForm(projectID: acme, start: noon, taken: { b.taken }, name: { _ in "Acme" }, add: { _, s in b.saved.append(s); return b.works },
                           close: { b.closed += 1 }, at: at, say: { b.said.append($0) })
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
        let first = Calendar.current.startOfDay(for: noon)
        let dawn = Screen(StartedEarlierForm(projectID: acme, start: first + 30, taken: { [] }, name: { _ in "Acme" }, add: { _, _ in true }, close: {}))
        #expect(dawn.says.contains("Nothing to add: the day began at \(clockText(first)).") && dawn.buttons == ["Cancel"])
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
        #expect(s.press(line) && b.removed.isEmpty && b.said.isEmpty && !s.says.contains(sorry) && !s.buttons.contains(line))
    }

    /// The stint's own start moved a little by the wire, so the chosen start stays: pressing must still draw what there is now.
    @Test func startedEarlierIsDrawnAgainWhenTheChoiceStays() {
        let b = Box(); b.taken = all([noons(-90, -60)])
        let s = Screen(earlierForm(b, at: noon - 1800))
        b.taken += all([DateInterval(start: noon - 0.0015, end: noon + 1800)])
        #expect(s.press("Add 30m") && b.saved.isEmpty && s.buttons.contains("Add 29m"))
        #expect(s.press("Add 29m") && b.saved == [noons(-30, 0)] && b.closed == 1)
    }

    /// Time that comes free again gives back the start that was chosen.
    @Test func startedEarlierKeepsWhatWasChosen() throws {
        let b = Box(); b.taken = all([noons(-90, -60)])
        let s = Screen(earlierForm(b, at: noon - 1800)), keep = try store()
        b.taken += all([noons(-20, -10)])
        #expect(s.press("Add 30m") && b.saved.isEmpty && s.buttons.contains("Add 10m"))
        b.taken.removeLast()
        keep.mainContext.insert(Project(name: "Halden")); try keep.mainContext.save(); s.settle()
        #expect(s.buttons.contains("Add 30m") && s.press("Add 30m") && b.saved == [noons(-30, 0)])
    }

    @Test func startedEarlierLosesEverything() {
        let b = Box(); b.taken = all([noons(-90, -60)])
        let s = Screen(earlierForm(b, at: noon - 1800))
        b.taken += all([noons(-60, 0)])
        #expect(s.press("Add 30m") && b.saved.isEmpty && s.says.contains("Nothing to add: Acme ended at \(clockText(noon)).") && s.buttons == ["Cancel"])
    }

    // MARK: leaving

    @Test func cancelSavesNothing() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(addForm(b))
        #expect(s.press("Cancel") && b.closed == 1 && b.saved.isEmpty && b.said.isEmpty)
        let e = Box(); e.taken = all([noons(-90, -60)])
        let t = Screen(earlierForm(e, at: noon - 1800))
        #expect(t.press("Cancel") && e.closed == 1 && e.saved.isEmpty && e.said.isEmpty)
        e.taken = all([noons(-90, 0)])
        #expect(Screen(earlierForm(e, at: nil)).press("Cancel") && e.closed == 2 && e.saved.isEmpty)
    }

    /// Escape, with the keyboard nowhere in particular and in each time field.
    @Test func escapeLeaves() {
        let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(addForm(b))
        for (n, at) in [nil, 0, 1].enumerated() { s.focus(at); s.key("\u{1b}", 53); #expect(b.closed == n + 1 && b.saved.isEmpty) }
        let e = Box(); e.taken = all([noons(-90, -60)])
        let t = Screen(earlierForm(e, at: noon - 1800))
        for (n, at) in [nil, 0].enumerated() { t.focus(at); t.key("\u{1b}", 53); #expect(e.closed == n + 1 && e.saved.isEmpty) }
    }

    /// Return is Add, and saves only what is on screen: a time still being typed is taken first, and shown.
    @Test func returnAddsWhatIsShown() throws {
        for at in [nil, 0, 1] as [Int?] {
            let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
            let s = Screen(addForm(b))
            s.focus(at); s.key("\r", 36)
            #expect(b.saved == [noons(-75, 0)] && b.closed == 1)
        }
        for draws in [true, false] { // the keys on one another's heels too
            let b = Box(); b.now = noon; b.taken = all([noons(-120, -75)])
            let s = Screen(addForm(b))
            s.focus(0)
            for (k, code) in [("0", 29), ("\r", 36)] { s.key(k, UInt16(code), draws: draws) } // "0" may be the start of "09"
            s.settle()
            #expect(b.saved.isEmpty || s.times[0].dateValue == b.saved[0].start, "saved what wasn't shown")
            #expect(s.times[0].dateValue == noon - 11.25 * 3600 && b.saved.isEmpty && s.buttons.contains("Add 10h 30m"))
            s.key("\r", 36)
            #expect(b.saved == [DateInterval(start: noon - 11.25 * 3600, end: noon)] && b.closed == 1)
        }
        let none = Box(); none.now = noon // no Add, nothing to press
        let s = Screen(addForm(none)); s.key("\r", 36)
        #expect(none.saved.isEmpty && none.closed == 0)
        let e = Box(); e.taken = all([noons(-90, -60)])
        let t = Screen(earlierForm(e, at: nil)); t.focus(0); t.key("\r", 36)
        #expect(e.saved.isEmpty && e.closed == 0)
        let u = Screen(earlierForm(e, at: noon - 1800)); u.focus(0); u.key("\r", 36)
        #expect(e.saved == [noons(-30, 0)] && e.closed == 1)
    }

    /// The project goes while the sheet slides away: the menu doesn't change to "Choose".
    @Test func afterASaveTheMenuStays() throws {
        let a = Project(name: "Acme"), h = Project(name: "Halden"), b = Box(), keep = try store()
        b.now = noon; b.taken = all([noons(-120, -75)])
        let s = Screen(twoProjects(b, a, h, Into()))
        #expect(s.press("Add 1h 15m") && b.closed == 1 && s.chosen(0) == "Halden")
        h.archivedAt = noon
        keep.mainContext.insert(Project(name: "Other")); try keep.mainContext.save(); s.settle()
        #expect(s.chosen(0) == "Halden" && !s.menu(0).contains("Choose"))
    }

    // MARK: on the Mac's screens

    /// A Mac with two projects, and its store.
    func appState() throws -> (app: AppState, acme: Project, halden: Project, keep: ModelContainer) {
        _ = afternoon
        let keep = try store(), a = Project(name: "Acme"), h = Project(name: "Halden")
        keep.mainContext.insert(a); keep.mainContext.insert(h); try keep.mainContext.save()
        return (AppState(context: keep.mainContext), a, h, keep)
    }
    func panel(_ app: AppState, _ keep: ModelContainer) -> Screen { Screen(MenuBarView().environment(app).modelContainer(keep), width: 400) }
    func window(_ app: AppState, _ keep: ModelContainer) -> Screen { Screen(MainWindow().environment(app).modelContainer(keep), width: 900) }
    /// Midnight to now is at least 14 hours, so nothing here crosses it.
    var minute: Date { Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down)) }
    func iPhone(_ c: ModelContext, _ p: Project, _ start: Date) throws -> SessionRecord {
        let r = SessionRecord(projectID: p.id, firstTaskID: nil, plannedMin: 0, startedAt: start, allowData: Data("[]".utf8))
        r.device = Ledger.phone; c.insert(r); try c.save()
        return r
    }

    @Test(arguments: [true, false]) func addTimeOpensFromTheDayList(inPanel: Bool) throws {
        let (app, _, _, keep) = try appState()
        let s = inPanel ? panel(app, keep) : window(app, keep)
        #expect(s.buttons.filter { $0 == "Add time" }.count == 1 && !s.says.contains("Cancel"))
        #expect(s.press("Add time") && Set(["Project", "Day", "From", "To", "Cancel"]).isSubset(of: s.says))
        #expect(!s.buttons.contains("Add time") && !s.says.contains("Add a task below. Click a task to work on it."))
        #expect(s.says.filter { $0 == "Project" }.count == 2 && s.says.filter { $0 == "Add time" }.count == 1) // nothing else says the same
        #expect(!s.says.contains("Choose a project")) // the projects were there from the start
        #expect(s.press("Cancel") && s.buttons.contains("Add time") && !s.says.contains("Cancel"))
        #expect(s.press("Add time")); s.key("\u{1b}", 53)
        #expect(s.buttons.contains("Add time") && !s.says.contains("Cancel"))
    }

    /// Without projects there is nothing to add to, so the form can't be opened before there are any.
    @Test func noProjectsNoForm() throws {
        let keep = try store(), app = AppState(context: keep.mainContext), s = panel(app, keep)
        #expect(s.enabled("Add time") == false)
        _ = s.press("Add time")
        #expect(!s.says.contains("Cancel"))
        keep.mainContext.insert(Project(name: "Acme")); try keep.mainContext.save(); s.settle()
        #expect(s.enabled("Add time") == true && s.press("Add time") && s.says.contains("Cancel") && !s.says.contains("Choose a project"))
    }

    /// With nothing running, the total and the line have it at once.
    @Test func addedTimeShowsWithTrackingOff() throws {
        let (app, a, _, keep) = try appState(), day = Calendar.current.startOfDay(for: .now)
        let s = panel(app, keep)
        #expect(s.says.contains { $0.hasPrefix("Today: 0m focused") })
        #expect(app.addTime(a.id, DateInterval(start: day + 60, end: day + 360))); s.settle()
        #expect(s.says.contains("5m") && s.says.contains { $0.hasPrefix("Today: 5m focused") })
        #expect(s.press("Add time"))
        let line = try #require(s.buttons.first { $0.hasPrefix("Remove Acme") })
        #expect(s.press(line) && s.says.contains { $0.hasPrefix("Today: 0m focused") } && app.addedRows.isEmpty)
    }

    @Test(arguments: [true, false]) func sinceOpensStartedEarlier(inPanel: Bool) throws {
        let (app, a, h, keep) = try appState(), start = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 600).rounded(.down))
        app.switchTo(a, at: start)
        app.run { $0.observe(bundleID: AppState.ownBundleID, host: nil, at: .now) } // on task, whatever is in front here
        let s = inPanel ? panel(app, keep) : window(app, keep), since = "since \(clockText(start))"
        #expect(s.press(since) && s.says.contains("Started earlier"))
        app.takeBreak(); s.settle()
        #expect(!s.says.contains("Started earlier") && !s.buttons.contains { $0.hasPrefix("since") })
        app.resume(); s.settle()
        #expect(!s.says.contains("Started earlier") && s.press(since)) // it doesn't come back by itself
        s.key("\u{1b}", 53)
        #expect(!s.says.contains("Started earlier") && s.press(since) && s.press("Cancel") && s.press(since))
        app.switchTo(h); app.run { $0.observe(bundleID: AppState.ownBundleID, host: nil, at: .now) }; s.settle()
        #expect(!s.says.contains("Started earlier"))
        #expect(s.press("since \(clockText(try #require(app.shownStart)))") && s.says.contains("Started earlier"))
        app.stop(); s.settle()
        #expect(!s.says.contains("Started earlier") && !s.buttons.contains { $0.hasPrefix("since") })
    }

    /// The dial and "since" count the added time as the stint's. The day counts it once.
    @Test func theDialLeadsWithWhatWasAdded() throws {
        let (app, a, _, keep) = try appState(), start = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 600).rounded(.down))
        app.switchTo(a, at: start)
        app.run { $0.observe(bundleID: AppState.ownBundleID, host: nil, at: .now) }
        let s = panel(app, keep)
        #expect(s.says.contains { $0.hasPrefix("10:") } && app.addTime(a.id, DateInterval(start: start - 1200, end: start))); s.settle()
        #expect(s.says.contains { $0.hasPrefix("30:") } && s.buttons.contains("since \(clockText(start - 1200))"))
        #expect(s.says.contains { $0.hasPrefix("Today: 30m focused") } && app.focusedToday(a.id) / 60 == 30)
        app.stop(); s.settle()
        // The same for a stint the phone records.
        let r = SessionRecord(projectID: a.id, firstTaskID: nil, plannedMin: 0, startedAt: .now - 60, allowData: Data("[]".utf8))
        r.device = Ledger.phone; keep.mainContext.insert(r); try keep.mainContext.save()
        app.settle(attended: false); s.settle()
        guard app.phone != nil else { Issue.record("no phone stint"); return }
        #expect(s.says.contains { $0.hasPrefix("1:0") } && s.press("since \(clockText(r.startedAt))") && s.says.contains("Started earlier"))
        app.forgetPhone(); s.settle()
        #expect(!s.says.contains("Started earlier"))
    }

    /// And for a stint the iPhone records. On a break the dial is about the break.
    @Test(arguments: [true, false]) func theDialLeadsOnTheIphonesStintToo(inPanel: Bool) throws {
        let (app, a, _, keep) = try appState(), start = minute - 600
        let r = try iPhone(keep.mainContext, a, start)
        try Ledger.addTime(keep.mainContext, projectID: a.id, in: DateInterval(start: start - 1200, end: start), taken: [], device: Ledger.mac, now: .now)
        app.settle(attended: false)
        let s = inPanel ? panel(app, keep) : window(app, keep)
        #expect(s.says.contains("Recording on your iPhone") && s.says.contains { $0.hasPrefix("30:") } && !s.says.contains { $0.hasPrefix("10:") })
        #expect(s.press("since \(clockText(start - 1200))") && s.says.contains("Started earlier") && s.press("Cancel"))
        r.eventsData = try JSONEncoder().encode([SessionEvent(.breakStart, at: start + 420)]); try keep.mainContext.save()
        app.settle(attended: false); s.settle()
        #expect(s.says.contains("since \(clockText(start + 420))") && s.says.contains { $0.hasPrefix("3:") } && !s.buttons.contains { $0.hasPrefix("since") })
    }

    /// A closed panel or window is out of date by the time it opens again: it opens on the list, and a form opened then is a new one.
    @Test(arguments: [true, false]) func closingThePanelClosesTheForm(inPanel: Bool) throws {
        let (app, a, h, keep) = try appState(), start = minute - 600
        let s = inPanel ? panel(app, keep) : window(app, keep)
        #expect(s.press("Add time"))
        s.choose(0, "Halden"); s.choose(1, "Yesterday")
        #expect(s.chosen(0) == "Halden" && s.chosen(1) == "Yesterday")
        s.close()
        #expect(app.addedRows.isEmpty)
        s.open()
        #expect(s.buttons.contains("Add time") && !s.says.contains("Cancel") && s.says.contains("Add a task below. Click a task to work on it."))
        s.key("\r", 36)
        #expect(app.addedRows.isEmpty && s.press("Add time") && s.chosen(0) == "Acme" && s.chosen(1) == "Today" && s.press("Cancel"))
        app.switchTo(a, at: start)
        app.run { $0.observe(bundleID: AppState.ownBundleID, host: nil, at: .now) }; s.settle()
        let since = "since \(clockText(start))"
        #expect(s.press(since)); s.pick(0, start - 1800)
        #expect(s.buttons.contains("Add 30m"))
        s.close(); s.open()
        #expect(!s.says.contains("Started earlier") && s.press(since) && s.says.contains("0m") && !s.buttons.contains { $0.hasPrefix("Add ") })
        s.close(); app.switchTo(h); s.open() // and whatever happened meanwhile
        #expect(!s.says.contains("Started earlier") && !s.says.contains("Cancel"))
        app.stop()
    }

    /// Opening a form loses nothing that was being written, and leaves Done as it was.
    @Test(arguments: [true, false]) func aFormKeepsWhatWasBeingWritten(inPanel: Bool) throws {
        let (app, a, _, keep) = try appState(), c = keep.mainContext
        let t = TaskItem(title: "Reply to Sam"), d = TaskItem(title: "Ship it")
        for x in [t, d] { c.insert(x); x.project = a }
        Board.complete(d, now: .now); try c.save()
        let s = inPanel ? panel(app, keep) : window(app, keep)
        let done = try #require(s.buttons.first { $0.hasPrefix("Done 1") })
        #expect(s.press(done) && s.says.contains { $0.contains("Ship it") })
        s.rightClick("Reply to Sam", "Edit task")
        s.type("Answer", in: "Reply to Sam")
        s.type("Call", in: "Add a task")
        #expect(s.written.contains { $0.contains("Answer") } && s.written.contains("Call"))
        #expect(s.press("Add time") && s.says.contains("Cancel"))
        #expect(!s.says.contains { $0.contains("Ship it") || $0.contains("Answer") || $0 == "Call" } && s.window.firstResponder === s.window) // neither seen nor typed in
        s.key("x", 7)
        #expect(s.press("Cancel") && s.says.contains { $0.contains("Ship it") } && s.written.contains { $0.contains("Answer") } && s.written.contains("Call"))
        #expect(t.title == "Reply to Sam")
    }

    /// DESIGN.md: 32 pt to press on the Mac.
    @Test(arguments: [true, false]) func theAddTimeRowIsTallEnough(inPanel: Bool) throws {
        let (app, _, _, keep) = try appState(), s = inPanel ? panel(app, keep) : window(app, keep)
        #expect(try #require(s.height("Add time")) >= 32)
    }

    /// Escape in the panel and the Day window, from a time field as well. The day is empty: its times are chosen first.
    @Test(arguments: [true, false]) func escapeLeavesOnTheScreensToo(inPanel: Bool) throws {
        let (app, _, _, keep) = try appState(), s = inPanel ? panel(app, keep) : window(app, keep)
        for at in [nil, 0, 1] as [Int?] {
            #expect(s.press("Add time"))
            if at != nil { #expect(s.press("Choose From") && s.press("Choose To") && s.times.count == 2) }
            s.focus(at); s.key("\u{1b}", 53)
            #expect(!s.says.contains("Cancel") && s.buttons.contains("Add time"))
        }
    }

    /// A second going by draws the dial, and nothing else, also with the save every 15th second (measured: 0 draws of the rest).
    @Test(arguments: [true, false]) func aTickDrawsOnlyTheDial(inPanel: Bool) throws {
        let (app, a, _, keep) = try appState(), start = minute - 600
        app.switchTo(a, at: start)
        app.run { $0.observe(bundleID: AppState.ownBundleID, host: nil, at: .now) }
        var saves = 0; app.onCheckpoint = { saves += 1 }
        let s = inPanel ? panel(app, keep) : window(app, keep)
        for form in [false, true] {
            if form { #expect(s.press("Add time")) }
            let parts = form ? ["screen", "line", "list", "form"] : ["screen", "line", "list"]
            var dials = 0, seen = 0, quiet = 0
            for _ in 0..<32 {
                let before = app.draws, n = saves, run = app.running, then = Date.now
                app.tick(); s.settle()
                guard app.running == run else { continue } // what is in front here changed
                // The day line redraws once a minute (TimelineView .everyMinute), which isn't the tick's doing.
                guard Calendar.current.isDate(then, equalTo: .now, toGranularity: .minute) else { continue }
                dials += app.draws["dial", default: 0] - before["dial", default: 0]
                for p in parts {
                    let k = app.draws[p, default: 0] - before[p, default: 0]
                    #expect(k == 0, "\(p) drawn \(k) times")
                }
                if saves == n { quiet += 1 } else { seen += 1 }
            }
            #expect(dials >= 20 && seen >= 1 && quiet >= 20)
        }
        let before = app.draws
        app.takeBreak(); s.settle()
        for p in ["screen", "line", "list"] { #expect(app.draws[p, default: 0] > before[p, default: 0], "\(p) isn't counted") }
        app.stop()
    }
}
