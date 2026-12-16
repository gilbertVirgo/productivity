import SwiftUI
import SwiftData
import Core
import StintData

/// What Speak's spoken past rows check and save (spec 2026-12-03). The Add time form itself is gone: time is added on the timeline.

extension View {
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

extension RunningSession {
    /// What the dial says while it runs. Added time that leads straight into it counts as its own.
    func dial(lead: Int, start: Date?, at now: Date) -> (sec: Int, since: String) {
        (totals(at: now).focusedSec + lead, "since \(clockText(start ?? startedAt))")
    }
}
