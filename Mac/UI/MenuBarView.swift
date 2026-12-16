import StintData
import SwiftUI
import SwiftData
import Core

struct MenuBarLabel: View {
    @Environment(AppState.self) private var app
    var body: some View {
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

/// Menu bar panel: the dial, the day line, the tasks, the add field.
struct MenuBarView: View {
    @Environment(AppState.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Query private var tasks: [TaskItem]
    @Query(filter: #Predicate<Project> { $0.archivedAt == nil }, sort: \Project.name) private var projects: [Project]
    @State private var listHeight: CGFloat = 120
    @State private var formHeight: CGFloat = 300
    @State private var form: TimeForm?
    @State private var speaking = false
    @State private var drawn = Date.now

    var body: some View {
        // Nothing read here changes every second: the dial does that alone. A save draws it: SwiftData tells every query.
        let _ = app.drew("screen")
        let board = Board.make(tasks: tasks, trackedTaskID: app.running?.firstTaskID, now: max(drawn, .now), calendar: PeriodCalendar(timeZone: .current))
        VStack(spacing: 0) {
            MacDial(current: board.current, projects: projects, size: 132) { form = app.earlier.map { .earlier($0.id) } }
            if app.automationDenied {
                Text("Website checks are off. Allow Stint to control Safari and Chrome in System Settings, Privacy & Security, Automation.")
                    .font(.stint(13)).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 12)
            }
            MacDayLine(tasks: tasks, drawn: drawn, stints: projects.isEmpty ? nil : { form = .stints }).padding(.horizontal, 16).padding(.vertical, 12)
            // The panel sizes to its content; a ScrollView has no ideal height, so measure what is in it and cap that.
            VStack(spacing: 0) {
                ScrollView {
                    MacTaskList(board: board, projects: projects) { form = .add }.padding(.horizontal, 16)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                .frame(height: min(300, max(36, listHeight)))
                Theme.line.frame(height: 1)
                HStack(spacing: 0) {
                    MacQuickAdd(projects: projects, defaultProjectID: board.current?.project?.id ?? app.runningGroupID) { form = nil; speaking = true }
                        .padding(.leading, 16)
                }
                .frame(height: 44)
            }
            .frame(height: form == nil && !speaking ? nil : 0, alignment: .top).clipped()
            .away(form != nil || speaking)
            // In place of the list: a sheet would close the panel.
            if let form {
                ScrollView {
                    MacTimeForm(form: form, projects: projects) { self.form = nil }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { formHeight = $0 }
                }
                .frame(height: min(420, max(36, formHeight)))
            } else if speaking {
                ScrollView {
                    MacSpeakForm(projects: projects) { speaking = false }.padding(.horizontal, 16)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { formHeight = $0 }
                }
                .frame(height: min(420, max(36, formHeight)))
            }
            Theme.line.frame(height: 1).padding(.horizontal, 16)
            HStack(spacing: 16) {
                Text(app.hotkeyUnavailable ? "Switch shortcut is taken by another app" : "Switch: ⌃⌥Space").font(.stint(13)).foregroundStyle(Theme.soft)
                Spacer()
                Button("Open Stint") { NSApp.activate(); openWindow(id: "main") }
                Button("Quit") { if app.isTracking { app.stop() }; NSApplication.shared.terminate(nil) }
            }
            .buttonStyle(WordStyle(size: 13)).padding(.horizontal, 16).frame(height: 40)
        }
        .frame(width: 400)
        .stintLook()
        .onAppear { app.now = Date(); drawn = app.now }
        .onChange(of: form) { _, f in if f != nil { speaking = false } }
        .onDisappear { form = nil; speaking = false } // the panel keeps its state while closed: the next time it opens, that would be out of date
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in drawn = .now }
    }
}

extension View {
    /// Covered by a form: out of sight and reach, but still there, with what was being typed in it.
    func away(_ on: Bool) -> some View { opacity(on ? 0 : 1).disabled(on).accessibilityHidden(on) }
}

/// The day line; it opens Stints. Its own timer, so a tick of the dial draws neither it nor the list.
struct MacDayLine: View {
    @Environment(AppState.self) private var app
    let tasks: [TaskItem]
    /// Drawn again when this changes.
    let drawn: Date
    let stints: (() -> Void)?
    var body: some View {
        TimelineView(.everyMinute) { tl in
            let _ = app.drew("line")
            let now = max(tl.date, drawn, .now)
            DayLineView(line: app.dayLine(tasks, now: now), now: now, running: app.isFocusing, stints: stints)
        }
    }
}

/// Add time, Started earlier or Stints, in place of the task list.
struct MacTimeForm: View {
    @Environment(AppState.self) private var app
    /// Archived ones too: a row's own group is named and offered (R8).
    @Query private var allProjects: [Project]
    let form: TimeForm
    let projects: [Project]
    let close: () -> Void
    var body: some View {
        let _ = app.drew("form")
        Group {
            switch form {
            case .add:
                AddTimeForm(projects: projects, trackedID: app.runningGroupID, taken: { app.taken(now: .now) }, added: { app.addedRows },
                            name: name, add: { app.addTime($0, $1) }, remove: app.removeAdded, close: close, projectsOf: app.addedProjects)
            case .stints:
                StintsForm(projects: allProjects, rows: app.stintRows, movable: app.movable, move: app.moveTime, name: name, close: close)
            case .earlier:
                if let e = app.earlier, form.stands(e) {
                    StartedEarlierForm(start: e.start, taken: { app.taken(now: .now) }, name: name, add: { app.addTime(e.projectID, $0, taskID: e.taskID) }, close: close)
                }
            }
        }
        .onChange(of: form.stands(app.earlier), initial: true) { _, stands in if !stands { close() } }
    }
    private func name(_ id: UUID) -> String { app.name(id) }
}

/// What's tracked right now, on this Mac.
struct MacDial: View {
    @Environment(AppState.self) private var app
    let current: TaskItem?
    let projects: [Project]
    let size: CGFloat
    /// Space for the window's own buttons.
    var top: CGFloat = 0
    let startedEarlier: () -> Void

    var body: some View {
        let _ = app.drew("dial")
        let tone: Color = app.phone.map { $0.onBreak ? Theme.grey : Theme.signal } ?? (app.task == nil ? Theme.paper : app.tracker.onBreak || app.isPaused ? Theme.grey
            : app.tracker.isOffTask ? Theme.ink : Theme.signal)
        dial.padding(.top, top).background(tone)
            .contextMenu { if let t = current { TaskMenu(task: t, projects: projects, edit: nil) } }
    }

    @ViewBuilder private var dial: some View {
        let says = app.dial
        if let t = app.task, let e = app.tracker.engine {
            let focused = says?.sec ?? 0, group = t.project?.name ?? WidgetSnapshot.noGroupName
            if e.onBreak {
                Dial(tone: .grey, left: "On break", right: "since \(clockText(app.now.addingTimeInterval(-Double(app.breakSec))))", figure: runningText(app.breakSec),
                     task: "\(t.shownTitle) is waiting", size: size) {
                    Button("Resume") { app.resume() }.buttonStyle(BlockStyle(filled: true))
                    stop
                }
            } else if app.isPaused {
                Dial(tone: .grey, left: group, right: "Paused", figure: runningText(focused), task: "Waiting for you to come back", size: size) { pause; stop }
            } else if e.isOffTask {
                OffTaskDial(size: size) { Button("Stop") { app.stop() }.buttonStyle(BlockStyle(fills: false)).accessibilityLabel("Stop tracking") }
            } else {
                Dial(tone: .signal, left: group, right: says?.since ?? "", figure: runningText(focused),
                     task: current?.shownTitle ?? t.shownTitle, onRight: onSince, size: size) {
                    if let current {
                        Button("Done") { Board.complete(current, now: .now); app.tasksChanged() }.buttonStyle(BlockStyle(filled: true))
                    }
                    pause; stop
                }
            }
        } else if let r = app.phone {
            let t = app.findTask(r.firstTaskID), name = t?.project?.name ?? (t == nil ? "Tracking" : WidgetSnapshot.noGroupName)
            let pause = r.events.last { $0.type == .breakStart }?.at ?? app.now
            Dial(tone: r.onBreak ? .grey : .signal, left: r.onBreak ? "On break" : name, right: r.onBreak ? "since \(clockText(pause))" : says?.since ?? "",
                 figure: runningText(r.onBreak ? Int(app.now.timeIntervalSince(pause)) : says?.sec ?? 0),
                 task: r.onBreak ? "\(t?.shownTitle ?? name) is waiting" : t?.shownTitle ?? "Click a task to name this stint",
                 note: "Recording on your iPhone", onRight: onSince, size: size) {
                Button("Continue here") { app.continueHere() }.buttonStyle(BlockStyle(filled: true))
                Button("Stop") { app.stopPhone() }.buttonStyle(BlockStyle()).accessibilityLabel("Stop tracking")
            }
        } else {
            Dial(tone: .paper, left: "Not tracking", right: Date.now.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)),
                 figure: spentText(app.todayStats().focusedSec), task: "Click a task to start, or start without one", size: size) {
                Button("Start") { app.startUntitled() }.buttonStyle(BlockStyle(filled: true)).accessibilityLabel("Start without a task")
            }
        }
    }

    private var onSince: (() -> Void)? { app.earlier == nil ? nil : startedEarlier }
    private var pause: some View { Button("Break") { app.takeBreak() }.buttonStyle(BlockStyle()) }
    private var stop: some View { Button("Stop") { app.stop() }.buttonStyle(BlockStyle()).accessibilityLabel("Stop tracking") }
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

/// Next, Later, Done. The current task is on the dial.
struct MacTaskList: View {
    @Environment(AppState.self) private var app
    let board: Board
    let projects: [Project]
    let addTime: () -> Void
    @State private var showDone = false

    var body: some View {
        let _ = app.drew("list")
        let next = board.active.filter { $0.id != board.current?.id }
        VStack(spacing: 0) {
            if board.active.isEmpty && board.pending.isEmpty && board.doneToday.isEmpty {
                Row(opens: true, thin: true) { Text("Add a task below. Click a task to work on it.") }
            }
            group("Next", next)
            group("Later", board.pending)
            if !board.doneToday.isEmpty {
                Button { showDone.toggle() } label: {
                    Row("Done \(board.doneToday.count)", opens: true, thin: true) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) { Text(showDone ? "Hide" : "Show"); Chevron.more(showDone) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showDone { group("", board.doneToday) }
            }
            // Stints opens from the day line.
            AddTimeRow(thin: true, open: addTime).disabled(projects.isEmpty)
        }
    }

    private func group(_ label: String, _ items: [TaskItem]) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { i, t in MacTaskRow(task: t, label: i == 0 ? label : "", projects: projects) }
    }
}

/// Click = current (and switch). Hover swaps the group for Done; right-click for the rest.
private struct MacTaskRow: View {
    @Environment(AppState.self) private var app
    let task: TaskItem
    let label: String
    let projects: [Project]
    @State private var hover = false
    @State private var editing = false
    @State private var title = ""
    @FocusState private var focused: Bool

    var body: some View {
        let done = task.state == .done
        Row(label, opens: !label.isEmpty, thin: true) {
            if editing {
                TextField("Task", text: $title).focused($focused)
                    .onSubmit { Board.retitle(task, title, now: .now); app.tasksChanged(); editing = false }
                    .onExitCommand { editing = false }
            } else {
                Text(task.shownTitle).strikethrough(done).foregroundStyle(done ? Theme.soft : Theme.ink).lineLimit(2)
                    .underline(hover && !done, color: Theme.ink)
            }
        } value: {
            // Both always laid out, one shown: the column keeps the wider one's width, so hover never rewraps the title.
            let doneShown = hover && !done && !editing
            ZStack(alignment: .trailing) {
                Text(task.project?.menuTitle ?? "").frame(minHeight: 20).opacity(doneShown ? 0 : 1)
                if !done {
                    Button("Done") { Board.complete(task, now: .now); app.tasksChanged() }
                        .buttonStyle(WordStyle(size: 13, height: 20)).accessibilityLabel("Mark \(task.shownTitle) done")
                        .opacity(doneShown ? 1 : 0).disabled(!doneShown).accessibilityHidden(!doneShown)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if !editing { app.tap(task) } }
        .onHover { hover = $0 }
        .contextMenu { TaskMenu(task: task, projects: projects) { title = task.title; editing = true; focused = true } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(task.shownTitle), \(task.project?.name ?? WidgetSnapshot.noGroupName)").accessibilityAddTraits(.isButton)
        .accessibilityAction { app.tap(task) }
    }
}

private struct TaskMenu: View {
    @Environment(AppState.self) private var app
    let task: TaskItem
    let projects: [Project]
    let edit: (() -> Void)?

    var body: some View {
        if task.state != .done { Button("Done") { Board.complete(task, now: .now); app.tasksChanged() } }
        if task.state == .active { Button("Move to Later") { Board.toPending(task, now: .now); app.tasksChanged() } }
        if let edit { Button("Edit task", action: edit) }
        Menu("Change group") {
            ForEach(projects) { p in
                Button(p.name) { Board.move(task, to: p, now: .now); app.tasksChanged() }.disabled(p.id == task.project?.id)
            }
            Button(WidgetSnapshot.noGroupName) { Board.move(task, to: nil, now: .now); app.tasksChanged() }.disabled(task.project == nil)
        }
        Divider()
        Button("Delete", role: .destructive) { Board.delete(task, now: .now); app.tasksChanged() }
    }
}

/// Group menu + field. Return or Add puts the task at the top of Later. A task needs no group.
/// With a speak action the row ends in the Speak key; once there is text, Add takes its place
/// and Speak shrinks to a mic square, so the reflex click at the end of the row adds.
struct MacQuickAdd: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var ctx
    let projects: [Project]
    let defaultProjectID: UUID?
    var speak: (() -> Void)? = nil
    @State private var title = ""
    @State private var chosen: UUID?

    /// `WidgetSnapshot.noGroup` when chosen.
    private var project: Project? { projects.first { $0.id == (chosen ?? defaultProjectID) } }

    var body: some View {
        HStack(spacing: 0) {
            Menu {
                ForEach(projects) { p in Button(p.name) { chosen = p.id } }
                Button(WidgetSnapshot.noGroupName) { chosen = WidgetSnapshot.noGroup }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(project?.menuTitle ?? WidgetSnapshot.noGroupName).font(.stint(15, .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    Chevron.choice()
                }
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .fixedSize().frame(minWidth: Theme.labelWidth - 12, alignment: .leading).padding(.trailing, 12)
            .disabled(projects.isEmpty)
            .accessibilityLabel("Group for new task: \(project?.name ?? "none")")
            TextField("Add a task", text: $title, prompt: Text("Add a task").foregroundStyle(Theme.soft))
                .font(.stint(15))
                .onSubmit(add)
            if typed {
                Button(action: add) { HStack(spacing: 6) { Text("Add"); Image(systemName: "return").accessibilityHidden(true) } }
                    .buttonStyle(WordStyle(size: 15)).padding(.leading, 16).padding(.trailing, speak == nil ? 0 : 16)
                    .accessibilityLabel("Add task")
            }
            if let speak {
                if typed {
                    Button(action: speak) {
                        Image(systemName: "mic.fill").font(.system(size: 15)).foregroundStyle(Theme.ink)
                            .frame(width: 44, height: 44)
                            .overlay(alignment: .leading) { Theme.ink.frame(width: 2) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Say what needs doing").accessibilityLabel("Speak")
                } else {
                    SpeakKey(action: speak)
                }
            }
        }
    }

    private var typed: Bool { !title.trimmingCharacters(in: .whitespaces).isEmpty }

    private func add() {
        guard Board.add(title: title, project: project, in: ctx, now: .now) != nil else { return }
        title = ""; chosen = nil
        app.tasksChanged()
    }
}
