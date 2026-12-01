import SwiftUI
import SwiftData
import Core
import StintData

private let cantSave = "Couldn’t save. Try again."

extension View {
    /// Draws again when anything is saved. A row changed in another context (`Ledger.whole`) doesn't announce itself.
    fileprivate func drawnAgain(_ n: Binding<Int>) -> some View {
        onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave).receive(on: RunLoop.main)) { _ in n.wrappedValue += 1 }
    }

    /// iOS time pickers have no baseline, and its menus sit 12 pt in: both back on the row's line and column.
    @ViewBuilder fileprivate func onTheLine(menu: Bool = false) -> some View {
        #if os(iOS)
        if menu { padding(.leading, -12) } else { alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 6 } }
        #else
        self
        #endif
    }
}

extension [DateInterval] {
    /// What the rows saved for these pieces will count in the day's totals.
    fileprivate var sec: Int { reduce(0) { $0 + sessionTotals(start: $1.start, end: $1.end, events: []).focusedSec } }
}

/// What a range would add, in words.
struct AddTimeCheck: Equatable {
    /// The pieces that would be saved. Empty when there is a problem.
    var free: [DateInterval] = []
    var note: String?
    var problem: String?
    var sec: Int { free.sec }

    static func make(from: Date, to: Date, taken: [Taken], now: Date, name: (UUID) -> String) -> AddTimeCheck {
        guard to > from else { return .init(problem: "To must be after From") }
        guard to <= now else { return .init(problem: "That time is still to come") }
        let free = freeTime(in: DateInterval(start: from, end: to), occupied: taken.map(\.span))
        guard !free.isEmpty else { return .init(problem: "All of this time is already recorded.") }
        let hit = taken.filter { min($0.span.end, to).timeIntervalSince(max($0.span.start, from)) > Stint.tie }.sorted { $0.span.start < $1.span.start }
        let note = hit.isEmpty ? nil : hit.map { "\(name($0.projectID)) was recorded \(clockText($0.span.start)) to \(clockText($0.span.end))." }.joined(separator: " ")
        return .init(free: free, note: note)
    }
}

/// How far back a running stint's start can go, and what going back to `at` would add.
struct EarlierCheck {
    /// What ended last before it that day. Not the stint itself, or added time of its own.
    let before: Taken?
    let day: Date
    let earliest: Date
    let at: Date
    let free: [DateInterval]
    /// Under a minute to add at most.
    let nothing: Bool
    var sec: Int { free.sec }

    /// `at` is brought inside the range: time may have been recorded, or the start moved, since it was chosen.
    static func make(start: Date, at: Date?, taken: [Taken], cal: Calendar = .current) -> EarlierCheck {
        let day = cal.startOfDay(for: start)
        let before = taken.filter { $0.span.start < start - Stint.tie && $0.span.end > day }.max { $0.span.end < $1.span.end }
        let earliest = min(start, max(day, before?.span.end ?? day)), at = max(earliest, min(start, at ?? start))
        let free = freeTime(in: DateInterval(start: at, end: start), occupied: taken.map(\.span))
        return .init(before: before, day: day, earliest: earliest, at: at, free: free, nothing: start.timeIntervalSince(earliest) < 60)
    }
}

/// What pressing Add comes to (spec 2026-11-30 add time §6). Only what was on screen is saved; anything else is shown first.
enum AddPress {
    case saved, failed, changed

    static func make(shown: [DateInterval], fresh: [DateInterval], save: () -> Bool) -> AddPress {
        guard !fresh.isEmpty, fresh == shown else { return .changed }
        return save() ? .saved : .failed
    }
}

private struct FormButtons: View {
    let sec: Int?
    let error: String?
    let add: () -> Void
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error { Text(error).font(.stint(15)).foregroundStyle(Theme.error) }
            HStack(spacing: 8) {
                if let sec { Button("Add \(spentText(sec))", action: add).buttonStyle(BlockStyle(filled: true)) }
                Button("Cancel", action: close).buttonStyle(BlockStyle())
            }
        }
        .padding(.vertical, 12)
    }
}

/// Moves a running stint's start back by adding the time before it (spec 2026-11-30 add time §2).
struct StartedEarlierForm: View {
    let projectID: UUID
    /// Where the shown stint begins: its own start, or the added time that leads into it. Exact, as `Ledger.chainStart` gives it.
    let start: Date
    let taken: () -> [Taken]
    let name: (UUID) -> String
    let add: (UUID, DateInterval) -> Bool
    let close: () -> Void
    @State var at: Date?
    @State private var error: String?
    /// `taken` isn't observed: counted up to draw again.
    @State private var drawn = 0

    var body: some View {
        let _ = drawn
        let check = EarlierCheck.make(start: start, at: at, taken: taken())
        VStack(alignment: .leading, spacing: 0) {
            Heading("Started earlier")
            if check.nothing {
                Row(opens: true) { Text(check.before.map { "Nothing to add: \(name($0.projectID)) ended at \(clockText($0.span.end))." } ?? "Nothing to add: the day began at \(clockText(check.day)).") }
                FormButtons(sec: nil, error: nil, add: {}, close: close)
            } else {
                Row("Started", opens: true, bold: false) {
                    let range = check.earliest...start
                    DatePicker("Started", selection: Binding(get: { check.at }, set: { at = AddTimeForm.picked($0, in: range); error = nil }),
                               in: range, displayedComponents: .hourAndMinute).labelsHidden().onTheLine()
                }
                Row("Earliest") { Text(check.before.map { "\(clockText(check.earliest)), when \(name($0.projectID)) ended" } ?? clockText(check.earliest)) }
                Row("Adds") { Text(spentText(check.sec)) }
                FormButtons(sec: check.free.isEmpty ? nil : check.sec, error: error, add: { save(check) }, close: close)
            }
        }
        .padding(16)
        .drawnAgain($drawn)
    }

    private func save(_ shown: EarlierCheck) {
        let fresh = EarlierCheck.make(start: start, at: shown.at, taken: taken())
        error = nil; drawn += 1
        switch AddPress.make(shown: shown.free, fresh: fresh.free, save: { add(projectID, DateInterval(start: shown.at, end: start)) }) {
        case .saved: close()
        case .failed: error = cantSave
        case .changed: at = fresh.at; AccessibilityNotification.Announcement("Adds \(spentText(fresh.sec))").post()
        }
    }
}

struct AddTimeForm: View {
    let projects: [Project]
    let trackedID: UUID?
    let taken: () -> [Taken]
    let added: () -> [SessionRecord]
    let name: (UUID) -> String
    let add: (UUID, DateInterval) -> Bool
    let remove: (SessionRecord) -> Bool
    let close: () -> Void
    var now: () -> Date = { .now }

    @State private var chosen: UUID?
    /// Where the day starts; nil until the form has appeared.
    @State private var chosenDay: Date?
    /// nil is an empty field.
    @State private var from: Date?
    @State private var to: Date?
    @State private var error: String?
    /// `taken` and `added` aren't observed: counted up to draw again.
    @State private var drawn = 0

    private var project: Project? { projects.first { $0.id == (chosen ?? trackedID) } ?? projects.first }
    private var days: [Date] { Self.days(now: now()) }
    private var day: Date { chosenDay ?? days[0] }

    /// A row of added time, copied: the record may change or go while it is on screen.
    private struct Line: Identifiable { let id: UUID, text: String }

    /// Today and the 6 days before it, by where each starts. Not always 00:00: clocks can change at midnight.
    static func days(now: Date, cal: Calendar = .current) -> [Date] {
        let today = cal.startOfDay(for: now)
        return (0...6).compactMap { cal.date(byAdding: .day, value: -$0, to: today + 12 * 3600).map(cal.startOfDay) }
    }

    /// `d`, or today once midnight has pushed it off the list.
    static func day(_ d: Date, in days: [Date]) -> Date { days.contains(d) ? d : days[0] }

    static func span(of day: Date, cal: Calendar = .current) -> DateInterval { cal.dateInterval(of: .day, for: day)! }

    /// What a picker showing minutes gives: whole minutes, inside its range.
    static func picked(_ d: Date, in range: ClosedRange<Date>) -> Date {
        let minute = Date(timeIntervalSinceReferenceDate: (d.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
        return min(max(minute, range.lowerBound), range.upperBound)
    }

    private func check() -> AddTimeCheck? {
        from.flatMap { f in to.map { AddTimeCheck.make(from: f, to: $0, taken: taken(), now: now(), name: name) } }
    }

    private func lines() -> [Line] {
        added().filter { Calendar.current.isDate($0.startedAt, inSameDayAs: day) }.sorted { $0.startedAt < $1.startedAt }
            .map { Line(id: $0.id, text: "\(name($0.projectID)), \(clockText($0.startedAt)) to \(clockText($0.endedAt ?? $0.startedAt))") }
    }

    var body: some View {
        // Time goes on: a range can stop being "still to come", and midnight moves the days.
        TimelineView(.everyMinute) { _ in form }
            .onAppear {
                chosen = project?.id
                if chosenDay == nil { chosenDay = days[0] }
            }
            .onChange(of: chosenDay) { prefill() }
            .drawnAgain($drawn)
    }

    @ViewBuilder private var form: some View {
        let _ = drawn
        let check = check(), lines = lines(), days = days
        VStack(alignment: .leading, spacing: 0) {
            Heading("Add time")
            Row("Project", opens: true, bold: false) {
                Picker("Project", selection: Binding(get: { project?.id }, set: { chosen = $0 })) {
                    ForEach(projects) { Text($0.name).tag(Optional($0.id)) }
                }.labelsHidden().onTheLine(menu: true)
            }
            Row("Day") {
                Picker("Day", selection: Binding(get: { day }, set: { chosenDay = $0 })) { ForEach(days, id: \.self) { Text(title($0)).tag($0) } }.labelsHidden().onTheLine(menu: true)
            }
            time("From", $from)
            time("To", $to)
            Row("Adds") {
                if let check { Text(check.problem ?? spentText(check.sec)) }
                if let note = check?.note { Text(note).font(.stint(15)).foregroundStyle(Theme.soft) }
            }
            FormButtons(sec: check.flatMap { $0.problem == nil && project != nil ? $0.sec : nil }, error: error,
                        add: { if let check { save(check) } }, close: close)
            if !lines.isEmpty {
                Heading("Added").padding(.top, 12)
                ForEach(Array(lines.enumerated()), id: \.element.id) { i, l in
                    Row(opens: i == 0) {
                        Text(l.text)
                    } value: {
                        Button("Remove") { take(l.id) }.buttonStyle(WordStyle(size: 15)).accessibilityLabel("Remove \(l.text)")
                    }
                }
            }
        }
        .padding(16)
        .onChange(of: days) { _, d in chosenDay = Self.day(day, in: d) }
    }

    private func title(_ d: Date) -> String {
        d == days[0] ? "Today" : d == days[1] ? "Yesterday" : d.formatted(.dateTime.weekday().day().month())
    }

    @ViewBuilder private func time(_ label: String, _ value: Binding<Date?>) -> some View {
        Row(label) {
            if let shown = value.wrappedValue {
                // On the day's own date, so a picker can't cross midnight.
                let span = Self.span(of: day), range = span.start...(span.end - 1)
                DatePicker(label, selection: Binding(get: { shown }, set: { value.wrappedValue = Self.picked($0, in: range); error = nil }),
                           in: range, displayedComponents: .hourAndMinute).labelsHidden().onTheLine()
            } else {
                Button("Choose") { value.wrappedValue = (label == "To" ? from : to) ?? Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: day) }
                    .buttonStyle(WordStyle(size: 15)).accessibilityLabel("Choose \(label)")
            }
        }
    }

    private func prefill() {
        let gap = latestGap(in: Self.span(of: day), occupied: taken().map(\.span), now: now())
        from = gap?.start; to = gap?.end; error = nil
    }

    private func save(_ shown: AddTimeCheck) {
        error = nil; drawn += 1
        let listed = Self.day(day, in: days)
        guard listed == day else { chosenDay = listed; return }
        guard let p = project, let from, let to, let fresh = check() else { return }
        switch AddPress.make(shown: shown.free, fresh: fresh.free, save: { add(p.id, DateInterval(start: from, end: to)) }) {
        case .saved: close()
        case .failed: error = cantSave
        case .changed: AccessibilityNotification.Announcement(fresh.problem ?? "Adds \(spentText(fresh.sec))").post()
        }
    }

    /// Looked up again: the row may have gone since it was drawn.
    private func take(_ id: UUID) {
        error = added().first { $0.id == id }.map(remove) == false ? cantSave : nil
        drawn += 1
    }
}
