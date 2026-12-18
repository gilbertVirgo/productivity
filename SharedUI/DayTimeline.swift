import SwiftUI
import SwiftData
import Core
import StintData

/// Read out by VoiceOver.
func speak(_ s: String) { AccessibilityNotification.Announcement(s).post() }

let cantSave = "Couldn’t save. Try again."

/// The working day (decision 38), in minutes from midnight. A day plan's own hours override it.
enum Workday {
    static let startKey = "workday.start", endKey = "workday.end"
    static var start: Int { UserDefaults.standard.object(forKey: startKey) as? Int ?? 9 * 60 }
    static var end: Int { UserDefaults.standard.object(forKey: endKey) as? Int ?? 17 * 60 }
    static var both: (start: Int, end: Int) { (start, end) }
    static func text(_ m: Int) -> String { clockText(Calendar.current.startOfDay(for: .now).addingTimeInterval(Double(m) * 60)) }
}

/// The running stint as the timeline draws it.
struct RunningBar: Equatable {
    var start: Date
    var taskID: UUID?
    var focusedSec: Int
    /// Its top edge can be dragged earlier (Started earlier): not on a break, nor while the Mac is quiet or being asked.
    var canStartEarlier: Bool
}

/// What the one screen needs from its app: AppState on the Mac, PhoneSync on the phone.
@MainActor protocol TimelineSource: AnyObject {
    var context: ModelContext { get }
    /// Finished stints and added time that started on `day`, with their events where they are known here. Read inside a view, it
    /// draws the view again when they change.
    func recorded(day: Date) -> [Recorded]
    /// What either device recorded: added time leaves it alone.
    func recordedSpans(now: Date) -> [DateInterval]
    func runningBar(at now: Date) -> RunningBar?
    /// Saves a gesture whole, then redraws and syncs. nil if it couldn't be saved; then nothing has changed.
    func save(_ f: (ModelContext) throws -> TimelineEdit) -> TimelineEdit?
    /// This week's focused time by group, "No group" last.
    func weekTotals(now: Date) -> [(name: String, sec: Int)]
    func tap(_ t: TaskItem)
    func stopRunning()
    /// Saves task edits made in `context` and syncs them.
    func tasksChanged()
    /// The day shown, for a phone that has to read the Mac's events for it.
    func show(day: Date?)
    var device: String { get }
    /// A planned break began or ended: the phone puts its own stint on break or back (the Mac follows them itself).
    func plannedBreak(_ e: Planned.BreakEdge)
}

extension TimelineSource {
    func show(day: Date?) {}
    func plannedBreak(_ e: Planned.BreakEdge) {}

    /// Today's plan, changed and saved: a block or break moved (`start`), resized (`minutes`) or taken off the day (nil).
    /// `id` is "task:<uuid>" or "break:<name>", as blocks and Not planned rows are dragged.
    func plan(_ id: String, at start: Date?, minutes: Int? = nil) {
        let ctx = context, day = Calendar.current.startOfDay(for: .now)
        if let t = plannedTask(ctx, id) {
            Planning.place(t, at: start, minutes: minutes, now: .now)
        } else if id.hasPrefix("break:") {
            let name = String(id.dropFirst(6))
            var p = Planning.plan(ctx, day: day, workday: Workday.both)
            guard let i = p.breaks.firstIndex(where: { $0.name == name }) else { return }
            if let start { p.breaks[i].start = Planned.minute(start); p.breaks[i].minutes = minutes ?? p.breaks[i].minutes } else { p.breaks.remove(at: i) }
            Planning.write(p, ctx, day: day, workday: Workday.both, now: .now)
        } else { return }
        tasksChanged()
    }

    /// A task put straight after what is already planned (decision 36): VoiceOver's way onto the day.
    func planNext(_ t: TaskItem) {
        let ctx = context, day = Calendar.current.startOfDay(for: .now), p = Planning.plan(ctx, day: day, workday: Workday.both)
        let next = p.applying([.place(task: t.id.uuidString, start: nil, minutes: nil)], from: Plan.firstStart(now: Planned.minute(.now), dayStart: p.start)) { _ in
            t.estimateMin ?? Planning.defaultMinutes
        }
        Planning.write(next, ctx, day: day, workday: Workday.both, now: .now)
        tasksChanged()
    }
}

@MainActor func plannedTask(_ ctx: ModelContext, _ id: String) -> TaskItem? {
    id.hasPrefix("task:") ? UUID(uuidString: String(id.dropFirst(5))).flatMap { Ledger.task(ctx, $0) } : nil
}

/// A planned task or break on today's timeline (spec §4.1). `id` as dragged: "task:<uuid>" or "break:<name>".
struct PlannedBlock: Identifiable, Equatable {
    var id: String, taskID: UUID?, title: String, start: Date, end: Date
}

/// A bar: credited rows of one task that touch, drawn as one.
struct DayBar: Identifiable, Equatable {
    var id: String, taskID: UUID?, projectID: UUID?, start: Date, end: Date, focusedSec: Int
    var part: Part
    var span: DateInterval { DateInterval(start: start, end: end) }
}

/// What a day shows.
struct DayModel {
    var bars: [DayBar] = [], hidden = 0, idle: [Timeline.Idle] = [], focusedSec = 0
    /// Today only: planned blocks and breaks, each planned task's length in minutes, and where the day ends.
    var planned: [PlannedBlock] = [], lengths: [UUID: Int] = [:], dayEnd: Date?

    @MainActor static func make(_ source: TimelineSource, day: Date, all: Bool) -> DayModel {
        let ctx = source.context, recorded = source.recorded(day: day), moves = Ledger.moves(ctx), group = Ledger.groups(ctx)
        let rows = Credit.rows(recorded.flatMap { Credit.parts($0, moves: moves, group: group) })
        var bars: [DayBar] = []
        for r in rows.sorted(by: { $0.start < $1.start }) {
            if let l = bars.last, l.taskID == r.taskID, l.projectID == r.projectID, abs(r.start.timeIntervalSince(l.end)) <= 1 {
                bars[bars.count - 1].end = max(l.end, r.end); bars[bars.count - 1].focusedSec += r.totals.focusedSec
                bars[bars.count - 1].part.end = max(l.end, r.end)
            } else {
                bars.append(DayBar(id: "\(r.sessionID)\(r.start.timeIntervalSince1970)", taskID: r.taskID, projectID: r.projectID,
                                   start: r.start, end: r.end, focusedSec: r.totals.focusedSec, part: r))
            }
        }
        let short = bars.filter { $0.end.timeIntervalSince($0.start) < 60 }
        var m = DayModel(bars: all ? bars : bars.filter { $0.end.timeIntervalSince($0.start) >= 60 }, hidden: all ? 0 : short.count,
                         idle: Timeline.idle(recorded, moves: moves), focusedSec: rows.reduce(0) { $0 + $1.totals.focusedSec })
        if Calendar.current.isDateInToday(day) {
            let p = Planning.plan(ctx, day: day, workday: Workday.both), at = { Planned.date($0, day: day) }
            let tasks = Dictionary(Planning.planned(ctx, day: day).map { ($0.id.uuidString, $0) }, uniquingKeysWith: { a, _ in a })
            m.planned = p.breaks.map { PlannedBlock(id: "break:\($0.name)", taskID: nil, title: $0.name, start: at($0.start), end: at($0.end)) }
                + p.blocks.compactMap { b in tasks[b.task].map { PlannedBlock(id: "task:\(b.task)", taskID: $0.id, title: $0.shownTitle, start: at(b.start), end: at(b.end)) } }
            m.lengths = Dictionary(p.blocks.compactMap { b in UUID(uuidString: b.task).map { ($0, b.minutes) } }, uniquingKeysWith: { a, _ in a })
            m.dayEnd = at(p.end)
        }
        return m
    }
}

/// What is selected on the timeline: a bar (found again by its task and a moment inside it), the running bar, an idle box,
/// or a block just drawn.
enum Selection: Equatable {
    case bar(task: UUID?, at: Date)
    case running
    case idle(Timeline.Idle)
    case block(task: UUID, span: DateInterval, edit: TimelineEdit)
    /// A planned block or break, by its drag id.
    case planned(String)
}

/// "17:04 of 27m" while a planned task runs (spec §4.1).
func runningText(_ sec: Int, of task: TaskItem?) -> String {
    guard let t = task, t.plannedAt != nil else { return runningText(sec) }
    return "\(runningText(sec)) of \(spentText((t.estimateMin ?? Planning.defaultMinutes) * 60))"
}

/// The running task's time is up: the strip offers Done, 15 more and Talk (spec §5). Not planned, its estimate counts from `started`.
func timeIsUp(_ t: TaskItem?, started: Date?, now: Date) -> Bool {
    guard let t else { return false }
    if let at = t.plannedAt { return at.addingTimeInterval(Double(t.estimateMin ?? Planning.defaultMinutes) * 60) <= now }
    guard let started, let m = t.estimateMin else { return false }
    return started.addingTimeInterval(Double(m) * 60) <= now
}

// MARK: the one screen

/// Header, strip, the day's timeline, Not planned and the Speak key (spec 2026-12-15 §3). The details panel takes the bottom on
/// the phone and is a popover beside the bar on the Mac.
struct DayScreen<Strip: View>: View {
    let source: TimelineSource
    let settings: () -> Void
    let openSpeak: () -> Void
    /// The conversation is open: the timeline shows where the day ends.
    var talking = false
    /// The phone's conversation, over the lower half.
    var panel: AnyView?
    /// The Mac: the week opens in its own window from the header, instead of sitting above the day.
    var week: (() -> Void)? = nil
    @ViewBuilder let strip: Strip
    @Query private var tasks: [TaskItem]
    @Query private var dayPlans: [DayPlanRecord] // redraws when a plan syncs in
    @Query(filter: #Predicate<Project> { $0.archivedAt == nil }, sort: \Project.name) private var projects: [Project]
    @State private var day = Calendar.current.startOfDay(for: .now)
    @State private var selection: Selection?
    @State private var edits: [TimelineEdit] = []
    @State private var squeeze: String?
    @State private var showAll = false
    @State private var openList = false
    @State private var notPlannedFrame: CGRect = .zero
    @State private var incoming: Incoming?
    @State private var failed = false
    @State private var fresh: String?
    @State private var holding = false
    #if os(macOS)
    private let scale: CGFloat = 68, pad: CGFloat = 24
    #else
    private let scale: CGFloat = 72, pad: CGFloat = 16
    #endif

    var body: some View {
        // Each part with its own minute timer: the strip's second timer then draws only the strip.
        VStack(spacing: 0) {
            TimelineView(.everyMinute) { tl in
                let now = max(tl.date, .now), days = Self.days(now: now), shown = self.shown(days)
                header(shown, days, total: DayModel.make(source, day: shown, all: true).focusedSec + (shown == days[0] ? source.runningBar(at: now)?.focusedSec ?? 0 : 0))
            }
            strip
            TimelineView(.everyMinute) { tl in
                let now = max(tl.date, .now), days = Self.days(now: now), shown = self.shown(days)
                let model = DayModel.make(source, day: shown, all: showAll)
                let run = shown == days[0] ? source.runningBar(at: now) : nil
                VStack(spacing: 0) {
                    timeline(model, run, shown, today: shown == days[0], now: now)
                    #if os(iOS)
                    if let panel { panel.containerRelativeFrame(.vertical) { h, _ in h / 2 } }
                    else if let s = selection { details(s, model: model, run: run, now: now) } else { bottom }
                    #else
                    bottom
                    #endif
                }
                .onChange(of: shown, initial: true) { _, d in source.show(day: d); selection = nil }
                #if os(macOS)
                .background {
                    Group {
                        Button("") { step(-1, days) }.keyboardShortcut(.leftArrow, modifiers: [])
                        Button("") { step(1, days) }.keyboardShortcut(.rightArrow, modifiers: [])
                    }.opacity(0).accessibilityHidden(true)
                }
                #endif
            }
        }
        .background(Theme.paper)
        .onDisappear { source.show(day: nil) }
        .task { await followPlan() }
    }

    /// Every 15 s: missed blocks go back to Not planned (decision 21) and planned breaks start and end.
    private func followPlan() async {
        var last = Date.now
        while !Task.isCancelled {
            let now = Date.now, ctx = source.context
            if Planning.clearMissed(ctx, running: source.runningBar(at: now)?.taskID, now: now) { source.tasksChanged() }
            let breaks = (Planning.record(ctx, day: now)?.breaks ?? []).map { (start: $0.start, minutes: $0.minutes) }
            if let e = Planned.breakEdge(breaks, after: last, now: now) { source.plannedBreak(e) }
            last = now
            try? await Task.sleep(for: .seconds(15))
        }
    }

    private func shown(_ days: [Date]) -> Date { days.contains(day) ? day : days[0] }

    // MARK: parts

    private func timeline(_ model: DayModel, _ run: RunningBar?, _ shown: Date, today: Bool, now: Date) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    // Above the day: pulling down shows it.
                    if week == nil {
                        WeekTotals(rows: source.weekTotals(now: now), now: now).padding(.horizontal, pad).padding(.top, 12).padding(.bottom, 24)
                    }
                    DayTimeline(model: model, running: run, day: shown, now: today ? now : nil, scale: scale, name: name,
                                selection: $selection, squeeze: $squeeze, resize: resize, earlier: earlier, addBlock: addBlock,
                                plan: { source.plan($0, at: $1, minutes: $2) }, addPlanned: addPlanned, dayEnds: talking, popover: macPopover,
                                notPlanned: notPlannedFrame, hold: $holding, incoming: $incoming)
                        .padding(.horizontal, pad).padding(.vertical, 12)
                    if model.hidden > 0 {
                        HStack(spacing: 4) {
                            Text(model.hidden == 1 ? "1 start under a minute isn’t shown." : "\(model.hidden) starts under a minute aren’t shown.")
                            Button("Show") { showAll = true }.buttonStyle(WordStyle(size: 15))
                        }
                        .font(.stint(15)).foregroundStyle(Theme.soft).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, pad)
                    }
                }
            }
            .scrollDisabled(holding)
            .onAppear { scroll.scrollTo(DayTimeline.anchor, anchor: .center) }
            .onChange(of: shown) { scroll.scrollTo(DayTimeline.anchor, anchor: .center) }
            #if os(iOS)
            .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { v in
                guard selection == nil, abs(v.translation.width) > 80, abs(v.translation.width) > 2 * abs(v.translation.height) else { return }
                step(v.translation.width < 0 ? 1 : -1, Self.days(now: now))
            })
            #endif
        }
    }

    private func header(_ shown: Date, _ days: [Date], total: Int) -> some View {
        HStack(spacing: 12) {
            // The Day menu stays for VoiceOver; swiping (Mac: arrows) changes the day too.
            Menu {
                Picker("Day", selection: Binding(get: { shown }, set: { day = $0 })) {
                    ForEach(days, id: \.self) { Text(Self.title($0, in: days)).tag($0) }
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 4) { Text(Self.title(shown, in: days)).font(.stint(21, .bold)); Chevron.choice(size: 17) }
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Day: \(Self.title(shown, in: days))")
            Spacer()
            Text(spentText(total)).font(.stint(17, .semibold)).accessibilityLabel("\(spentText(total)) on this day")
            if let week {
                Button(action: week) { HStack(alignment: .firstTextBaseline, spacing: 4) { Text("Week").font(.stint(17)); Chevron.opens(size: 15) } }
                    .buttonStyle(.plain).frame(minHeight: 44).contentShape(Rectangle()).padding(.leading, 12)
                    .accessibilityLabel("Week").accessibilityHint("Opens this week's time by group")
            }
            Button(action: settings) { Image(systemName: "gearshape").font(.system(size: 20)) }
                .buttonStyle(.plain).frame(width: 44, height: 44).contentShape(Rectangle()).accessibilityLabel("Settings")
        }
        .padding(.leading, pad).padding(.trailing, pad - 12).frame(height: 52)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var bottom: some View {
        let board = Board.make(tasks: tasks, trackedTaskID: source.runningBar(at: .now)?.taskID, now: .now, calendar: PeriodCalendar(timeZone: .current))
        let open = (board.active + board.pending).filter { $0.id != board.current?.id && $0.plannedAt == nil }
        return VStack(spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.12)) { openList.toggle() } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) { Text("Not planned").font(.stint(17, .semibold)); Text("\(open.count)"); Chevron.more(openList) }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).overlay(alignment: .top) { Theme.line.frame(height: 1) }
            .accessibilityLabel("Not planned, \(open.count) tasks").accessibilityHint(openList ? "Hides them" : "Shows them")
            if openList {
                ScrollView { VStack(spacing: 0) { ForEach(open) { NotPlannedRow(task: $0, source: source, incoming: $incoming) } } }.frame(maxHeight: 220)
            }
            SpeakKey(height: 56, action: openSpeak).padding(.vertical, 8)
        }
        .padding(.horizontal, pad)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { notPlannedFrame = $0 }
        // A block dragged here goes back to Not planned.
        .dropDestination(for: String.self) { ids, _ in ids.forEach { source.plan($0, at: nil) }; return !ids.isEmpty }
    }

    private func details(_ s: Selection, model: DayModel, run: RunningBar?, now: Date) -> some View {
        DetailsPanel(source: source, selection: s, model: model, running: run, now: now, projects: projects, squeeze: squeeze,
                     canUndo: !edits.isEmpty, failed: failed, delete: { delete(s, model) }, undo: undo, count: countIt,
                     edited: { keep($0) }, close: { selection = nil; failed = false }, fresh: s == .planned(fresh ?? ""))
            .id(key(s))
    }

    /// The Mac's details beside the bar. The phone shows them inline instead: a popover there would be a blank sheet.
    private var macPopover: ((Selection, DayModel, RunningBar?, Date) -> AnyView)? {
        #if os(macOS)
        { s, model, run, now in AnyView(details(s, model: model, run: run, now: now).frame(width: 360).padding(.vertical, 8).stintFont()) }
        #else
        nil
        #endif
    }

    /// Selecting another bar starts its panel afresh.
    private func key(_ s: Selection) -> String {
        switch s {
        case let .bar(t, at): "\(t?.uuidString ?? "")\(at.timeIntervalSince1970)"
        case .running: "running"
        case let .idle(i): "idle\(i.span.start.timeIntervalSince1970)"
        case let .block(t, _, _): t.uuidString
        case let .planned(id): id
        }
    }

    private func name(_ task: UUID?, _ group: UUID?) -> String {
        Ledger.task(source.context, task)?.shownTitle ?? group.flatMap { id in projects.first { $0.id == id }?.name } ?? "Untitled"
    }

    private func step(_ by: Int, _ days: [Date]) {
        guard let i = days.firstIndex(of: shown(days)) else { return }
        let j = i - by // newest first
        if days.indices.contains(j) { day = days[j]; selection = nil }
    }

    // MARK: saving

    @discardableResult
    private func keep(_ e: TimelineEdit?) -> Bool {
        guard let e else { failed = true; speak(cantSave); return false }
        failed = false
        if !(e.moves.isEmpty && e.added.isEmpty) { edits.append(e) }
        return true
    }

    private func resize(_ b: DayBar, _ to: DateInterval) {
        let spans = source.recordedSpans(now: .now)
        if keep(source.save { try Ledger.resize($0, from: b.span, to: to, taskID: b.taskID, recorded: spans, device: source.device, now: .now) }) {
            #if os(macOS)
            selection = .bar(task: b.taskID, at: to.start + to.duration / 2)
            #endif
        }
    }

    private func earlier(_ start: Date, _ run: RunningBar) {
        guard let task = run.taskID, start < run.start else { return }
        let spans = source.recordedSpans(now: .now)
        keep(source.save { try Ledger.claim($0, [DateInterval(start: start, end: run.start)], taskID: task, recorded: spans, device: source.device, now: .now) })
    }

    private func addBlock(_ span: DateInterval, shown: [DateInterval]) {
        let spans = source.recordedSpans(now: .now)
        var made: (task: UUID, edit: TimelineEdit)?
        guard source.save({ ctx in
            made = try Ledger.addBlock(ctx, span, recorded: spans, shown: shown, device: source.device, now: .now)
            return made?.edit ?? TimelineEdit()
        }) != nil else { failed = true; speak(cantSave); return }
        if let made { edits.append(made.edit); selection = .block(task: made.task, span: span, edit: made.edit) }
    }

    /// Long press on future time: a new task planned there, named in the details panel.
    private func addPlanned(_ span: DateInterval) {
        let t = TaskItem(title: "", now: .now)
        source.context.insert(t)
        Planning.place(t, at: span.start, minutes: Int(span.duration / 60), now: .now)
        source.tasksChanged()
        fresh = "task:\(t.id.uuidString)"
        selection = .planned(fresh!)
    }

    private func delete(_ s: Selection, _ model: DayModel) {
        switch s {
        case let .planned(id):
            if let t = plannedTask(source.context, id) { Board.delete(t, now: .now); source.tasksChanged() } else { source.plan(id, at: nil) }
            selection = nil
        case let .bar(t, at):
            guard let b = model.bars.first(where: { $0.taskID == t && $0.start <= at && $0.end >= at }) else { return }
            if keep(source.save { try Ledger.remove($0, [b.span], device: source.device, now: .now) }) { selection = nil; speak("Deleted. Undo brings it back.") }
        case let .block(_, _, e):
            if source.save({ try Ledger.undo($0, e, device: source.device, now: .now); return TimelineEdit() }) != nil { edits.removeAll { $0 == e } }
            selection = nil
        case .running, .idle: break
        }
    }

    private func countIt(_ i: Timeline.Idle) {
        if keep(source.save { try Ledger.countIt($0, i.span, device: source.device, now: .now) }) { selection = nil }
    }

    private func undo() {
        guard let e = edits.popLast() else { return }
        if source.save({ try Ledger.undo($0, e, device: source.device, now: .now); return TimelineEdit() }) == nil { edits.append(e); failed = true; speak(cantSave) }
        else if case .block(_, _, let made) = selection, made == e { selection = nil }
    }

    // MARK: days

    /// Today and the 6 days before it, by where each starts. Not always 00:00: clocks can change at midnight.
    static func days(now: Date, cal: Calendar = .current) -> [Date] {
        let today = cal.startOfDay(for: now)
        return (0...6).compactMap { cal.date(byAdding: .day, value: -$0, to: today + 12 * 3600).map(cal.startOfDay) }
    }

    static func title(_ d: Date, in days: [Date]) -> String {
        d == days[0] ? "Today" : d == days[1] ? "Yesterday" : d.formatted(.dateTime.weekday().day().month())
    }
}

extension View {
    func stintFont() -> some View { font(.stint()).foregroundStyle(Theme.ink).tint(Theme.ink) }
}

// MARK: the timeline

/// The day downward: hours in the 92 pt column, bars of past work in ink named by task, the running stint in yellow, the now
/// line, idle boxes, and today's planned blocks (white, outlined) and breaks (grey). Tap a bar or block to select it; drag
/// its handles to stretch or shrink it; drag a block to move it, or onto Not planned. Press and hold empty time (Mac: drag
/// across it) to add a block: past time records one, future time plans a new task.
struct DayTimeline: View {
    static let anchor = "now"
    let model: DayModel
    let running: RunningBar?
    let day: Date
    /// nil on a past day.
    let now: Date?
    let scale: CGFloat
    let name: (UUID?, UUID?) -> String
    var interactive = true
    @Binding var selection: Selection?
    @Binding var squeeze: String?
    var resize: (DayBar, DateInterval) -> Void = { _, _ in }
    var earlier: (Date, RunningBar) -> Void = { _, _ in }
    /// Past time, and the bars drawn there.
    var addBlock: (DateInterval, [DateInterval]) -> Void = { _, _ in }
    /// Moves (start), resizes (minutes) or unplans (nil) a planned block or break by its id.
    var plan: (String, Date?, Int?) -> Void = { _, _, _ in }
    var addPlanned: (DateInterval) -> Void = { _ in }
    /// Draws where the day ends (while talking).
    var dayEnds = false
    /// The Mac's details, beside the selected bar.
    var popover: ((Selection, DayModel, RunningBar?, Date) -> AnyView)? = nil
    /// Only the hours around now (the Mac's menu bar panel).
    var around: TimeInterval? = nil
    /// The phone: Not planned, in global space. A lifted block let go there goes back to it.
    var notPlanned: CGRect = .zero
    /// The phone: a press has lifted something, so the screen stops scrolling under the finger.
    var hold: Binding<Bool> = .constant(false)
    /// The Mac: a Not planned task dragged onto the day. It slides in the column as a block and lands where let go.
    var incoming: Binding<Incoming?> = .constant(nil)
    @State private var column: CGRect = .zero
    /// The phone: the press and hold under way, on a bar or block (its id) or on empty time (""), and where it began.
    @State private var press: Press?
    private struct Press: Equatable { var id: String, from: CGPoint }
    @State private var drag: Drag?
    /// The phone: what a long press lifted, like Calendar's: its handles show and it can be dragged. Tapping elsewhere sets it down.
    @State private var lifted: Lifted?
    private enum Lifted: Equatable { case bar(task: UUID?, at: Date), id(String) }
    /// Edges, moves and new blocks land on the step (or on a neighbour's edge): 5 minutes on the Mac, the quarter hour on the phone.
    #if os(macOS)
    private static let step: TimeInterval = 300
    #else
    private static let step: TimeInterval = 900
    #endif
    @State private var phantom: DateInterval?
    @State private var resizing: Resizing?
    @State private var unfolded = false

    private struct Drag { var id: String, edge: Timeline.Edge, from: [Timeline.Bar], bars: [Timeline.Bar] }
    private struct Resizing { var id: String, start: Date, end: Date }
    private static let runningID = "running"

    /// What is drawn: the working day, widened to the hour for anything outside it; on the phone, from the running stint's
    /// hour until unfolded.
    private var range: DateInterval { let f = full; return fold.map { DateInterval(start: $0, end: f.end) } ?? f }

    /// iPhone: time before the running stint folds into "Earlier today" (spec §4.1). The Mac shows the whole day.
    private var fold: Date? {
        #if os(iOS)
        guard !unfolded, around == nil, now != nil, let running else { return nil }
        let h = Calendar.current.dateInterval(of: .hour, for: running.start)!.start
        return h > full.start ? h : nil
        #else
        return nil
        #endif
    }

    /// Where planning can start: the next 5 minutes, today only.
    private var planFrom: Date? { now.map { Planned.date(Plan.firstStart(now: Planned.minute($0), dayStart: 0), day: day) } }

    private var full: DateInterval {
        let c = Calendar.current, d = c.dateInterval(of: .day, for: day)!
        if let around, let now { let h = c.dateInterval(of: .hour, for: now)!.start; return DateInterval(start: max(d.start, h - around / 2), end: min(d.end, h + around / 2)) }
        var lo = d.start.addingTimeInterval(Double(Workday.start) * 60), hi = d.start.addingTimeInterval(Double(Workday.end) * 60)
        let edges = model.bars.flatMap { [$0.start, $0.end] } + model.idle.flatMap { [$0.span.start, $0.span.end] } + model.planned.flatMap { [$0.start, $0.end] }
            + [running?.start, now, dayEnds ? model.dayEnd : nil].compactMap { $0 }
        if let e = edges.min(), e < lo { lo = c.dateInterval(of: .hour, for: e)!.start }
        if let e = edges.max(), e > hi { hi = c.dateInterval(of: .hour, for: e)!.end }
        return DateInterval(start: max(d.start, lo), end: min(d.end, hi))
    }

    private func y(_ d: Date) -> CGFloat { CGFloat(d.timeIntervalSince(range.start) / 3600) * scale }
    private func time(_ y: CGFloat) -> Date { range.start.addingTimeInterval(Double(y / scale) * 3600) }

    var body: some View {
        let r = range, height = y(r.end)
        VStack(spacing: 0) {
        if let fold { earlier(fold) }
        HStack(alignment: .top, spacing: 0) {
            hours(r).frame(width: Theme.labelWidth, height: height, alignment: .topLeading)
            ZStack(alignment: .topLeading) {
                ForEach(hourMarks(r), id: \.self) { h in Theme.line.frame(height: 1).offset(y: y(h)) }
                background(height)
                ForEach(model.idle.filter { $0.span.start >= r.start }, id: \.span.start) { idleBox($0) }
                ForEach(shownBars) { bar($0) }
                ForEach(model.planned.filter { $0.taskID == nil || $0.taskID != running?.taskID }) { plannedBox($0) }
                if let running, let now { runningBar(running, now) }
                if let running, let now, let end = plannedEnd(running), end > now {
                    // Where the running task was planned to end.
                    Rectangle().strokeBorder(Theme.ink, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                        .frame(maxWidth: .infinity, minHeight: y(end) - y(now), maxHeight: y(end) - y(now)).offset(y: y(now))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                if dayEnds, let e = model.dayEnd { dayEnd(e) }
                if let phantom { phantomBox(phantom) }
                if let i = incoming.wrappedValue, let g = ghost(i) { ghostBox(i, g) }
                if let now { Theme.ink.frame(height: 2).padding(.leading, -8).offset(y: y(now) - 1).allowsHitTesting(false) }
                // What the screen scrolls to: now, or a past day's first bar.
                Color.clear.frame(width: 1, height: 1).id(Self.anchor).position(x: 0, y: y(now ?? model.bars.first?.start ?? r.start)).allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
            // Only some hours shown: blocks reaching past them (a lunch break before) would draw over the panel's header and Speak.
            .modifier(Apply { if around == nil { $0 } else { $0.mask { Rectangle().padding(.leading, -8) } } })
            .coordinateSpace(name: "timeline")
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { column = $0 }
            .dropDestination(for: String.self) { ids, at in
                // A block or a Not planned task, its middle where it was let go, never before now.
                guard interactive, let id = ids.first, let from = planFrom else { return false }
                let half = (model.planned.first { $0.id == id }.map { $0.end.timeIntervalSince($0.start) } ?? 1800) / 2
                plan(id, max(from, Timeline.snap(time(at.y).addingTimeInterval(-half), to: [], reach: 0, step: Self.step)), nil)
                return true
            }
        }
        .frame(height: height)
        }
        .onChange(of: drag?.bars) { squeeze = drag.flatMap(words) }
        .onChange(of: press) { hold.wrappedValue = press != nil }
        .onChange(of: incoming.wrappedValue) { _, i in
            guard let i, i.ended else { return }
            if let g = ghost(i) { plan(i.id, g.start, nil) }
            incoming.wrappedValue = nil
        }
    }

    private func earlier(_ fold: Date) -> some View {
        let sec = model.bars.filter { $0.start < fold }.reduce(0) { $0 + $1.focusedSec }
        return Button { unfolded = true } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) { Text("Earlier today, \(spentText(sec))"); Chevron.more(false) }
                .font(.stint(15)).foregroundStyle(Theme.soft).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.leading, Theme.labelWidth).accessibilityHint("Shows the rest of the day")
    }

    private func dayEnd(_ e: Date) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            HLine().stroke(Theme.ink, style: StrokeStyle(lineWidth: 2, dash: [6, 4])).frame(height: 2)
            Text("Day ends").font(.stint(13)).foregroundStyle(Theme.soft)
        }
        .padding(.leading, -8).offset(y: y(e) - 1).allowsHitTesting(false)
        .accessibilityElement(children: .ignore).accessibilityLabel("Day ends at \(clockText(e))")
    }

    /// Where the running task was planned to end, cut short where the next planned block starts so the two never overlap.
    private func plannedEnd(_ r: RunningBar) -> Date? {
        guard let end = r.taskID.flatMap({ model.lengths[$0] }).map({ r.start.addingTimeInterval(Double($0) * 60) }) else { return nil }
        let next = model.planned.filter { $0.taskID == nil || $0.taskID != r.taskID }.filter { $0.end > (now ?? r.start) }.map(\.start).min()
        return next.map { min(end, max($0, now ?? $0)) } ?? end
    }

    // MARK: drawing

    private func hourMarks(_ r: DateInterval) -> [Date] {
        var out: [Date] = [], h = Calendar.current.dateInterval(of: .hour, for: r.start)!.start
        while h <= r.end { if h >= r.start { out.append(h) }; h += 3600 }
        return out
    }

    private func hours(_ r: DateInterval) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(hourMarks(r), id: \.self) { h in
                // The now label takes the place of an hour it would cover.
                if now.map({ abs($0.timeIntervalSince(h)) * Double(scale) / 3600 > 18 }) ?? true {
                    Text(clockText(h)).font(.stint(15)).foregroundStyle(Theme.soft).offset(y: y(h) - 9)
                }
            }
            if let now { Text(clockText(now)).font(.stint(15, .bold)).offset(y: y(now) - 9) }
        }
        .accessibilityHidden(true)
    }

    private var shownBars: [DayBar] {
        var bars = model.bars
        if let drag { bars = bars.compactMap { b in drag.bars.first { $0.id == b.id }.map { var b = b; b.start = $0.start; b.end = $0.end; return b } } }
        guard let fold else { return bars }
        return bars.filter { $0.end > fold }.map { var b = $0; b.start = max(b.start, fold); return b }
    }

    private func selected(_ b: DayBar) -> Bool {
        switch selection {
        case let .bar(t, at)?: return t == b.taskID && b.start <= at && b.end >= at
        case let .block(t, span, _)?: return t == b.taskID && b.start < span.end && b.end > span.start
        default: return false
        }
    }

    private func isLifted(_ b: DayBar) -> Bool {
        if case let .bar(t, at)? = lifted { return t == b.taskID && b.start <= at && b.end >= at }
        return false
    }

    /// The handles: on the phone once lifted (a long press; a tap opens the details instead), on the Mac once selected.
    private func handles(_ id: String, lifted up: Bool, selected: Bool) -> Bool {
        #if os(iOS)
        up || drag?.id == id || resizing?.id == id
        #else
        selected || drag?.id == id
        #endif
    }

    /// The phone: a long press lifts it, and the same press can drag it on; lifted, it drags straight away.
    @ViewBuilder private func liftable<V: View>(_ v: V, id: String, as l: @escaping () -> Lifted) -> some View {
        #if os(iOS)
        let up = lifted == l()
        let slide = DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { d in moved(id, by: d.translation.height) }
            .onEnded { d in letGo(id, at: d.location) }
        v.gesture(slide, including: up ? .all : .subviews).holdDrag { phase, _, at in
            switch phase {
            case .began:
                guard lifted != l() else { return } // lifted already: the slide drags it
                press = Press(id: id, from: at); lifted = l(); selection = nil
            case .changed:
                if let p = press, p.id == id { moved(id, by: at.y - p.from.y) }
            case .ended, .cancelled:
                guard press?.id == id else { return }
                press = nil; letGo(id, at: at)
            }
        }
        #else
        // The Mac, like Calendar: click and drag moves it straight away; a click still opens the details.
        if interactive {
            v.gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { d in moved(id, by: d.translation.height) }
                .onEnded { d in letGo(id, at: d.location) })
        } else { v }
        #endif
    }

    /// The Mac, like Calendar: the top and bottom few points of a block drag its edges, with the resize cursor. No selecting first.
    @ViewBuilder private func edges(_ id: String, top: Bool = true, bottom: Bool = true, height h: CGFloat) -> some View {
        #if os(macOS)
        if interactive {
            let t = min(6, h / 3)
            VStack(spacing: 0) {
                if top { edgeZone(id, .start).frame(height: t) }
                Spacer(minLength: 0)
                if bottom { edgeZone(id, .end).frame(height: t) }
            }
        }
        #endif
    }

    #if os(macOS)
    private func edgeZone(_ id: String, _ edge: Timeline.Edge) -> some View {
        Color.clear.contentShape(Rectangle())
            .onContinuousHover { phase in if case .active = phase { NSCursor.resizeUpDown.set() } else { NSCursor.arrow.set() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("timeline"))
                .onChanged { v in NSCursor.resizeUpDown.set(); dragged(id, edge, v.location.y) }
                .onEnded { _ in dropped(); NSCursor.arrow.set() })
            .accessibilityHidden(true) // VoiceOver adjusts edges with the handles
    }
    #endif

    private func bar(_ b: DayBar) -> some View {
        let h = max(2, y(b.end) - y(b.start)), on = handles(b.id, lifted: isLifted(b), selected: selected(b))
        return HStack(alignment: .firstTextBaseline) {
            if h >= 14 { Text(name(b.taskID, b.projectID)).font(.stint(h < 30 ? 13 : 15, .semibold)).lineLimit(1); Spacer(minLength: 4); Text(spentText(b.focusedSec)).font(.stint(h < 30 ? 13 : 15)) }
        }
        .padding(.horizontal, 8).padding(.top, h < 30 ? 0 : 4)
        .frame(maxWidth: .infinity, minHeight: h, maxHeight: h, alignment: h < 30 ? .leading : .topLeading)
        .foregroundStyle(Theme.paper).background(Theme.ink).clipped()
        .overlay(alignment: .top) { Theme.paper.frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { if interactive { lifted = nil; selection = .bar(task: b.taskID, at: mid(b.span)) } }
        .overlay { edges(b.id, height: h) }
        .overlay { if on { selectedFrame(top: true, bottom: true, id: b.id, height: h) } }
        .popover(isPresented: popoverShown(selected(b))) { if let s = selection, let p = popover { p(s, model, running, now ?? .now) } }
        .modifier(Apply { liftable($0, id: b.id, as: { .bar(task: b.taskID, at: mid(b.span)) }) })
        .offset(y: y(b.start))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name(b.taskID, b.projectID)), \(clockText(b.start)) to \(clockText(b.end)), \(spentText(b.focusedSec))")
        .accessibilityAddTraits(.isButton)
        // Selected, above breaks and blocks drawn later, so both handles can be reached.
        .zIndex(on ? 1 : 0)
    }

    private func runningBar(_ r: RunningBar, _ now: Date) -> some View {
        let start = drag?.id == Self.runningID ? drag!.bars.first { $0.id == Self.runningID }!.start : r.start
        // At least 12 pt, ending at now, so a new stint reads as yellow, not as a line.
        let h = max(12, y(now) - y(start)), on = handles(Self.runningID, lifted: lifted == .id(Self.runningID), selected: selection == .running)
        return HStack(alignment: .firstTextBaseline) {
            if h >= 14 { Text(runningName(r)).font(.stint(13, .semibold)).lineLimit(1); Spacer(minLength: 4); Text(runningText(r.focusedSec)).font(.stint(13)) }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: h, maxHeight: h, alignment: .leading)
        .background(Theme.signal).overlay(Rectangle().strokeBorder(Theme.ink, lineWidth: 2)).clipped()
        .contentShape(Rectangle())
        .onTapGesture { if interactive { lifted = nil; selection = .running } }
        .overlay { if r.canStartEarlier { edges(Self.runningID, bottom: false, height: h) } }
        .overlay { if on, r.canStartEarlier { selectedFrame(top: true, bottom: false, id: Self.runningID, height: h) } }
        .popover(isPresented: popoverShown(selection == .running)) { if let p = popover { p(.running, model, running, now) } }
        .modifier(Apply { liftable($0, id: Self.runningID, as: { .id(Self.runningID) }) })
        .offset(y: y(now) - h)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(runningName(r)), since \(clockText(r.start)), running")
        .accessibilityAddTraits(.isButton)
    }

    private func runningName(_ r: RunningBar) -> String { name(r.taskID, nil) }

    /// A planned task, white with a 2 pt outline, or a break, grey. Where the running bar overlaps it, it takes the right half.
    private func plannedBox(_ b: PlannedBlock) -> some View {
        let r = resizing?.id == b.id ? resizing : nil, start = r?.start ?? b.start, end = r?.end ?? b.end
        let h = max(12, y(end) - y(start)), on = handles(b.id, lifted: lifted == .id(b.id), selected: selection == .planned(b.id))
        let half = running.map { run in now.map { start < $0 && end > run.start } ?? false } ?? false
        let box = HStack(alignment: .firstTextBaseline) {
            if h >= 14 {
                Text(b.title).font(.stint(h < 30 ? 13 : 15, .semibold)).lineLimit(1); Spacer(minLength: 4)
                Text(spentText(Int(end.timeIntervalSince(start)))).font(.stint(h < 30 ? 13 : 15))
            }
        }
        .padding(.horizontal, 8).padding(.top, h < 30 ? 0 : 4)
        .frame(maxWidth: .infinity, minHeight: h, maxHeight: h, alignment: h < 30 ? .leading : .topLeading)
        .foregroundStyle(Theme.ink).background(b.taskID == nil ? Theme.grey : Theme.paper)
        .overlay { if b.taskID != nil { Rectangle().strokeBorder(Theme.ink, lineWidth: 2) } }
        .clipped().contentShape(Rectangle())
        .onTapGesture { if interactive { lifted = nil; selection = .planned(b.id) } }
        .modifier(Apply { liftable($0, id: b.id, as: { .id(b.id) }) })
        .overlay { edges(b.id, height: h) }
        .overlay { if on { selectedFrame(top: true, bottom: true, id: b.id, height: h) } }
        .popover(isPresented: popoverShown(selection == .planned(b.id))) { if let p = popover { p(.planned(b.id), model, running, now ?? .now) } }
        // Its own height: the clear half would otherwise fill the column and push the block down.
        return HStack(spacing: 0) { if half { Color.clear.frame(maxWidth: .infinity) }; box.frame(maxWidth: .infinity) }.frame(height: h)
            .offset(y: y(start))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(b.title), \(b.taskID == nil ? "break, " : "planned, ")\(clockText(start)) to \(clockText(end))")
            .accessibilityAddTraits(.isButton)
            .zIndex(on ? 1 : 0)
    }

    private func idleBox(_ i: Timeline.Idle) -> some View {
        let h = max(4, y(i.span.end) - y(i.span.start)), words = "\(i.asleep ? "Your Mac was asleep" : "Idle on your Mac"), \(spentText(Int(i.span.duration)))"
        return VStack(alignment: .leading, spacing: 0) {
            if h >= 40 {
                Text(words).font(.stint(13))
                Text("Count it").font(.stint(13, .semibold)).underline()
            }
        }
        .padding(.horizontal, 8).padding(.top, 4)
        .frame(maxWidth: .infinity, minHeight: h, maxHeight: h, alignment: .topLeading)
        .background(selection == .idle(i) ? Theme.grey : Theme.paper)
        .overlay(Rectangle().strokeBorder(Theme.ink, style: StrokeStyle(lineWidth: 2, dash: [4, 3])))
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture { if interactive { selection = .idle(i) } }
        .popover(isPresented: popoverShown(selection == .idle(i))) { if let p = popover { p(.idle(i), model, running, now ?? .now) } }
        .offset(y: y(i.span.start))
        .accessibilityElement(children: .ignore).accessibilityLabel(words).accessibilityAddTraits(.isButton)
        .accessibilityHint("Shows Count it")
    }

    private func phantomBox(_ p: DateInterval) -> some View {
        Text("\(clockText(p.start)) to \(clockText(p.end))").font(.stint(15, .semibold)).padding(.horizontal, 8).padding(.top, 6)
            .frame(maxWidth: .infinity, minHeight: y(p.end) - y(p.start), maxHeight: y(p.end) - y(p.start), alignment: .topLeading)
            .background(Theme.grey).overlay(Rectangle().strokeBorder(Theme.ink, style: StrokeStyle(lineWidth: 2, dash: [4, 3])))
            .padding(.leading, 8).offset(y: y(p.start)).allowsHitTesting(false)
    }

    /// The 2 pt outline and square handles of a selected bar; each handle drags its edge.
    private func selectedFrame(top: Bool, bottom: Bool, id: String, height: CGFloat) -> some View {
        Rectangle().strokeBorder(Theme.ink, lineWidth: 2).padding(-4).allowsHitTesting(false)
            .overlay(alignment: .top) { if top { handle(id, .start).offset(y: -22) } }
            .overlay(alignment: .bottom) { if bottom { handle(id, .end).offset(y: 22) } }
    }

    private func handle(_ id: String, _ edge: Timeline.Edge) -> some View {
        Rectangle().fill(Theme.paper).overlay(Rectangle().strokeBorder(Theme.ink, lineWidth: 2)).frame(width: 12, height: 12)
            .frame(width: 44, height: 44).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("timeline"))
                .onChanged { v in dragged(id, edge, v.location.y) }
                .onEnded { _ in dropped() })
            .accessibilityLabel(edge == .start ? "Move start" : "Move end")
            .accessibilityAdjustableAction { dir in nudge(id, edge, dir == .increment ? Self.step : -Self.step) }
    }

    // MARK: gestures

    private var asBars: [Timeline.Bar] {
        model.bars.map { Timeline.Bar(id: $0.id, start: $0.start, end: $0.end) }
            + [running.map { Timeline.Bar(id: Self.runningID, start: $0.start, end: now ?? $0.start) }].compactMap { $0 }
    }

    private func bounds(for id: String) -> DateInterval {
        let d = Calendar.current.dateInterval(of: .day, for: day)!
        // A finished bar stops at the running one: moves never touch a running stint.
        let end = id == Self.runningID ? (running?.start ?? d.end) : running?.start ?? min(d.end, now ?? d.end)
        return DateInterval(start: d.start, end: max(d.start, end))
    }

    private func dragged(_ id: String, _ edge: Timeline.Edge, _ at: CGFloat) {
        if let b = model.planned.first(where: { $0.id == id }) {
            // A block's edges change its start and length, 5 minutes at least, never before now.
            let t = Timeline.snap(time(at), to: [], reach: 0, step: Self.step)
            var r = resizing ?? Resizing(id: id, start: b.start, end: b.end)
            if edge == .start { r.start = min(max(t, planFrom ?? t), r.end - Self.step) } else { r.end = max(t, r.start + Self.step) }
            resizing = r
            return
        }
        var d = drag ?? Drag(id: id, edge: edge, from: asBars, bars: asBars)
        let others = d.from.filter { $0.id != id }.flatMap { [$0.start, $0.end] } + [now].compactMap { $0 }
        let t = Timeline.snap(time(at), to: others, reach: Double(10 / scale) * 3600, step: Self.step)
        d.bars = Timeline.push(d.from, id: id, edge: edge, to: t, bounds: bounds(for: id))
        drag = d
    }

    /// The phone: a lifted bar or block dragged `dy` points, both edges together. A bar pushes its neighbours as an edge does;
    /// a block never goes before now; the running bar stays put.
    private func moved(_ id: String, by dy: CGFloat) {
        let shift = Double(dy / scale) * 3600
        if let b = model.planned.first(where: { $0.id == id }) {
            let len = b.end.timeIntervalSince(b.start)
            var s = Timeline.snap(b.start.addingTimeInterval(shift), to: [], reach: 0, step: Self.step)
            if let from = planFrom { s = max(s, from) }
            resizing = Resizing(id: id, start: s, end: s + len)
            return
        }
        guard id != Self.runningID else { return }
        var d = drag ?? Drag(id: id, edge: .start, from: asBars, bars: asBars)
        guard let b = d.from.first(where: { $0.id == id }) else { return }
        let others = d.from.filter { $0.id != id }.flatMap { [$0.start, $0.end] }
        let s = Timeline.snap(b.start.addingTimeInterval(shift), to: others, reach: Double(10 / scale) * 3600, step: Self.step)
        d.bars = Timeline.move(d.from, id: id, to: s, bounds: bounds(for: id))
        drag = d
    }

    /// Let go after moving: a block over Not planned goes back to it; otherwise it's set where it is, and stays lifted.
    private func letGo(_ id: String, at p: CGPoint) {
        if model.planned.contains(where: { $0.id == id }), notPlanned.contains(p) { resizing = nil; lifted = nil; plan(id, nil, nil); return }
        dropped()
    }

    private func dropped() {
        if let r = resizing { resizing = nil; plan(r.id, r.start, Int(r.end.timeIntervalSince(r.start) / 60)); return }
        guard let d = drag else { return }
        drag = nil; squeeze = nil
        guard let after = d.bars.first(where: { $0.id == d.id }), let before = d.from.first(where: { $0.id == d.id }), after != before else { return }
        // Still lifted where it now is.
        if case let .bar(t, _)? = lifted { lifted = .bar(task: t, at: mid(DateInterval(start: after.start, end: after.end))) }
        if d.id == Self.runningID { if let running { earlier(after.start, running) }; return }
        guard let b = model.bars.first(where: { $0.id == d.id }) else { return }
        resize(b, DateInterval(start: after.start, end: after.end))
    }

    /// VoiceOver: 15 minutes a step.
    private func nudge(_ id: String, _ edge: Timeline.Edge, _ by: TimeInterval) {
        guard let b = asBars.first(where: { $0.id == id }) ?? model.planned.first(where: { $0.id == id }).map({ Timeline.Bar(id: id, start: $0.start, end: $0.end) })
        else { return }
        dragged(id, edge, y((edge == .start ? b.start : b.end).addingTimeInterval(by)))
        dropped()
    }

    /// "Inbox will be deleted. Undo brings it back." or "Inbox shrinks to 3m".
    private func words(_ d: Drag) -> String? {
        let names = Dictionary(model.bars.map { ($0.id, name($0.taskID, $0.projectID)) }, uniquingKeysWith: { a, _ in a })
        let gone = d.from.filter { b in b.id != d.id && !d.bars.contains { $0.id == b.id } }.compactMap { names[$0.id] }
        if !gone.isEmpty { return "\(gone.joined(separator: ", ")) will be deleted. Undo brings it back." }
        let shrunk = d.bars.filter { a in a.id != d.id && d.from.contains { $0.id == a.id && $0 != a } }
        return shrunk.isEmpty ? nil : shrunk.map { "\(names[$0.id] ?? "") shrinks to \(spentText(Int($0.end.timeIntervalSince($0.start))))" }.joined(separator: ", ")
    }

    /// Empty time takes a press and hold (Mac: a drag across it): past time records a block, future time plans a task.
    @ViewBuilder private func background(_ height: CGFloat) -> some View {
        let area = Color.clear.frame(maxWidth: .infinity, minHeight: height, maxHeight: height).contentShape(Rectangle())
            .onTapGesture { selection = nil; lifted = nil }
        if !interactive { area } else {
            #if os(macOS)
            area.gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("timeline"))
                .onChanged { v in draw(from: v.startLocation.y, to: v.location.y) }
                .onEnded { _ in commit() })
            #else
            area.holdDrag { phase, at, global in
                switch phase {
                case .began: press = Press(id: "", from: global); draw(at: at.y)
                case .changed: if press?.id == "" { draw(at: at.y) }
                case .ended: if press?.id == "" { press = nil; commit() }
                case .cancelled: if press?.id == "" { press = nil; phantom = nil }
                }
            }
            #endif
        }
    }

    private var pastEnd: Date { min(running?.start ?? .distantFuture, now ?? Calendar.current.dateInterval(of: .day, for: day)!.end) }

    /// The phone: a 30 minute block under the finger, on the quarter hour.
    private func draw(at y: CGFloat) {
        let start = Timeline.snap(time(y - scale / 4), to: [], reach: 0, step: Self.step)
        if start < pastEnd { phantom = DateInterval(start: max(range.start, start), end: min(pastEnd, start + 1800)) }
        else if let from = planFrom, start >= from - Self.step { let s = max(start, from); phantom = DateInterval(start: s, end: s + 1800) }
        else { phantom = nil }
    }

    /// The Mac: from where the drag began to where it is, in quarter hours.
    private func draw(from a: CGFloat, to b: CGFloat) {
        let s = Timeline.snap(time(min(a, b)), to: [], reach: 0, step: Self.step), e = Timeline.snap(time(max(a, b)), to: [], reach: 0, step: Self.step)
        if s < pastEnd { phantom = DateInterval(start: max(range.start, s), end: max(min(pastEnd, e), min(pastEnd, s + Self.step))) }
        else if let from = planFrom, s >= from - Self.step { let s = max(s, from); phantom = DateInterval(start: s, end: max(e, s + Self.step)) }
        else { phantom = nil }
    }

    private func commit() {
        defer { phantom = nil }
        guard let p = phantom, p.duration >= 60 else { return }
        if let from = planFrom, p.start >= from { addPlanned(p) } else { addBlock(p, model.bars.map(\.span)) }
    }

    /// Where a dragged Not planned task would land: its top under the pointer's step, never before now. Off the column, nowhere.
    private func ghost(_ i: Incoming) -> DateInterval? {
        guard interactive, let from = planFrom, column.contains(i.at), notPlanned == .zero || i.at.y < notPlanned.minY else { return nil }
        let s = max(from, Timeline.snap(time(i.at.y - column.minY), to: [], reach: 0, step: Self.step))
        return DateInterval(start: s, end: s + Double(i.minutes) * 60)
    }

    private func ghostBox(_ i: Incoming, _ g: DateInterval) -> some View {
        let h = max(12, y(g.end) - y(g.start))
        return HStack(alignment: .firstTextBaseline) {
            Text(i.title).font(.stint(15, .semibold)).lineLimit(1); Spacer(minLength: 4); Text(clockText(g.start)).font(.stint(15))
        }
        .padding(.horizontal, 8).padding(.top, h < 30 ? 0 : 4)
        .frame(maxWidth: .infinity, minHeight: h, maxHeight: h, alignment: h < 30 ? .leading : .topLeading)
        .foregroundStyle(Theme.ink).background(Theme.paper).overlay(Rectangle().strokeBorder(Theme.ink, lineWidth: 2)).clipped()
        .offset(y: y(g.start)).allowsHitTesting(false).accessibilityHidden(true).zIndex(2)
    }

    private func popoverShown(_ on: Bool) -> Binding<Bool> {
        Binding(get: { popover != nil && on && drag == nil }, set: { if !$0, on { selection = nil } })
    }

    private func mid(_ s: DateInterval) -> Date { s.start + s.duration / 2 }
}

private struct HLine: Shape {
    func path(in r: CGRect) -> Path { Path { $0.move(to: CGPoint(x: r.minX, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX, y: r.midY)) } }
}

// MARK: the details panel

/// Name, Group, Time, then Delete, Undo and Done (decision 50). The running bar has Stop in place of Delete; an idle box has
/// Count it.
struct DetailsPanel: View {
    let source: TimelineSource
    let selection: Selection
    let model: DayModel
    let running: RunningBar?
    let now: Date
    let projects: [Project]
    let squeeze: String?
    let canUndo: Bool
    let failed: Bool
    let delete: () -> Void
    let undo: () -> Void
    let count: (Timeline.Idle) -> Void
    let edited: (TimelineEdit?) -> Bool
    let close: () -> Void
    /// A planned task just made by long press: Done without a name takes it away again.
    var fresh = false
    @State private var title: String?
    @FocusState private var naming: Bool

    private var bar: DayBar? {
        if case let .bar(t, at) = selection { return model.bars.first { $0.taskID == t && $0.start <= at && $0.end >= at } }
        return nil
    }
    private var taskID: UUID? {
        switch selection {
        case .bar: bar?.taskID
        case .running: running?.taskID
        case let .block(t, _, _): t
        case let .planned(id): id.hasPrefix("task:") ? UUID(uuidString: String(id.dropFirst(5))) : nil
        case .idle: nil
        }
    }
    private var task: TaskItem? { Ledger.task(source.context, taskID) }

    var body: some View {
        VStack(spacing: 0) {
            if case let .idle(i) = selection { idle(i) }
            else if case let .planned(id) = selection, !id.hasPrefix("task:") { breakRows(String(id.dropFirst(6))) }
            else { rows }
            if failed { Text(cantSave).font(.stint(15)).foregroundStyle(Theme.error).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .padding(.horizontal, 16)
        .background(Theme.paper)
        .overlay(alignment: .top) { Rule() }
        .onAppear { if case .block = selection { naming = true } else if fresh { naming = true } }
        .onDisappear(perform: rename)
    }

    @ViewBuilder private var rows: some View {
        let shownTitle = task?.title ?? ""
        Row("Task", opens: true, bold: false) {
            TextField("Name", text: Binding(get: { title ?? shownTitle }, set: { title = $0 }), prompt: Text("Untitled").foregroundStyle(Theme.soft))
                .font(.stint(17, .semibold)).focused($naming).onSubmit(rename).submitLabel(.done)
                .accessibilityLabel("Name")
        }
        Row("Group") {
            Menu {
                ForEach(projects) { p in Button(p.name) { regroup(p) } }
                Button(WidgetSnapshot.noGroupName) { regroup(nil) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(groupName).lineLimit(1); Chevron.choice()
                }
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Group: \(groupName)")
        }
        Row("Time") { Text(squeeze ?? timeText).fixedSize(horizontal: false, vertical: true) }
        HStack(spacing: 16) {
            if selection == .running {
                Button("Stop") { stop() }.buttonStyle(WordStyle())
            } else {
                if case .planned = selection, let t = task {
                    Button("Start") { naming = false; rename(); close(); source.tap(t) }.buttonStyle(WordStyle())
                }
                Button("Delete") { naming = false; title = nil; delete() }.buttonStyle(WordStyle(color: Theme.error))
            }
            if canUndo { Button("Undo", action: undo).buttonStyle(WordStyle()) }
            Spacer()
            Button("Done") { naming = false; done() }.buttonStyle(WordStyle()).keyboardShortcut(.defaultAction)
        }
        .padding(.leading, Theme.labelWidth)
    }

    private func breakRows(_ name: String) -> some View {
        VStack(spacing: 0) {
            Row("Break", opens: true, bold: false) { Text(name) }
            Row("Time") { Text(timeText) }
            HStack(spacing: 16) {
                Button("Delete", action: delete).buttonStyle(WordStyle(color: Theme.error))
                Spacer()
                Button("Done", action: close).buttonStyle(WordStyle()).keyboardShortcut(.defaultAction)
            }
            .padding(.leading, Theme.labelWidth)
        }
    }

    private func idle(_ i: Timeline.Idle) -> some View {
        VStack(spacing: 0) {
            Row(i.asleep ? "Asleep" : "Idle", opens: true, bold: false) {
                Text("\(i.asleep ? "Your Mac was asleep" : "Idle on your Mac"), \(clockText(i.span.start)) to \(clockText(i.span.end)), \(spentText(Int(i.span.duration)))")
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 16) {
                Button("Count it") { count(i) }.buttonStyle(WordStyle()).accessibilityHint("Counts this time as focused")
                if canUndo { Button("Undo", action: undo).buttonStyle(WordStyle()) }
                Spacer()
                Button("Done", action: close).buttonStyle(WordStyle()).keyboardShortcut(.defaultAction)
            }
            .padding(.leading, Theme.labelWidth)
        }
    }

    private var groupName: String {
        if let task { return task.project?.name ?? WidgetSnapshot.noGroupName }
        return bar?.projectID.flatMap { id in projects.first { $0.id == id }?.name } ?? WidgetSnapshot.noGroupName
    }

    private var timeText: String {
        switch selection {
        case .running: running.map { "Since \(clockText($0.start)), \(runningText($0.focusedSec))" } ?? ""
        case let .block(_, s, _): "\(clockText(s.start)) to \(clockText(s.end)), \(spentText(Int(s.duration)))"
        case let .planned(id): model.planned.first { $0.id == id }.map { "\(clockText($0.start)) to \(clockText($0.end)), \(spentText(Int($0.end.timeIntervalSince($0.start))))" } ?? ""
        default: bar.map { "\(clockText($0.start)) to \(clockText($0.end)), \(spentText($0.focusedSec))" } ?? ""
        }
    }

    /// Renaming a bar renames its task; a bar with no task gets one (decision 4).
    private func rename() {
        guard let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, t != task?.title else { return }
        title = nil
        withTask { Board.retitle($0, t, now: .now) }
    }

    private func regroup(_ p: Project?) { withTask { Board.move($0, to: p, now: .now) } }

    /// In the screen's own context, as every task edit is: a bar with no task gets one first.
    private func withTask(_ change: (TaskItem) -> Void) {
        let ctx = source.context
        var t = task
        if t == nil, let b = bar {
            do { let made = try Ledger.taskFor(ctx, bar: b.part, device: source.device, now: .now); t = made.task; _ = edited(made.edit) }
            catch { ctx.rollback(); _ = edited(nil); return }
        }
        guard let t else { return }
        change(t)
        source.tasksChanged()
    }

    /// Done on a block still without a name takes it away again (spec §3).
    private func done() {
        rename()
        if case .block = selection, (task?.title ?? "").isEmpty { delete() }
        else if fresh, (task?.title ?? "").isEmpty { delete() }
        else { close() }
    }

    private func stop() { close(); source.stopRunning() }
}

// MARK: the rest of the screen

/// The strip in place of the dial (decision 55): task, group, running time, and what can be done.
struct Strip<Actions: View>: View {
    enum Tone { case signal, grey, ink, paper }
    let tone: Tone
    let title: String
    var group: String?
    var figure: String?
    var onTitle: (() -> Void)?
    @ViewBuilder var actions: Actions

    var body: some View {
        let ground: Color = switch tone { case .signal: Theme.signal; case .grey: Theme.grey; case .ink: Theme.ink; case .paper: Theme.paper }
        let ink = tone == .ink ? Theme.signal : Theme.ink
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                if let onTitle { Button(action: onTitle) { Text(title) }.buttonStyle(.plain).accessibilityHint("Shows its details") } else { Text(title) }
            }
            .font(.stint(17, .semibold)).lineLimit(1)
            if let group { Text(group).font(.stint(15)).lineLimit(1) }
            Spacer(minLength: 8)
            if let figure { Text(figure).font(.stint(17, .semibold)).monospacedDigit().lineLimit(1).layoutPriority(1) }
            HStack(spacing: 12) { actions }.buttonStyle(WordStyle(color: ink)).layoutPriority(1)
        }
        .padding(.horizontal, 16).frame(minHeight: 44)
        .foregroundStyle(ink).background(ground)
        .overlay(alignment: .bottom) { if tone == .paper { Theme.line.frame(height: 1) } }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .contain)
    }
}

/// Pulled down above the day: this week's time by group (decision 51).
struct WeekTotals: View {
    let rows: [(name: String, sec: Int)]
    let now: Date
    var body: some View {
        let week = PeriodCalendar(timeZone: .current).weekInterval(containing: now)
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("This week").font(.stint(17, .bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(week.start.formatted(.dateTime.day())) to \(week.end.addingTimeInterval(-1).formatted(.dateTime.day().month(.abbreviated)))")
                    .font(.stint(15)).foregroundStyle(Theme.soft)
            }
            .padding(.bottom, 8).overlay(alignment: .bottom) { Rule() }
            ForEach(rows, id: \.name) { r in Row(r.name, bold: false) { Text(spentText(r.sec)).frame(maxWidth: .infinity, alignment: .trailing) } }
            Row("Total", bold: true) { Text(spentText(rows.reduce(0) { $0 + $1.sec })).font(.stint(17, .bold)).frame(maxWidth: .infinity, alignment: .trailing) }
        }
    }
}

/// The Mac: a Not planned task being dragged, where the pointer is (global), and whether it was let go.
struct Incoming: Equatable { var id: String, title: String, minutes: Int, at: CGPoint, ended: Bool }

/// An open task under the day: tap starts it; its grip drags it onto the day.
private struct NotPlannedRow: View {
    let task: TaskItem
    let source: TimelineSource
    @Binding var incoming: Incoming?
    var body: some View {
        HStack(spacing: 0) {
            Canvas { ctx, size in
                // The six-dot grip.
                for i in 0..<6 {
                    let x = size.width / 2 + (i % 2 == 0 ? -3.5 : 3.5), y = size.height / 2 + CGFloat(i / 2 - 1) * 7
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 1.75, y: y - 1.75, width: 3.5, height: 3.5)), with: .color(Theme.soft))
                }
            }
                .frame(width: 44, height: 44).contentShape(Rectangle()).padding(.leading, -14)
                .modifier(Apply { grip($0) })
                .accessibilityLabel("Drag onto the day")
                .accessibilityAction(named: "Plan next") { source.planNext(task) }
            row
        }
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    /// The Mac: the task slides as a block in the day's column, not as a floating picture. The phone: a system drag.
    @ViewBuilder private func grip<V: View>(_ v: V) -> some View {
        #if os(macOS)
        let at = { (p: CGPoint, ended: Bool) in
            Incoming(id: "task:\(task.id.uuidString)", title: task.shownTitle, minutes: task.estimateMin ?? Planning.defaultMinutes, at: p, ended: ended)
        }
        v.gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { incoming = at($0.location, false) }
            .onEnded { incoming = at($0.location, true) })
        #else
        v.draggable("task:\(task.id.uuidString)") { Text(task.shownTitle).font(.stint(15, .semibold)).padding(8).background(Theme.paper) }
        #endif
    }

    private var row: some View {
        Button { source.tap(task) } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(task.shownTitle).lineLimit(2)
                Spacer()
                Text(task.project?.menuTitle ?? "").font(.stint(15)).foregroundStyle(Theme.soft).lineLimit(1)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Done") { Board.complete(task, now: .now); source.tasksChanged() }
            Button("Delete", role: .destructive) { Board.delete(task, now: .now); source.tasksChanged() }
        }
        .accessibilityHint("Starts this task")
    }
}

/// The wide Speak key across the bottom (decision 54).
struct SpeakKey: View {
    var width: CGFloat? = nil
    var height: CGFloat = 56
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) { Image(systemName: "mic.fill").accessibilityHidden(true); Text("Speak") }
                .font(.stint(17, .semibold)).foregroundStyle(Theme.paper)
                .frame(maxWidth: width == nil ? .infinity : nil).frame(width: width, height: height).background(Theme.ink).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityHint("Plans the day by talking")
    }
}

/// Applies a view builder as a modifier, to keep one chain.
private struct Apply<Out: View>: ViewModifier {
    let f: (AnyView) -> Out
    init(@ViewBuilder _ f: @escaping (AnyView) -> Out) { self.f = f }
    func body(content: Content) -> some View { f(AnyView(content)) }
}

#if os(iOS)
enum HoldPhase { case began, changed, ended, cancelled }

extension View {
    /// The phone's press and hold, then drag, with where the finger is in the timeline and on screen.
    /// UIKit's long press: SwiftUI's LongPress→Drag inside a ScrollView swallows the scroll's pan on iOS 18+ (even as a
    /// simultaneous gesture), so the day couldn't scroll.
    @ViewBuilder func holdDrag(_ on: @escaping (HoldPhase, _ timeline: CGPoint, _ global: CGPoint) -> Void) -> some View {
        // ponytail: iOS 17 gets no press and hold on the timeline; raise the deployment target to 18 to drop this check.
        if #available(iOS 18.0, *) { gesture(HoldDrag(on: on)) } else { self }
    }
}

@available(iOS 18.0, *)
private struct HoldDrag: UIGestureRecognizerRepresentable {
    let on: (HoldPhase, CGPoint, CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let g = UILongPressGestureRecognizer()
        g.minimumPressDuration = 0.4
        return g
    }

    func handleUIGestureRecognizerAction(_ g: UILongPressGestureRecognizer, context: Context) {
        let phase: HoldPhase = switch g.state {
        case .began: .began
        case .changed: .changed
        case .ended: .ended
        default: .cancelled
        }
        on(phase, context.converter.location(in: .named("timeline")), context.converter.location(in: .global))
    }
}
#endif
