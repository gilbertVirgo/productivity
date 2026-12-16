import AppKit
import Foundation
import Testing
import SwiftUI
import SwiftData
import StintData
@testable import Stint

/// The Speak key, in the panel's add row and the window's sidebar: listen, then check (option A, 2026-12-14).
@MainActor @Suite(.serialized) struct SpeakTests {
    typealias Screen = AddTimeTests.Screen

    /// Saves what the screen draws, for a look at it (STINT_SHOTS=folder).
    func shot(_ s: Screen, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["STINT_SHOTS"], let v = s.window.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    /// Waits for the said words to be sorted: here nobody is signed in, so they come back as one task to edit.
    func wait(_ s: Screen, for word: String) async -> Bool {
        for _ in 0..<100 where !s.says.contains(word) { try? await Task.sleep(for: .milliseconds(100)); s.settle() }
        return s.says.contains(word)
    }

    @Test(arguments: [true, false]) func speakListensThenChecks(inPanel: Bool) async throws {
        setenv("STINT_PLAN_SAY", "Email the ethics board", 1); defer { unsetenv("STINT_PLAN_SAY") }
        let keep = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let p = Project(name: "Thesis"); keep.mainContext.insert(p); try keep.mainContext.save()
        let app = AppState(context: keep.mainContext), sync = SyncCoordinator(app: app, context: keep.mainContext)
        let s = inPanel ? Screen(MenuBarView().environment(app).environment(sync).modelContainer(keep), width: 400)
                        : Screen(MainWindow().environment(app).environment(sync).modelContainer(keep), width: 900)
        let name = inPanel ? "panel" : "window"
        shot(s, "\(name)-0")
        #expect(s.buttons.filter { $0 == "Speak" }.count == 1 && !s.says.contains("Stop listening"))
        #expect(s.press("Speak") && s.says.contains("Email the ethics board") && s.buttons.contains("Cancel"))
        shot(s, "\(name)-1-heard")
        #expect(await wait(s, for: "New tasks"))
        shot(s, "\(name)-2-check")
        #expect(s.says.contains("Sign in to sort tasks automatically. Edit the task below."))
        #expect(s.says.contains("No group") && s.enabled("Add 1 task") == true) // a task needs no group
        // ponytail: picking the row's group needs the SwiftUI menu, which this harness can't open; the save is the phone's, shared.
        #expect(s.press("Cancel") && s.buttons.contains("Speak") && !s.says.contains("New tasks"))
        #expect(try keep.mainContext.fetch(FetchDescriptor<TaskItem>()).isEmpty)
    }

    @Test func cancelLeavesNothing() throws {
        setenv("STINT_PLAN_SAY", "Book the dentist", 1); defer { unsetenv("STINT_PLAN_SAY") }
        let keep = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        keep.mainContext.insert(Project(name: "Admin")); try keep.mainContext.save()
        let app = AppState(context: keep.mainContext), sync = SyncCoordinator(app: app, context: keep.mainContext)
        let s = Screen(MenuBarView().environment(app).environment(sync).modelContainer(keep), width: 400)
        #expect(s.press("Speak") && s.press("Cancel") && s.buttons.contains("Speak") && !s.says.contains("Book the dentist"))
        #expect(try keep.mainContext.fetch(FetchDescriptor<TaskItem>()).isEmpty)
    }

    /// Option C (2026-12-14): typing turns the row's end into Add, Speak shrinks to a mic; the reflex click adds.
    @Test func typingTurnsTheEndOfTheRowIntoAdd() throws {
        let keep = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        keep.mainContext.insert(Project(name: "Admin")); try keep.mainContext.save()
        let app = AppState(context: keep.mainContext), sync = SyncCoordinator(app: app, context: keep.mainContext)
        let s = Screen(MenuBarView().environment(app).environment(sync).modelContainer(keep), width: 400)
        #expect(!s.buttons.contains("Add task") && s.buttons.contains("Speak"))
        s.type("Book venue", in: "Add a task")
        shot(s, "panel-typing")
        #expect(s.buttons.contains("Add task") && s.buttons.filter { $0 == "Speak" }.count == 1)
        #expect(s.press("Add task"))
        #expect(try keep.mainContext.fetch(FetchDescriptor<TaskItem>()).map(\.title) == ["Book venue"])
        #expect(!s.buttons.contains("Add task") && s.written.contains(""))
    }
}
