import SwiftUI
import SwiftData
import Core
import StintData

/// Read out by VoiceOver.
func speak(_ s: String) { AccessibilityNotification.Announcement(s).post() }

let cantSave = "Couldn’t save. Try again."

/// The working day (decision 38): stored here, planning uses it in stage 3. Minutes from midnight.
enum Workday {
    static let startKey = "workday.start", endKey = "workday.end"
    static var start: Int { UserDefaults.standard.object(forKey: startKey) as? Int ?? 9 * 60 }
    static var end: Int { UserDefaults.standard.object(forKey: endKey) as? Int ?? 17 * 60 }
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
}

extension TimelineSource {
    func show(day: Date?) {}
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
        return DayModel(bars: all ? bars : bars.filter { $0.end.timeIntervalSince($0.start) >= 60 }, hidden: all ? 0 : short.count,
                        idle: Timeline.idle(recorded, moves: moves), focusedSec: rows.reduce(0) { $0 + $1.totals.focusedSec })
    }
}

/// What is selected on the timeline: a bar (found again by its task and a moment inside it), the running bar, an idle box,
/// or a block just drawn.
enum Selection: Equatable {
    case bar(task: UUID?, at: Date)
    case running
    case idle(Timeline.Idle)
    case block(task: UUID, span: DateInterval, edit: TimelineEdit)
}

// MARK: the one screen

/// Header, strip, the day's timeline, Not planned and the Speak key (spec 2026-12-15 §3). The details panel takes the bottom on
/// the phone and is a popover beside the bar on the Mac.
struct DayScreen<Strip: View>: View {
    let source: TimelineSource
    let settings: () -> Void
    let openSpeak: () -> Void
    @ViewBuilder let strip: Strip
    @Query private var tasks: [TaskItem]
    @Query(filter: #Predicate<Project> { $0.archivedAt == nil }, sort: \Project.name) private var projects: [Project]
    @State private var day = Calendar.current.startOfDay(for: .now)
    @State private var selection: Selection?
    @State private var edits: [TimelineEdit] = []
    @State private var squeeze: String?
    @State private var showAll = false
    @State private var openList = false
    @State private var failed = false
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
                    if let s = selection { details(s, model: model, run: run, now: now) } else { bottom }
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
    }

    private func shown(_ days: [Date]) -> Date { days.contains(day) ? day : days[0] }

    // MARK: parts

    private func timeline(_ model: DayModel, _ run: RunningBar?, _ shown: Date, today: Bool, now: Date) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    // Above the day: pulling down shows it.
                    WeekTotals(rows: source.weekTotals(now: now), now: now).padding(.horizontal, pad).padding(.top, 12).padding(.bottom, 24)
                    DayTimeline(model: model, running: run, day: shown, now: today ? now : nil, scale: scale, name: name,
                                selection: $selection, squeeze: $squeeze, resize: resize, earlier: earlier, addBlock: addBlock, popover: macPopover)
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
            Button(action: settings) { Image(systemName: "gearshape").font(.system(size: 20)) }
                .buttonStyle(.plain).frame(width: 44, height: 44).contentShape(Rectangle()).accessibilityLabel("Settings")
        }
        .padding(.leading, pad).padding(.trailing, pad - 12).frame(height: 52)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var bottom: some View {
        let board = Board.make(tasks: tasks, trackedTaskID: source.runningBar(at: .now)?.taskID, now: .now, calendar: PeriodCalendar(timeZone: .current))
        let open = (board.active + board.pending).filter { $0.id != board.current?.id }
        return VStack(spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.12)) { openList.toggle() } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) { Text("Not planned").font(.stint(17, .semibold)); Text("\(open.count)"); Chevron.more(openList) }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).overlay(alignment: .top) { Theme.line.frame(height: 1) }
            .accessibilityLabel("Not planned, \(open.count) tasks").accessibilityHint(openList ? "Hides them" : "Shows them")
            if openList {
                ScrollView { VStack(spacing: 0) { ForEach(open) { NotPlannedRow(task: $0, source: source) } } }.frame(maxHeight: 220)
            }
            SpeakKey(height: 56, action: openSpeak).padding(.vertical, 8)
        }
        .padding(.horizontal, pad)
    }

    private func details(_ s: Selection, model: DayModel, run: RunningBar?, now: Date) -> some View {
        DetailsPanel(source: source, selection: s, model: model, running: run, now: now, projects: projects, squeeze: squeeze,
                     canUndo: !edits.isEmpty, failed: failed, delete: { delete(s, model) }, undo: undo, count: countIt,
                     edited: { keep($0) }, close: { selection = nil; failed = false })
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
            selection = .bar(task: b.taskID, at: to.start + to.duration / 2)
        }
    }

    private func earlier(_ start: Date, _ run: RunningBar) {
        guard let task = run.taskID, start < run.start else { return }
        let spans = source.recordedSpans(now: .now)
        keep(source.save { try Ledger.claim($0, [DateInterval(start: start, end: run.start)], taskID: task, recorded: spans, device: source.device, now: .now) })
    }

    private func addBlock(_ span: DateInterval) {
        let spans = source.recordedSpans(now: .now)
        var made: (task: UUID, edit: TimelineEdit)?
        guard source.save({ ctx in
            made = try Ledger.addBlock(ctx, span, recorded: spans, device: source.device, now: .now)
            return made?.edit ?? TimelineEdit()
        }) != nil else { failed = true; speak(cantSave); return }
        if let made { edits.append(made.edit); selection = .block(task: made.task, span: span, edit: made.edit) }
    }

    private func delete(_ s: Selection, _ model: DayModel) {
        switch s {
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
/// line, idle boxes. Tap a bar to select it; drag its handles to stretch or shrink it; press and hold empty past time (Mac:
/// drag across it) to add a block. Future time does nothing yet (stage 3).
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
    var addBlock: (DateInterval) -> Void = { _ in }
    /// The Mac's details, beside the selected bar.
    var popover: ((Selection, DayModel, RunningBar?, Date) -> AnyView)? = nil
    /// Only the hours around now (the Mac's menu bar panel).
    var around: TimeInterval? = nil
    @State private var drag: Drag?
    @State private var phantom: DateInterval?

    private struct Drag { var id: String, edge: Timeline.Edge, from: [Timeline.Bar], bars: [Timeline.Bar] }
    private static let runningID = "running"

    /// What is drawn: the working day, widened to the hour for anything outside it.
    private var range: DateInterval {
        let c = Calendar.current, d = c.dateInterval(of: .day, for: day)!
        if let around, let now { let h = c.dateInterval(of: .hour, for: now)!.start; return DateInterval(start: max(d.start, h - around / 2), end: min(d.end, h + around / 2)) }
        var lo = d.start.addingTimeInterval(Double(Workday.start) * 60), hi = d.start.addingTimeInterval(Double(Workday.end) * 60)
        let edges = model.bars.flatMap { [$0.start, $0.end] } + model.idle.flatMap { [$0.span.start, $0.span.end] } + [running?.start, now].compactMap { $0 }
        if let e = edges.min(), e < lo { lo = c.dateInterval(of: .hour, for: e)!.start }
        if let e = edges.max(), e > hi { hi = c.dateInterval(of: .hour, for: e)!.end }
        return DateInterval(start: max(d.start, lo), end: min(d.end, hi))
    }

    private func y(_ d: Date) -> CGFloat { CGFloat(d.timeIntervalSince(range.start) / 3600) * scale }
    private func time(_ y: CGFloat) -> Date { range.start.addingTimeInterval(Double(y / scale) * 3600) }

    var body: some View {
        let r = range, height = y(r.end)
        HStack(alignment: .top, spacing: 0) {
            hours(r).frame(width: Theme.labelWidth, height: height, alignment: .topLeading)
            ZStack(alignment: .topLeading) {
                ForEach(hourMarks(r), id: \.self) { h in Theme.line.frame(height: 1).offset(y: y(h)) }
                background(height)
                ForEach(model.idle, id: \.span.start) { idleBox($0) }
                ForEach(shownBars) { bar($0) }
                if let running, let now { runningBar(running, now) }
                if let phantom { phantomBox(phantom) }
                if let now { Theme.ink.frame(height: 2).padding(.leading, -8).offset(y: y(now) - 1).allowsHitTesting(false) }
                // What the screen scrolls to: now, or a past day's first bar.
                Color.clear.frame(width: 1, height: 1).id(Self.anchor).position(x: 0, y: y(now ?? model.bars.first?.start ?? r.start)).allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
            .coordinateSpace(name: "timeline")
        }
        .frame(height: height)
        .onChange(of: drag?.bars) { squeeze = drag.flatMap(words) }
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
        guard let drag else { return model.bars }
        return model.bars.compactMap { b in drag.bars.first { $0.id == b.id }.map { var b = b; b.start = $0.start; b.end = $0.end; return b } }
    }

    private func selected(_ b: DayBar) -> Bool {
        switch selection {
        case let .bar(t, at)?: return t == b.taskID && b.start <= at && b.end >= at
        case let .block(t, span, _)?: return t == b.taskID && b.start < span.end && b.end > span.start
        default: return false
        }
    }

    private func bar(_ b: DayBar) -> some View {
        let h = max(2, y(b.end) - y(b.start)), on = selected(b) || drag?.id == b.id
        return HStack(alignment: .firstTextBaseline) {
            if h >= 14 { Text(name(b.taskID, b.projectID)).font(.stint(h < 30 ? 13 : 15, .semibold)).lineLimit(1); Spacer(minLength: 4); Text(spentText(b.focusedSec)).font(.stint(h < 30 ? 13 : 15)) }
        }
        .padding(.horizontal, 8).padding(.top, h < 30 ? 0 : 4)
        .frame(maxWidth: .infinity, minHeight: h, maxHeight: h, alignment: h < 30 ? .leading : .topLeading)
        .foregroundStyle(Theme.paper).background(Theme.ink).clipped()
        .overlay(alignment: .top) { Theme.paper.frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { if interactive { selection = .bar(task: b.taskID, at: mid(b.span)) } }
        .overlay { if on { selectedFrame(top: true, bottom: true, id: b.id, height: h) } }
        .popover(isPresented: popoverShown(selected(b))) { if let s = selection, let p = popover { p(s, model, running, now ?? .now) } }
        .offset(y: y(b.start))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name(b.taskID, b.projectID)), \(clockText(b.start)) to \(clockText(b.end)), \(spentText(b.focusedSec))")
        .accessibilityAddTraits(.isButton)
    }

    private func runningBar(_ r: RunningBar, _ now: Date) -> some View {
        let start = drag?.id == Self.runningID ? drag!.bars.first { $0.id == Self.runningID }!.start : r.start
        // At least 12 pt, ending at now, so a new stint reads as yellow, not as a line.
        let h = max(12, y(now) - y(start)), on = selection == .running || drag?.id == Self.runningID
        return HStack(alignment: .firstTextBaseline) {
            if h >= 14 { Text(runningName(r)).font(.stint(13, .semibold)).lineLimit(1); Spacer(minLength: 4); Text(runningText(r.focusedSec)).font(.stint(13)) }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: h, maxHeight: h, alignment: .leading)
        .background(Theme.signal).overlay(Rectangle().strokeBorder(Theme.ink, lineWidth: 2)).clipped()
        .contentShape(Rectangle())
        .onTapGesture { if interactive { selection = .running } }
        .overlay { if on, r.canStartEarlier { selectedFrame(top: true, bottom: false, id: Self.runningID, height: h) } }
        .popover(isPresented: popoverShown(selection == .running)) { if let p = popover { p(.running, model, running, now) } }
        .offset(y: y(now) - h)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(runningName(r)), since \(clockText(r.start)), running")
        .accessibilityAddTraits(.isButton)
    }

    private func runningName(_ r: RunningBar) -> String { name(r.taskID, nil) }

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
            .accessibilityAdjustableAction { dir in nudge(id, edge, dir == .increment ? 300 : -300) }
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
        var d = drag ?? Drag(id: id, edge: edge, from: asBars, bars: asBars)
        let others = d.from.filter { $0.id != id }.flatMap { [$0.start, $0.end] } + [now].compactMap { $0 }
        let t = Timeline.snap(time(at), to: others, reach: Double(10 / scale) * 3600)
        d.bars = Timeline.push(d.from, id: id, edge: edge, to: t, bounds: bounds(for: id))
        drag = d
    }

    private func dropped() {
        guard let d = drag else { return }
        drag = nil; squeeze = nil
        guard let after = d.bars.first(where: { $0.id == d.id }), let before = d.from.first(where: { $0.id == d.id }), after != before else { return }
        if d.id == Self.runningID { if let running { earlier(after.start, running) }; return }
        guard let b = model.bars.first(where: { $0.id == d.id }) else { return }
        resize(b, DateInterval(start: after.start, end: after.end))
    }

    /// VoiceOver: 5 minutes a step.
    private func nudge(_ id: String, _ edge: Timeline.Edge, _ by: TimeInterval) {
        guard let b = asBars.first(where: { $0.id == id }) else { return }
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

    /// Empty time takes a press and hold (Mac: a drag across it). Only past time: future time is planning (stage 3).
    @ViewBuilder private func background(_ height: CGFloat) -> some View {
        let area = Color.clear.frame(maxWidth: .infinity, minHeight: height, maxHeight: height).contentShape(Rectangle())
            .onTapGesture { selection = nil }
        if !interactive { area } else {
            #if os(macOS)
            area.gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("timeline"))
                .onChanged { v in draw(from: v.startLocation.y, to: v.location.y) }
                .onEnded { _ in commit() })
            #else
            area.gesture(LongPressGesture(minimumDuration: 0.4).sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("timeline")))
                .onChanged { v in if case .second(true, let d?) = v { draw(at: d.location.y) } }
                .onEnded { _ in commit() })
            #endif
        }
    }

    private var pastEnd: Date { min(running?.start ?? .distantFuture, now ?? Calendar.current.dateInterval(of: .day, for: day)!.end) }

    /// The phone: a 30 minute block under the finger, in 5 minute steps.
    private func draw(at y: CGFloat) {
        let start = Timeline.snap(time(y - scale / 4), to: [], reach: 0)
        guard start < pastEnd else { phantom = nil; return }
        phantom = DateInterval(start: max(range.start, start), end: min(pastEnd, start + 1800))
    }

    /// The Mac: from where the drag began to where it is, in 5 minute steps.
    private func draw(from a: CGFloat, to b: CGFloat) {
        let s = Timeline.snap(time(min(a, b)), to: [], reach: 0), e = Timeline.snap(time(max(a, b)), to: [], reach: 0)
        guard s < pastEnd else { phantom = nil; return }
        phantom = DateInterval(start: max(range.start, s), end: max(min(pastEnd, e), min(pastEnd, s + 300)))
    }

    private func commit() {
        defer { phantom = nil }
        guard let p = phantom, p.duration >= 60 else { return }
        addBlock(p)
    }

    private func popoverShown(_ on: Bool) -> Binding<Bool> {
        Binding(get: { popover != nil && on && drag == nil }, set: { if !$0, on { selection = nil } })
    }

    private func mid(_ s: DateInterval) -> Date { s.start + s.duration / 2 }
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
        case .idle: nil
        }
    }
    private var task: TaskItem? { Ledger.task(source.context, taskID) }

    var body: some View {
        VStack(spacing: 0) {
            if case let .idle(i) = selection { idle(i) } else { rows }
            if failed { Text(cantSave).font(.stint(15)).foregroundStyle(Theme.error).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .padding(.horizontal, 16)
        .background(Theme.paper)
        .overlay(alignment: .top) { Rule() }
        .onAppear { if case .block = selection { naming = true } }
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
                Button("Delete") { naming = false; title = nil; delete() }.buttonStyle(WordStyle(color: Theme.error))
            }
            if canUndo { Button("Undo", action: undo).buttonStyle(WordStyle()) }
            Spacer()
            Button("Done") { naming = false; done() }.buttonStyle(WordStyle()).keyboardShortcut(.defaultAction)
        }
        .padding(.leading, Theme.labelWidth)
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
        if case .block = selection, (task?.title ?? "").isEmpty { delete() } else { close() }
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

/// An open task under the day: tap starts it (dragging onto the day is stage 3).
private struct NotPlannedRow: View {
    let task: TaskItem
    let source: TimelineSource
    var body: some View {
        Button { source.tap(task) } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(task.shownTitle).lineLimit(2)
                Spacer()
                Text(task.project?.menuTitle ?? "").font(.stint(15)).foregroundStyle(Theme.soft).lineLimit(1)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
            .overlay(alignment: .top) { Theme.line.frame(height: 1) }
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
        .buttonStyle(.plain).accessibilityHint("Say tasks, or time you’ve already spent")
    }
}
