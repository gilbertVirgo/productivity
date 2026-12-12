import SwiftUI
import SwiftData
import Core
import StintData

/// Day: the dial, the day line, then tasks grouped Next / Later / Done. The task being worked on is on the dial.
struct BoardView: View {
    @Binding var cover: Cover?
    let nav: NavRow
    let newProject: () -> Void
    let openForm: (TimeForm) -> Void
    @Environment(Pings.self) private var pings
    @Environment(PhoneSync.self) private var sync
    @Environment(\.verticalSizeClass) private var height
    @Query private var tasks: [TaskItem]
    @Query(filter: #Predicate<Project> { $0.archivedAt == nil }, sort: \Project.name) private var projects: [Project]
    @State private var showDone = false
    @State private var editing: TaskItem?
    @State private var editTitle = ""
    @State private var day = Date.now

    var body: some View {
        // Redraw at midnight so done tasks drop off. Not a TimelineView around the whole screen: with the dial's
        // 1s TimelineView inside it, every tick stalled the main thread ~0.75s and scrolling froze under the finger.
        let _ = day
        content(sync.board(tasks))
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in day = .now }
    }

    @ViewBuilder private func content(_ board: Board) -> some View {
        let dial = NowDial(tasks: tasks, project: projects.first { $0.id == sync.running?.projectID }, current: board.current,
                           compact: height == .compact, plan: { cover = .plan },
                           startedEarlier: { if let e = sync.earlier(at: .now) { openForm(.earlier(e.id)) } })
            .contextMenu { if let t = board.current { menu(t) } }
        Group {
            if height == .compact {
                HStack(spacing: 0) {
                    dial.frame(maxWidth: 360).overlay(alignment: .trailing) { Theme.ink.frame(width: 2).ignoresSafeArea() }
                    VStack(spacing: 0) { list(board); footer(board) }
                }
            } else {
                list(board)
                    .safeAreaInset(edge: .top, spacing: 0) { dial }
                    .safeAreaInset(edge: .bottom, spacing: 0) { footer(board) }
            }
        }
        .alert("Edit task", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { t in
            TextField("Task", text: $editTitle)
            Button("Save") { Board.retitle(t, editTitle, now: .now); sync.boardChanged() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func footer(_ board: Board) -> some View {
        VStack(spacing: 0) {
            QuickAddBar(projects: projects, defaultProjectID: board.current?.project?.id ?? sync.running?.projectID,
                        newProject: newProject, speak: { cover = .speak })
            Theme.line.frame(height: 1)
            nav.padding(.horizontal, -16)
        }
        .padding(.horizontal, 16)
        .background(Theme.paper.ignoresSafeArea())
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    private func list(_ board: Board) -> some View {
        let next = board.active.filter { $0.id != board.current?.id }
        return List {
            Group {
                dayLine.padding(.top, 12).padding(.bottom, 14)
                prompts
                if board.active.isEmpty && board.pending.isEmpty && board.doneToday.isEmpty {
                    Row(opens: true, thin: true) {
                        Text(projects.isEmpty ? "Add a project in Settings, then add your first task below."
                                              : "Add a task below. Tap a task to start working on it.")
                    }
                }
            }
            .plainRow()
            ForEach(Array(next.enumerated()), id: \.element.id) { i, t in task(t, i == 0 ? "Next" : "") }
                // The current task is always first in `active`, so the rest reorder among themselves.
                .onMove { Board.reorder(next, from: $0, to: $1, now: .now); sync.boardChanged() }
            ForEach(Array(board.pending.enumerated()), id: \.element.id) { i, t in task(t, i == 0 ? "Later" : "") }
                .onMove { Board.reorder(board.pending, from: $0, to: $1, now: .now); sync.boardChanged() }
            if !board.doneToday.isEmpty {
                Button { withAnimation(.easeOut(duration: 0.12)) { showDone.toggle() } } label: {
                    Row("Done \(board.doneToday.count)", opens: true, thin: true) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) { Text(showDone ? "Hide" : "Show"); Chevron.more(showDone, size: 17) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).plainRow()
                if showDone { ForEach(board.doneToday) { task($0, "") } }
            }
            // Stints opens from the day line.
            AddTimeRow(thin: true) { openForm(.add) }.disabled(projects.isEmpty).plainRow()
        }
        .listStyle(.plain)
        .listRowSpacing(0)
        .environment(\.defaultMinListRowHeight, 44)
        .scrollDismissesKeyboard(.immediately)
        .scrollContentBackground(.hidden)
        .background(Theme.paper)
        .refreshable { await sync.refresh() }
    }

    private var dayLine: some View {
        // Its own timer, so a tick redraws the line and never the list (see `body` above).
        TimelineView(.everyMinute) { tl in
            let now = max(tl.date, .now), r = sync.running
            PhoneDayLine(line: sync.dayLine(tasks, now: now), now: now,
                         running: r.map { !$0.onBreak && !$0.offTask && !$0.paused && !$0.isStale(at: now) } ?? false,
                         plan: sync.today.isPlanned ? { cover = .plan } : nil,
                         stints: projects.isEmpty ? nil : { openForm(.stints) })
        }
    }

    /// The plan, once tracking has taken the dial, and the one-time question about reminders.
    @ViewBuilder private var prompts: some View {
        if sync.today.asks, sync.running != nil {
            Row("Plan", opens: true, thin: true) { Text("What do you want to get done today?") }
            buttons { Button("Plan my day") { cover = .plan }; Button("Skip") { sync.setPlan { $0.skipped = true } } }
        } else if pings.shouldAsk, !sync.today.asks {
            // Its title on top and the words full width under it: too long for the label column.
            VStack(alignment: .leading, spacing: 4) {
                Text("Reminders").font(.stint(17, .bold)).accessibilityAddTraits(.isHeader)
                Text("On weekdays, Stint can remind you to plan your day at \(clock(.morning)) and to wind down at \(clock(.evening)). It also asks if you’re still working after 2 hours on your iPhone.")
                    .font(.stint(17)).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
            .overlay(alignment: .top) { Theme.line.frame(height: 1) }
            buttons { Button("Turn on") { Task { await pings.requestPermission() } }; Button("Not now") { pings.dismissAsk() } }
        }
    }

    private func clock(_ p: Ping) -> String { clockText(Calendar.current.startOfDay(for: .now).addingTimeInterval(Double(pings.minute(p)) * 60)) }

    private func buttons(@ViewBuilder _ b: () -> some View) -> some View {
        HStack(spacing: 8) { b() }.buttonStyle(BlockStyle(height: 44)).padding(.bottom, 14)
    }

    private func task(_ t: TaskItem, _ label: String) -> some View {
        Button { sync.tap(t) } label: { TaskRow(task: t, label: label).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .plainRow()
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if t.state != .done {
                    Button("Done") { Board.complete(t, now: .now); sync.boardChanged() }.tint(Theme.ink)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: t.state == .active) {
                if t.state == .active { Button("Later") { Board.toPending(t, now: .now); sync.boardChanged() }.tint(Theme.soft) }
                Button("Delete", role: .destructive) { Board.delete(t, now: .now); sync.boardChanged() }.tint(Theme.error)
            }
            .contextMenu { menu(t) }
            .accessibilityHint(t.state == .done ? "Reopens this task and starts it" : "Starts this task")
    }

    @ViewBuilder private func menu(_ t: TaskItem) -> some View {
        if t.state != .done { Button("Done", systemImage: "checkmark") { Board.complete(t, now: .now); sync.boardChanged() } }
        if t.state == .active { Button("Move to Later", systemImage: "arrow.down") { Board.toPending(t, now: .now); sync.boardChanged() } }
        Button("Edit task", systemImage: "pencil") { editTitle = t.title; editing = t }
        Menu("Change project", systemImage: "folder") {
            ForEach(projects) { p in
                Button(p.name) { Board.move(t, to: p, now: .now); sync.boardChanged() }.disabled(p.id == t.project?.id)
            }
        }
        Button("Delete", systemImage: "trash", role: .destructive) { Board.delete(t, now: .now); sync.boardChanged() }
    }
}

extension View {
    /// A list row that is only its own content: side margin 16, the app's lines instead of the system's.
    func plainRow() -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowBackground(Theme.paper).listRowSeparator(.hidden)
    }
}

struct TaskRow: View {
    let task: TaskItem
    let label: String
    var body: some View {
        let done = task.state == .done
        Row(label, opens: !label.isEmpty, thin: true) {
            Text(task.title).strikethrough(done).foregroundStyle(done ? Theme.soft : Theme.ink)
        } value: {
            Text(task.project?.menuTitle ?? "")
        }
        .accessibilityElement(children: .combine)
    }
}

/// Total and done, what's left of the day, then the line. The done count opens the plan's picture once there is a plan;
/// the line opens Stints, with a chevron at its end.
struct PhoneDayLine: View {
    let line: DayLine
    let now: Date
    let running: Bool
    let plan: (() -> Void)?
    let stints: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(spentText(line.focusedSec)).font(.stint(26, .bold)).lineLimit(1).minimumScaleFactor(0.5)
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 0) {
                    Group {
                        if let plan {
                            Button(action: plan) {
                                HStack(alignment: .firstTextBaseline, spacing: 4) { Text(doneText(line)); Chevron.opens(size: 17) }
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).accessibilityHint("Shows the picture of today’s plan")
                        } else { Text(doneText(line)) }
                    }
                    .font(.stint(17)).lineLimit(1).minimumScaleFactor(0.5)
                    Text(timeLeft(line, at: now)).font(.stint(15)).foregroundStyle(Theme.soft).lineLimit(1).minimumScaleFactor(0.5)
                }
            }
            Button { stints?() } label: {
                VStack(spacing: 4) {
                    HStack(alignment: .bottom, spacing: 6) { DayLineBar(line: line, running: running, outlined: false); Chevron.opens(size: 17).opacity(stints == nil ? 0.4 : 1) }
                    HStack { Text(clockText(line.from)); Spacer(minLength: 4); Text(clockText(line.to)) }
                        .font(.stint(15)).lineLimit(1).minimumScaleFactor(0.5).padding(.trailing, 16)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(stints == nil)
            .accessibilityLabel("Stints")
            .accessibilityHint("Shows today’s stints, to change their projects")
        }
        .foregroundStyle(Theme.ink)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Today: \(spentText(line.focusedSec)) focused, \(doneText(line)), \(timeLeft(line, at: now))")
    }
}

/// What's tracked right now, by the Mac or by this phone.
struct NowDial: View {
    let tasks: [TaskItem]
    let project: Project?
    let current: TaskItem?
    let compact: Bool
    let plan: () -> Void
    let startedEarlier: () -> Void
    @Environment(PhoneSync.self) private var sync

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let now = max(tl.date, .now)
            VStack(spacing: 0) {
                if let r = sync.running { running(r, now) } else { idle(now) }
            }
            .frame(maxHeight: compact ? .infinity : nil, alignment: .top)
            .background { ground(now).ignoresSafeArea(edges: compact ? .all : .top) }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1) // pinned: must leave room for the tasks
    }

    /// Under the status bar too. Off task the ground is dark: only iOS 26 and later turn the clock light over it.
    private func ground(_ now: Date) -> Color {
        guard let r = sync.running else { return Theme.paper }
        if r.isStale(at: now) || r.onBreak || r.paused { return Theme.grey }
        guard r.offTask else { return Theme.signal }
        if #available(iOS 26, *) { return Theme.ink } else { return Theme.paper }
    }

    @ViewBuilder private func running(_ r: RunningSession, _ now: Date) -> some View {
        let name = project?.name ?? "Tracking", says = sync.dial(at: now), focused = says?.sec ?? 0
        let big: CGFloat = compact ? 96 : focused >= 3600 ? 136 : 176
        let second: CGFloat = compact ? 96 : 132
        if r.isStale(at: now) {
            Dial(tone: .grey, left: name, right: "Last seen \(clockText(r.lastSeen))", figure: runningText(focused),
                 task: "Your Mac isn’t responding", note: sync.commandStatus, size: second) { takeOver(r); stop }
        } else if r.onBreak {
            let since = r.events.last { $0.type == .breakStart }?.at ?? now
            Dial(tone: .grey, left: "On break", right: "since \(clockText(since))", figure: runningText(Int(now.timeIntervalSince(since))),
                 task: "\(name) is waiting", note: sync.commandStatus, size: second) {
                Button("Resume") { send(.breakEnd) }.buttonStyle(BlockStyle(filled: true))
                stop
            }
        } else if r.paused {
            Dial(tone: .grey, left: name, right: "Paused", figure: runningText(focused),
                 task: "Away from your Mac", note: sync.commandStatus, size: second) { takeOver(r); stop }
        } else if r.offTask {
            let e = r.events.last { $0.type == .offtaskStart }
            Dial(tone: .ink, left: "Off task", right: e?.detail?["domain"] ?? "", figure: runningText(Int(now.timeIntervalSince(e?.at ?? now))),
                 task: "This time doesn’t count for \(name)", note: sync.commandStatus, size: second) { pause; stop }
        } else {
            Dial(tone: .signal, left: name, right: says?.since ?? "", figure: runningText(focused),
                 task: current?.title ?? "Tap a task to name this stint", note: sync.commandStatus,
                 onRight: sync.earlier(at: now) == nil ? nil : startedEarlier, size: big) {
                if let current {
                    Button("Done") { Board.complete(current, now: .now); sync.boardChanged() }.buttonStyle(BlockStyle(filled: true))
                }
                pause; stop
            }
        }
    }

    @ViewBuilder private func idle(_ now: Date) -> some View {
        let total = spentText(sync.dayLine(tasks, now: now).focusedSec)
        let date = now.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        if sync.today.asks {
            Dial(tone: .paper, left: "Not tracking", right: date, figure: total, task: "What do you want to get done today?",
                 note: sync.commandStatus, size: compact ? 96 : 132) {
                Button("Plan my day", action: plan).buttonStyle(BlockStyle(filled: true))
                Button("Skip") { sync.setPlan { $0.skipped = true } }.buttonStyle(BlockStyle())
            }
        } else {
            Dial(tone: .paper, left: "Not tracking", right: date, figure: total, task: "Tap a task to start", note: sync.commandStatus,
                 size: compact ? 96 : 124)
        }
    }

    private func takeOver(_ r: RunningSession) -> some View {
        Button("Track on iPhone") { send(.switchTo(projectID: r.projectID)) }.buttonStyle(BlockStyle(filled: true)).disabled(sync.waiting)
    }
    private var pause: some View { Button("Break") { send(.breakStart) }.buttonStyle(BlockStyle()).disabled(sync.waiting) }
    private var stop: some View {
        Button("Stop") { send(.stop) }.buttonStyle(BlockStyle()).disabled(sync.waiting).accessibilityLabel("Stop tracking")
    }
    private func send(_ c: SessionCommand) { Task { await sync.send(c) } }
}

/// Project, title field, then Speak (or Add while typing). Return adds to the top of Later.
struct QuickAddBar: View {
    let projects: [Project]
    let defaultProjectID: UUID?
    let newProject: () -> Void
    let speak: () -> Void
    @Environment(PhoneSync.self) private var sync
    @Environment(\.modelContext) private var ctx
    @State private var title = ""
    @State private var chosen: UUID?
    @FocusState private var focused: Bool

    private var project: Project? {
        projects.first { $0.id == chosen } ?? projects.first { $0.id == defaultProjectID } ?? projects.first
    }

    var body: some View {
        HStack(spacing: 0) {
            Menu {
                ForEach(projects) { p in
                    Button { chosen = p.id } label: {
                        if p.id == project?.id { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                    }
                }
                Divider()
                Button("New project", systemImage: "plus", action: newProject)
            } label: {
                // The chevron takes room from the name: it shrinks further so it doesn't cut off sooner than before.
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(project?.menuTitle ?? "Project").font(.stint(17, .semibold)).lineLimit(1).minimumScaleFactor(0.65)
                    Chevron.choice(size: 17)
                }
                .frame(width: Theme.labelWidth - 8, alignment: .leading).padding(.trailing, 8).frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Project for new task: \(project?.name ?? "none")")
            TextField("Add a task", text: $title, prompt: Text("Add a task").foregroundStyle(Theme.soft))
                .font(.stint(17)).focused($focused).submitLabel(.done).onSubmit(add).frame(minHeight: 52)
            if focused || !title.isEmpty {
                Button("Hide") { focused = false }.buttonStyle(WordStyle(weight: .regular)).padding(.leading, 12).opacity(focused ? 1 : 0).disabled(!focused)
            }
            Button(title.isEmpty ? "Speak" : "Add") { title.isEmpty ? speak() : add() }
                .buttonStyle(WordStyle()).padding(.leading, 12)
                .accessibilityLabel(title.isEmpty ? "Speak tasks" : "Add task")
                .disabled(project == nil && !title.isEmpty)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func add() {
        guard let p = project, Board.add(title: title, project: p, in: ctx, now: .now) != nil else { return }
        title = ""; chosen = nil
        sync.boardChanged()
        focused = true // keep the keyboard up for the next task
    }
}

/// Add time, Started earlier or Stints, as a sheet.
struct TimeSheet: View {
    let form: TimeForm
    let close: () -> Void
    @Environment(PhoneSync.self) private var sync
    @Query(sort: \Project.name) private var projects: [Project]
    /// Shown while the sheet slides away, once there is nothing to show.
    @State private var last: Earlier?

    var body: some View {
        let e = sync.earlier(at: .now).flatMap { form.stands($0) ? $0 : nil }
        ScrollView {
            switch form {
            case .add: AddTimeForm(sync, projects: projects, close: close)
            case .stints:
                StintsForm(projects: projects, rows: sync.stintRows, movable: sync.movable, move: sync.moveTime, name: projectName(in: projects),
                           close: close, dayShown: { sync.stintsDay = $0 })
            case .earlier: if let shown = e ?? last { StartedEarlierForm(sync, shown, projects: projects, close: close).disabled(e == nil) } // no touch, VoiceOver or keyboard while it slides away
            }
        }
        .onChange(of: e, initial: true) { if let e { last = e } }
        .background {
            // Its own timer, so a tick doesn't draw the form: only time tells that a Mac has gone quiet.
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                Color.clear.onChange(of: form.stands(sync.earlier(at: max(tl.date, .now))), initial: true) { _, stands in if !stands { close() } }
            }
        }
    }
}

private func projectName(in projects: [Project]) -> (UUID) -> String { { id in projects.first { $0.id == id }?.name ?? "Another project" } }

/// The forms as the phone fills them. `projects` is all of them, archived too: those still have a name.
extension AddTimeForm {
    init(_ sync: PhoneSync, projects: [Project], close: @escaping () -> Void) {
        self.init(projects: projects.filter { $0.archivedAt == nil }, trackedID: sync.running?.projectID, taken: { sync.taken(now: .now) },
                  added: { sync.addedRows }, name: projectName(in: projects), add: { sync.addTime($0, $1) }, remove: sync.removeAdded, close: close,
                  projectsOf: sync.addedProjects)
    }
}
extension StartedEarlierForm {
    init(_ sync: PhoneSync, _ e: Earlier, projects: [Project], close: @escaping () -> Void) {
        self.init(projectID: e.projectID, start: e.start, taken: { sync.taken(now: .now) }, name: projectName(in: projects), add: { sync.addTime($0, $1) }, close: close)
    }
}
