import SwiftUI
import SwiftData
import Core
import StintData

let cantSave = "Couldn’t save. Try again."
private let pickProject = "Choose a group"

/// Read out by VoiceOver.
func speak(_ s: String) { AccessibilityNotification.Announcement(s).post() }

extension View {
    /// Draws again when anything is saved. A row changed in another context (`Ledger.whole`) doesn't announce itself.
    func drawnAgain(_ n: Binding<Int>) -> some View {
        onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave).receive(on: RunLoop.main)) { _ in n.wrappedValue += 1 }
    }

    /// iOS time pickers have no baseline, and its menus sit in from the edge: both back on the row's line and column.
    /// On macOS 26 a field with a stepper cuts off the last figure, whatever its font: a field alone doesn't.
    @ViewBuilder func onTheLine(menu: Bool = false) -> some View {
        #if os(iOS)
        if menu { modifier(MenuInset()) } else { alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 6 } }
        #else
        if menu { self } else { datePickerStyle(.field) }
        #endif
    }
}

#if os(iOS)
/// How far in a menu's text sits: 12 pt, and 1.9 more for each of the five largest text sizes (measured on iOS 27.2, within 1 pt).
private struct MenuInset: ViewModifier {
    @Environment(\.dynamicTypeSize) private var type
    func body(content: Content) -> some View {
        content.padding(.leading, -12 - 1.9 * CGFloat(DynamicTypeSize.allCases.filter { $0 > .xxxLarge && $0 <= type }.count))
    }
}
#endif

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
        // On the phone: a Mac that isn't responding still runs, and covers its sleep when it wakes (spec §2). Nothing in part.
        if let q = taken.first(where: { $0.seen.map { to > $0 } ?? false }) { return .init(problem: "\(name(q.who)) is still running on your Mac. Stop it first.") }
        let free = freeTime(in: DateInterval(start: from, end: to), occupied: taken.map(\.span))
        guard !free.isEmpty else {
            return .init(problem: hasGap(from, to, taken) ? "No free time here lasts a minute." : "All of this time is already recorded.")
        }
        let hit = taken.filter { min($0.span.end, to).timeIntervalSince(max($0.span.start, from)) > Stint.tie }.sorted { $0.span.start < $1.span.start }
        let said = hit.map { "\(name($0.who)) was recorded \(clockText($0.span.start)) to \(clockText($0.span.end))." }
        return .init(free: free, note: hit.isEmpty ? nil : (said + ["Adds \(spentText(free.sec))."]).joined(separator: " "))
    }

    /// Anything left at all, however short. Not what the wire alone can open up.
    private static func hasGap(_ from: Date, _ to: Date, _ taken: [Taken]) -> Bool {
        var cursor = from
        for s in taken.map(\.span).sorted(by: { $0.start < $1.start }) {
            if min(s.start, to).timeIntervalSince(cursor) > Stint.tie { return true }
            cursor = max(cursor, s.end)
        }
        return to.timeIntervalSince(cursor) > Stint.tie
    }
}

extension AddTimeCheck {
    /// A spoken past range (spec 2026-12-03): up to now, then as Add time checks it.
    static func spoken(_ span: DateInterval, taken: [Taken], now: Date, name: (UUID) -> String) -> AddTimeCheck {
        guard span.start < now else { return .init(problem: "That time is still to come") }
        return make(from: span.start, to: min(span.end, now), taken: taken, now: now, name: name)
    }

    /// Each ticked past row, in order: a row can't count time an earlier one will add.
    static func spoken(_ rows: [DraftTask], taken: [Taken], now: Date, name: (UUID) -> String) -> [UUID: AddTimeCheck] {
        var taken = taken, out: [UUID: AddTimeCheck] = [:]
        for d in rows where d.checked {
            guard let span = d.past else { continue }
            let c = spoken(span, taken: taken, now: now, name: name)
            out[d.id] = c
            taken += c.free.map { Taken(projectID: d.projectID, span: $0) }
        }
        return out
    }
}

/// The range a past row's pickers give.
enum PastRange {
    /// `from` and `to` give only their hour and minute, on `day`.
    static func make(day: Date, from: Date, to: Date, calendar cal: Calendar = .current) -> DateInterval? {
        func on(_ t: Date) -> Date? {
            let c = cal.dateComponents([.hour, .minute], from: t)
            return cal.date(bySettingHour: c.hour!, minute: c.minute!, second: 0, of: day)
        }
        guard let a = on(from), let b = on(to), b > a else { return nil }
        return DateInterval(start: a, end: b)
    }

    /// "13:30 to 14:10", with "Yesterday" before it when it was.
    static func text(_ r: DateInterval, now: Date, calendar cal: Calendar = .current) -> String {
        let t = "\(clockText(r.start)) to \(clockText(r.end))"
        return cal.isDate(r.start, inSameDayAs: now) ? t : "Yesterday \(t)"
    }
}

/// How far back a running stint's start can go, and what going back to `at` would add.
struct EarlierCheck {
    /// What ended last before it that day. Not the stint itself, or added time of its own.
    let before: Taken?
    let start: Date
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
        return .init(before: before, start: start, day: day, earliest: earliest, at: at, free: free, nothing: start.timeIntervalSince(earliest) < 60)
    }
}

/// What pressing Add comes to (spec 2026-11-30 add time §6). Only what was on screen is saved; anything else is shown first.
/// Edges may have moved by what the wire moves them, as long as the amount reads the same.
enum AddPress {
    case saved, failed, changed

    static func make(shown: [DateInterval], fresh: [DateInterval], save: () -> Bool) -> AddPress {
        guard !fresh.isEmpty, same(shown, fresh) else { return .changed }
        return save() ? .saved : .failed
    }

    /// The same pieces, reading the same amount, edges within what the wire moves them.
    static func same(_ shown: [DateInterval], _ fresh: [DateInterval]) -> Bool {
        fresh.count == shown.count && spentText(fresh.sec) == spentText(shown.sec) && zip(fresh, shown).allSatisfy {
            abs($0.start.timeIntervalSince($1.start)) <= Stint.tie && abs($0.end.timeIntervalSince($1.end)) <= Stint.tie
        }
    }
}

/// A running stint whose start can be moved back: what the dial's "since" opens.
struct Earlier: Equatable {
    /// `taskID`: the stint's task; `projectID`: its recorded project (old stints).
    let id: UUID, taskID: UUID?, projectID: UUID?
    /// Where it begins on the dial, exactly: `Ledger.chainStart`.
    let start: Date
}

/// Which form is open. Started earlier is about one stint, not its project.
enum TimeForm: Hashable, Identifiable {
    case add, earlier(UUID), stints
    var id: Self { self }

    /// Whether it can stay open. Started earlier goes once its stint ends, is taken over, or can't be opened from the dial.
    func stands(_ now: Earlier?) -> Bool {
        if case .earlier(let id) = self { now?.id == id } else { true }
    }
}

extension RunningSession {
    /// What the dial says while it runs. Added time that leads straight into it counts as its own.
    func dial(lead: Int, start: Date?, at now: Date) -> (sec: Int, since: String) {
        (totals(at: now).focusedSec + lead, "since \(clockText(start ?? startedAt))")
    }
}

/// Opens Add time, at the end of the Day list.
struct AddTimeRow: View {
    var thin = false
    let open: () -> Void
    #if os(macOS)
    private let touch: CGFloat = 32
    #else
    private let touch: CGFloat = 44
    #endif
    var body: some View {
        Button(action: open) {
            // Over the row, not its value: at accessibility sizes a value goes on its own line.
            Row(opens: true, thin: thin, bold: false) { Text("Add time").fontWeight(.semibold) }
                .overlay(alignment: .trailing) {
                    Image(systemName: "chevron.right").font(.stint(15)).foregroundStyle(Theme.ink).accessibilityHidden(true)
                }
                .frame(minHeight: touch, alignment: .top)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct FormButtons: View {
    let sec: Int?
    let error: String?
    let add: () -> Void
    let close: () -> Void
    var verb = "Add"
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error { Text(error).font(.stint(15)).foregroundStyle(Theme.error) }
            HStack(spacing: 8) {
                if let sec { Button("\(verb) \(spentText(sec))", action: add).buttonStyle(BlockStyle(filled: true)).keyboardShortcut(.defaultAction) }
                Button("Cancel", action: close).buttonStyle(BlockStyle()).keyboardShortcut(.cancelAction)
            }
        }
        .padding(.vertical, 12)
    }
}

/// Moves a running stint's start back by adding the time before it (spec 2026-11-30 add time §2).
struct StartedEarlierForm: View {
    /// Where the shown stint begins: its own start, or the added time that leads into it. Exact, as `Ledger.chainStart` gives it.
    let start: Date
    let taken: () -> [Taken]
    let name: (UUID) -> String
    /// Adds the range to the stint's task (old stints: its project).
    let add: (DateInterval) -> Bool
    let close: () -> Void
    @State var at: Date?
    var say: (String) -> Void = speak
    @State private var error: String?
    /// `taken` isn't observed: counted up to draw again.
    @State private var drawn = 0
    /// What was saved. Shown as it was while the sheet goes away.
    @State private var done: EarlierCheck?

    var body: some View {
        let _ = drawn
        let check = done ?? EarlierCheck.make(start: start, at: at, taken: taken())
        VStack(alignment: .leading, spacing: 0) {
            Heading("Started earlier")
            if check.nothing {
                Row(opens: true) { Text(nothing(check)) }
                FormButtons(sec: nil, error: nil, add: {}, close: close)
            } else {
                Row("Started", opens: true, bold: false) {
                    DatePicker("Started", selection: Binding(get: { check.at }, set: { at = AddTimeForm.minute($0); error = nil }),
                               in: check.earliest...check.start, displayedComponents: .hourAndMinute).labelsHidden().onTheLine()
                }
                Row("Earliest") { Text(check.before.map { "\(clockText(check.earliest)), when \(name($0.who)) ended" } ?? clockText(check.earliest)) }
                Row("Adds") { Text(spentText(check.sec)) }
                FormButtons(sec: check.free.isEmpty ? nil : check.sec, error: error, add: { save(check) }, close: close)
            }
        }
        .padding(16)
        .drawnAgain($drawn)
    }

    private func nothing(_ c: EarlierCheck) -> String {
        c.before.map { "Nothing to add: \(name($0.who)) ended at \(clockText($0.span.end))." } ?? "Nothing to add: the day began at \(clockText(c.day))."
    }

    private func save(_ shown: EarlierCheck) {
        guard done == nil else { return }
        let fresh = EarlierCheck.make(start: shown.start, at: shown.at, taken: taken())
        error = nil
        switch AddPress.make(shown: shown.free, fresh: fresh.free, save: { add(DateInterval(start: shown.at, end: shown.start)) }) {
        case .saved: done = shown; close()
        case .failed: error = cantSave; drawn += 1; say(cantSave)
        case .changed: drawn += 1; say(fresh.nothing ? nothing(fresh) : "Adds \(spentText(fresh.sec))")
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
    /// The tasks (or, for rows with none, groups) a row's time counts for, in order (R12).
    var projectsOf: (SessionRecord) -> [UUID] = { [$0.firstTaskID ?? $0.projectID].compactMap { $0 } }
    var now: () -> Date = { .now }
    var say: (String) -> Void = speak

    /// nil once the chosen project is gone, until another is picked.
    @State private var chosen: UUID?
    /// Where the day starts; nil until the form has appeared.
    @State private var chosenDay: Date?
    /// nil is an empty field.
    @State private var from: Date?
    @State private var to: Date?
    @State private var error: String?
    /// The added row that couldn't be removed.
    @State private var stuck: UUID?
    /// `taken` and `added` aren't observed: counted up to draw again.
    @State private var drawn = 0
    /// What was saved. Shown as it was while the sheet goes away.
    @State private var done: Shown?

    private struct Shown { let check: AddTimeCheck, lines: [Line], project: String? }

    private var open: [Project] { projects.filter { $0.archivedAt == nil } }
    private var project: Project? { chosenDay == nil ? open.first { $0.id == trackedID } ?? open.first : open.first { $0.id == chosen } }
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
    static func picked(_ d: Date, in range: ClosedRange<Date>) -> Date { min(max(minute(d), range.lowerBound), range.upperBound) }

    /// What the To picker gives: whole minutes, inside the day, where 00:00 is the midnight that ends it, so its last minute can
    /// be added (final review M1).
    static func pickedTo(_ d: Date, in span: DateInterval) -> Date {
        let m = minute(d)
        return m <= span.start ? span.end : min(m, span.end)
    }

    static func minute(_ d: Date) -> Date { Date(timeIntervalSinceReferenceDate: (d.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60) }

    private func check() -> AddTimeCheck? {
        from.flatMap { f in to.map { AddTimeCheck.make(from: f, to: $0, taken: taken(), now: now(), name: name) } }
    }

    private func lines() -> [Line] {
        added().filter { Calendar.current.isDate($0.startedAt, inSameDayAs: day) }.sorted { $0.startedAt < $1.startedAt }
            .map { r in
                var seen = Set<UUID>()
                let names = projectsOf(r).filter { seen.insert($0).inserted }.map(name).joined(separator: " and ") // each once, in order
                return Line(id: r.id, text: "\(names), \(clockText(r.startedAt)) to \(clockText(r.endedAt ?? r.startedAt))")
            }
    }

    var body: some View {
        // Time goes on: a range can stop being "still to come", and midnight moves the days.
        TimelineView(.everyMinute) { _ in form }
            .onAppear {
                chosen = project?.id
                if chosenDay == nil { chosenDay = days[0] }
            }
            .onChange(of: chosenDay) { prefill() }
            .onChange(of: project?.id) { _, id in if id == nil { chosen = nil } }
            .drawnAgain($drawn)
    }

    @ViewBuilder private var form: some View {
        let _ = drawn
        let shown = done ?? check().map { Shown(check: $0, lines: lines(), project: project?.name) }, check = shown?.check, lines = shown?.lines ?? lines(), days = days
        let problem = done == nil && project == nil ? pickProject : check?.problem
        VStack(alignment: .leading, spacing: 0) {
            Heading("Add time")
            Row("Group", opens: true, bold: false) {
                Picker("Group", selection: Binding(get: { project?.id }, set: { chosen = $0 })) {
                    if project == nil { Text(done?.project ?? "Choose").tag(UUID?.none) }
                    ForEach(open) { Text($0.name).tag(Optional($0.id)) }
                }.labelsHidden().onTheLine(menu: true)
            }
            Row("Day") {
                Picker("Day", selection: Binding(get: { day }, set: { chosenDay = $0 })) { ForEach(days, id: \.self) { Text(Self.title($0, in: days)).tag($0) } }.labelsHidden().onTheLine(menu: true)
            }
            time("From", $from)
            time("To", $to)
            Row("Adds") {
                if let problem { Text(problem) } else if let check { Text(spentText(check.sec)) }
                if problem == nil, let note = check?.note { Text(note).font(.stint(15)).foregroundStyle(Theme.soft) }
            }
            FormButtons(sec: problem == nil ? check?.sec : nil, error: error, add: { if let shown { save(shown) } }, close: close)
            if !lines.isEmpty {
                Heading("Added").padding(.top, 12)
                ForEach(Array(lines.enumerated()), id: \.element.id) { i, l in
                    Row(opens: i == 0) {
                        Text(l.text)
                        if stuck == l.id { Text(cantSave).font(.stint(15)).foregroundStyle(Theme.error) }
                    } value: {
                        Button("Remove") { take(l.id) }.buttonStyle(WordStyle(size: 15)).accessibilityLabel("Remove \(l.text)")
                    }
                }
            }
        }
        .padding(16)
        .onChange(of: days) { _, days in
            let d = Self.day(day, in: days)
            if d != day { jump(to: d) }
        }
    }

    static func title(_ d: Date, in days: [Date]) -> String {
        d == days[0] ? "Today" : d == days[1] ? "Yesterday" : d.formatted(.dateTime.weekday().day().month())
    }

    @ViewBuilder private func time(_ label: String, _ value: Binding<Date?>) -> some View {
        Row(label) {
            if let shown = value.wrappedValue {
                // On the day's own date, so a picker can't cross midnight.
                // To's 00:00 is the midnight that ends the day, shown as the day's own 00:00.
                let span = Self.span(of: day), to = label == "To", range = span.start...(span.end - 1)
                DatePicker(label, selection: Binding(get: { to && shown >= span.end ? span.start : shown },
                                                     set: { value.wrappedValue = to ? Self.pickedTo($0, in: span) : Self.picked($0, in: range); error = nil }),
                           in: range, displayedComponents: .hourAndMinute).labelsHidden().onTheLine()
            } else {
                Button("Choose") { value.wrappedValue = (label == "To" ? from : to) ?? Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: day) }
                    .buttonStyle(WordStyle(size: 15)).accessibilityLabel("Choose \(label)")
            }
        }
    }

    /// The day shown has fallen off the list.
    private func jump(to d: Date) {
        guard done == nil else { return }
        chosenDay = d
        say(Self.title(d, in: days))
    }

    private func prefill() {
        let gap = latestGap(in: Self.span(of: day), occupied: taken().map(\.span), now: now())
        from = gap?.start; to = gap?.end; error = nil; stuck = nil
    }

    private func save(_ shown: Shown) {
        guard done == nil else { return }
        error = nil; stuck = nil
        let listed = Self.day(day, in: days)
        guard listed == day else { return jump(to: listed) }
        guard let p = project else { drawn += 1; return say(pickProject) }
        guard let from, let to, let fresh = check() else { return }
        switch AddPress.make(shown: shown.check.free, fresh: fresh.free, save: { add(p.id, DateInterval(start: from, end: to)) }) {
        case .saved: done = shown; close()
        case .failed: error = cantSave; drawn += 1; say(cantSave)
        case .changed: drawn += 1; say(fresh.problem ?? fresh.note ?? "Adds \(spentText(fresh.sec))")
        }
    }

    /// Looked up again: the row may have gone since it was drawn.
    private func take(_ id: UUID) {
        guard done == nil else { return }
        let failed = added().first { $0.id == id }.map(remove) == false
        error = nil; stuck = failed ? id : nil; drawn += 1
        if failed { say(cantSave) }
    }
}
