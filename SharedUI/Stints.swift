import SwiftUI
import Core
import StintData

/// R1: the phone hasn't read this Mac stint's events (R17).
let notHere = "This stint’s details haven’t reached your iPhone yet."
let stintChanged = "This stint has changed."
#if os(macOS)
/// Every stint's events are on the Mac: there, not knowing a row means it has gone (review M4).
let notKnown = stintChanged
#else
let notKnown = notHere
#endif

/// What a row's project menu lists (R8): active projects, and this row's recorded and shown ones even if archived, so moving back works.
enum StintsMenu {
    static func projects(_ all: [Project], row: Part) -> [Project] {
        all.filter { $0.archivedAt == nil || $0.id == row.recordedProject || $0.id == row.projectID }.sorted { $0.name < $1.name }
    }
}

/// What Move part would move (spec §2). A From under a minute from the row's start is the start, a To under a minute from its end
/// the end (R14 4.26); never the other way round, so a valid pick can't turn into "To must be after From" (review M3).
struct MoveCheck: Equatable {
    var range: DateInterval?
    var sec: Int?
    var problem: String?

    static func make(row: Part, from: Date, to: Date, totals: (DateInterval) -> SessionTotals?) -> MoveCheck {
        func edge(_ d: Date, _ e: Date) -> Date { abs(d.timeIntervalSince(e)) < 60 ? e : min(max(d, row.start), row.end) }
        let a = edge(from, row.start), b = edge(to, row.end)
        guard b > a else { return .init(problem: "To must be after From") }
        guard let t = totals(DateInterval(start: a, end: b)) else { return .init(problem: notKnown) }
        guard t.focusedSec > 0 else { return .init(problem: "No focused time in this range.") }
        return .init(range: DateInterval(start: a, end: b), sec: t.focusedSec)
    }
}

/// Opens Stints, just above Add time at the end of the Day list.
struct StintsRow: View {
    let open: () -> Void
    #if os(macOS)
    private let touch: CGFloat = 32
    #else
    private let touch: CGFloat = 44
    #endif
    var body: some View {
        Button(action: open) {
            Row(opens: true, bold: false) { Text("Stints").fontWeight(.semibold) }
                .overlay(alignment: .trailing) { Chevron.opens().accessibilityHidden(true) }
                .frame(minHeight: touch, alignment: .top).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One row per finished stint and added time of a day; each project is a menu (spec §2).
struct StintsForm: View {
    let projects: [Project]
    let rows: (Date) -> [Part]
    let movable: (Part, DateInterval) -> SessionTotals?
    let move: (Part, DateInterval, UUID) -> MoveResult?
    let name: (UUID) -> String
    let close: () -> Void
    var dayShown: (Date?) -> Void = { _ in }
    var now: () -> Date = { .now }
    var say: (String) -> Void = speak
    @State private var chosenDay: Date?
    /// The row Move part is open for.
    @State private var part: Part?
    /// The row whose move couldn't be saved.
    @State private var stuck: Part?
    /// `rows` isn't observed: counted up to draw again.
    @State private var drawn = 0

    private var days: [Date] { AddTimeForm.days(now: now()) }
    private var day: Date { AddTimeForm.day(chosenDay ?? days[0], in: days) }

    var body: some View {
        let _ = drawn
        Group {
            if let part {
                MovePartForm(row: part, projects: StintsMenu.projects(projects, row: part).filter { $0.id != part.projectID }, movable: movable, move: move,
                             done: { self.part = nil; drawn += 1 }, say: say)
            } else { list }
        }
        .padding(16)
        .drawnAgain($drawn)
        .onChange(of: day, initial: true) { _, d in dayShown(d) }
        .onDisappear { dayShown(nil) }
    }

    private var list: some View {
        let shown = rows(day), days = days
        return VStack(alignment: .leading, spacing: 0) {
            Heading("Stints")
            Row("Day", opens: true, bold: false) {
                Picker("Day", selection: Binding(get: { day }, set: { chosenDay = $0; stuck = nil })) {
                    ForEach(days, id: \.self) { Text(AddTimeForm.title($0, in: days)).tag($0) }
                }.labelsHidden().onTheLine(menu: true)
            }
            if shown.isEmpty { Row { Text("Nothing recorded on this day.") } }
            ForEach(shown, id: \.key) { r in
                Row(clockText(r.start)) {
                    // A native menu draws its own up and down chevrons; Move part is its last item (spec §2).
                    // The hidden label is what VoiceOver reads: which stint (review M5).
                    Picker("Project for \(clockText(r.start)) stint", selection: Binding(get: { Pick.project(r.projectID) }, set: { pick in
                        if case .project(let p) = pick { choose(r, p) } else { part = r; stuck = nil; say("Move part") }
                    })) {
                        let menu = StintsMenu.projects(projects, row: r)
                        // A project this device doesn't know (4.16) still reads on its row.
                        if !menu.contains(where: { $0.id == r.projectID }) { Text(name(r.projectID)).tag(Pick.project(r.projectID)) }
                        ForEach(menu) { Text($0.name).tag(Pick.project($0.id)) }
                        Divider()
                        Text("Move part").tag(Pick.part)
                    }.labelsHidden().onTheLine(menu: true)
                    if stuck == r { Text(cantSave).font(.stint(15)).foregroundStyle(Theme.error) }
                } value: { Text(spentText(r.totals.focusedSec)) }
            }
            HStack { Button("Close", action: close).buttonStyle(BlockStyle()).keyboardShortcut(.cancelAction) }.padding(.vertical, 12)
        }
    }

    /// Straight away, no confirmation (spec §2). The row is looked up again in `move` (R14 4.34).
    private func choose(_ r: Part, _ p: UUID) {
        stuck = nil
        switch move(r, DateInterval(start: r.start, end: r.end), p) {
        case nil: stuck = r; say(cantSave)
        case .gone: say(stintChanged)
        case .moved, .nothing: break
        }
        drawn += 1
    }
}

private enum Pick: Hashable { case project(UUID), part }

private extension Part {
    /// Two rows of one stint never start together.
    var key: String { "\(sessionID)\(start.timeIntervalSince1970)" }
}

/// Moves a range of one row (spec §2).
struct MovePartForm: View {
    let row: Part
    /// Where it can go: not the project it is shown on (review M2).
    let projects: [Project]
    let movable: (Part, DateInterval) -> SessionTotals?
    let move: (Part, DateInterval, UUID) -> MoveResult?
    let done: () -> Void
    var say: (String) -> Void = speak
    @State private var from: Date?
    @State private var to: Date?
    @State private var target: UUID?
    @State private var error: String?

    var body: some View {
        let check = MoveCheck.make(row: row, from: from ?? row.start, to: to ?? row.end) { movable(row, $0) }
        let project = target ?? (projects.first { $0.archivedAt == nil } ?? projects.first)?.id
        VStack(alignment: .leading, spacing: 0) {
            Heading("Move part")
            Row("Stint", opens: true, bold: false) { Text("\(clockText(row.start)) to \(clockText(row.end))") }
            Row("From") { picker("From", $from, row.start) }
            Row("To") { toPicker }
            Row("Project") {
                Picker("Project", selection: Binding(get: { project }, set: { target = $0 })) {
                    ForEach(projects) { Text($0.name).tag(Optional($0.id)) }
                }.labelsHidden().onTheLine(menu: true)
            }
            Row("Moves") { Text(check.problem ?? spentText(check.sec ?? 0)) }
            FormButtons(sec: project == nil ? nil : check.sec, error: error,
                        add: { if let r = check.range, let p = project { press(r, p) } }, close: done, verb: "Move")
        }
    }

    private func picker(_ label: String, _ v: Binding<Date?>, _ shown: Date) -> some View {
        let range = row.start...row.end
        return DatePicker(label, selection: Binding(get: { v.wrappedValue ?? shown }, set: { v.wrappedValue = AddTimeForm.picked($0, in: range); error = nil }),
                          in: range, displayedComponents: .hourAndMinute).labelsHidden().onTheLine()
    }

    /// A stint cut at midnight ends at the next day's 00:00. Like Add time's To, the picker stays on the stint's own day and its
    /// 00:00 means that midnight, so changing the hour keeps the day (review I1).
    @ViewBuilder private var toPicker: some View {
        let span = AddTimeForm.span(of: row.start)
        if row.end >= span.end {
            DatePicker("To", selection: Binding(get: { let d = to ?? row.end; return d >= span.end ? span.start : d },
                                                set: { to = AddTimeForm.pickedTo($0, in: span); error = nil }),
                       in: span.start...(span.end - 1), displayedComponents: .hourAndMinute).labelsHidden().onTheLine()
        } else { picker("To", $to, row.end) }
    }

    private func press(_ r: DateInterval, _ p: UUID) {
        error = nil
        switch move(row, r, p) {
        case nil: error = cantSave; say(cantSave)
        case .gone: say(stintChanged); done()
        case .moved, .nothing: done()
        }
    }
}
