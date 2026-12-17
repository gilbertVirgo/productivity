import StintData
import SwiftUI
import SwiftData
import Core

struct MenuBarLabel: View {
    @Environment(AppState.self) private var app
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        label.onAppear { app.openMain = { openWindow(id: "main") } } // always there: the window can be opened from anywhere
    }

    @ViewBuilder private var label: some View {
        if let t = app.task {
            if app.tracker.onBreak {
                Text("Break \(spentText(app.breakSec))").monospacedDigit()
            } else {
                HStack(spacing: 4) {
                    Image(systemName: t.project?.icon ?? "circle.fill")
                    Text("\(t.project?.menuTitle ?? t.shownTitle) \(spentText(app.focusedToday(task: t.id)))").monospacedDigit()
                }
            }
        } else if let r = app.phone, let t = app.findTask(r.firstTaskID) {
            HStack(spacing: 4) {
                Image(systemName: r.onBreak ? "pause" : t.project?.icon ?? "circle.fill")
                Text("\(t.project?.menuTitle ?? t.shownTitle) \(spentText(app.focusedToday(task: t.id)))").monospacedDigit()
            }
        } else {
            Image(systemName: "timer")
        }
    }
}

/// Menu bar panel (sMacPanel): the strip, a short timeline around now, the Speak key, Open Stint and Quit.
struct MenuBarView: View {
    @Environment(AppState.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            MacStrip()
            if app.automationDenied {
                Text("Website checks are off. Allow Stint to control Safari and Chrome in System Settings, Privacy & Security, Automation.")
                    .font(.stint(13)).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 12)
            }
            TimelineView(.everyMinute) { tl in
                let now = max(tl.date, .now)
                DayTimeline(model: DayModel.make(app, day: now, all: false), running: app.runningBar(at: now), day: now, now: now, scale: 108,
                            name: name, interactive: false, selection: .constant(nil), squeeze: .constant(nil), around: 4 * 3600)
            }
            .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 10)
            // The conversation needs the window: the panel would close as soon as it lost focus.
            SpeakKey(height: 56) { app.talk = .plan; NSApp.activate(); openWindow(id: "main") }
            HStack(spacing: 16) {
                Text(app.hotkeyUnavailable ? "Switch shortcut is taken by another app" : "Switch: ⌃⌥Space").font(.stint(13)).foregroundStyle(Theme.soft)
                Spacer()
                Button("Open Stint") { NSApp.activate(); openWindow(id: "main") }
                Button("Quit") { if app.isTracking { app.stop() }; NSApplication.shared.terminate(nil) }
            }
            .buttonStyle(WordStyle(size: 13)).padding(.horizontal, 16).frame(height: 40)
        }
        .frame(width: 360)
        .stintLook()
        .onAppear { app.now = Date() }
    }

    private func name(_ task: UUID?, _ group: UUID?) -> String {
        app.findTask(task)?.shownTitle ?? group.flatMap(app.findProject)?.name ?? "Untitled"
    }
}

/// The strip (decision 55): what is tracked right now, on this Mac or the iPhone. `app.now` ticks it each second.
struct MacStrip: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let says = app.dial
        if let t = app.task, let e = app.tracker.engine {
            let group = t.project?.name ?? WidgetSnapshot.noGroupName
            if e.onBreak {
                Strip(tone: .grey, title: "On break", group: t.shownTitle, figure: runningText(app.breakSec)) {
                    Button("Resume") { app.resume() }
                    stop
                }
            } else if app.isPaused {
                Strip(tone: .grey, title: t.shownTitle, group: "Paused", figure: runningText(says?.sec ?? 0)) { stop }
            } else if e.isOffTask {
                let front = app.tracker.front
                Strip(tone: .ink, title: "Off task", group: front.map { $0.host ?? appName($0.bundleID) },
                      figure: runningText(Int(app.now.timeIntervalSince(e.events.last { $0.type == .offtaskStart }?.at ?? app.now)))) {
                    Button("Back to \(e.lastOnTaskBundleID.map(appName) ?? "work")") { app.backToTask() }
                    stop
                }
            } else if timeIsUp(t, started: e.startedAt, now: app.now) {
                // The check-in (spec §5): the same three as the panel.
                Strip(tone: .signal, title: t.shownTitle, figure: runningText(says?.sec ?? 0, of: t)) {
                    Button("Done") { app.checkIn(.done, task: t.id) }.accessibilityLabel("Done, start what’s next")
                    Button("15 more") { app.checkIn(.more, task: t.id) }.accessibilityLabel("15 more minutes")
                    Button("Talk") { app.talkAbout(t.id) }.accessibilityLabel("Talk it through")
                }
            } else {
                Strip(tone: .signal, title: t.shownTitle, group: group, figure: runningText(says?.sec ?? 0, of: t)) {
                    Button("Break") { app.takeBreak() }
                    stop
                }
            }
        } else if let r = app.phone {
            let t = app.findTask(r.firstTaskID)
            Strip(tone: r.onBreak ? .grey : .signal, title: r.onBreak ? "On break" : t?.shownTitle ?? "Tracking",
                  group: "On your iPhone", figure: runningText(says?.sec ?? 0)) {
                Button("Continue here") { app.continueHere() }
                Button("Stop") { app.stopPhone() }.accessibilityLabel("Stop tracking")
            }
        } else {
            Strip(tone: .paper, title: "Not tracking") {
                Button("Start") { app.startUntitled() }.accessibilityLabel("Start without a task")
            }
        }
    }

    private var stop: some View { Button("Stop") { app.stop() }.accessibilityLabel("Stop tracking") }
}

/// Off task, in the panel and as the nudge.
struct OffTaskDial<More: View>: View {
    @Environment(AppState.self) private var app
    let size: CGFloat
    @ViewBuilder var more: More

    var body: some View {
        let front = app.tracker.front
        let start = app.tracker.engine?.events.last { $0.type == .offtaskStart }?.at ?? app.now
        Dial(tone: .ink, left: "Off task", right: front.map { $0.host ?? appName($0.bundleID) } ?? "",
             figure: runningText(Int(app.now.timeIntervalSince(start))),
             task: "This time doesn’t count for \(app.task?.shownTitle ?? "this task")", size: size) {
            Button("Back to \(app.tracker.engine?.lastOnTaskBundleID.map(appName) ?? "work")") { app.backToTask() }.buttonStyle(BlockStyle(filled: true))
            Button("It’s work") { app.allowCurrent() }.buttonStyle(BlockStyle(fills: false))
                .help("Adds \(front.map { $0.host ?? appName($0.bundleID) } ?? "this") to \(app.project?.name ?? "this group")’s list")
            more
        }
    }
}

extension OffTaskDial where More == EmptyView {
    init(size: CGFloat) { self.init(size: size) { EmptyView() } }
}
