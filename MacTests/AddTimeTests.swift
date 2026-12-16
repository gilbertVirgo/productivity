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

    // MARK: saving only what was shown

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
    func store() throws -> ModelContainer {
        try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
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

    /// sMacPanel: the strip, the timeline around now, the Speak key, Open Stint and Quit; the strip follows tracking.
    @Test func thePanel() throws {
        let (app, a, _, keep) = try appState()
        let s = panel(app, keep)
        #expect(s.says.contains("Not tracking") && s.buttons.contains("Start without a task") && s.buttons.contains("Speak"))
        #expect(s.buttons.contains("Open Stint") && s.buttons.contains("Quit"))
        let t = TaskItem(title: "Reply to Sam"); keep.mainContext.insert(t); t.project = a; try keep.mainContext.save()
        app.switchTo(t, at: .now - 600)
        app.run { $0.observe(bundleID: AppState.ownBundleID, host: nil, at: .now) }
        s.settle()
        #expect(s.says.contains("Reply to Sam") && s.says.contains("Acme") && s.buttons.contains("Stop tracking"))
        app.stop()
        s.window.contentView = nil // its timeline ticks each minute: not once the store has gone
    }
}
