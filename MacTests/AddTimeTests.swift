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
