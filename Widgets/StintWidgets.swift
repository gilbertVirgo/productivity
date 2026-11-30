import WidgetKit
import SwiftUI
import Core

struct Entry: TimelineEntry { let date: Date; let snapshot: WidgetSnapshot? }

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now, snapshot: nil) }
    func getSnapshot(in context: Context, completion: @escaping @Sendable (Entry) -> Void) { completion(load()) }
    /// Spec §6.9: otherwise refresh via the timeline every 15 min. The app reloads timelines after each sync.
    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [load()], policy: .after(.now.addingTimeInterval(15 * 60))))
    }
    private func load() -> Entry {
        let now = Date.now
        let s = SnapshotStore.defaultURL.flatMap(SnapshotStore.read(from:))
        return Entry(date: now, snapshot: s?.asOf(now, calendar: PeriodCalendar(timeZone: .current)))
    }
}

private struct OpenStint: View {
    var body: some View { Text("Open Stint to sign in").font(.stintFixed(15)) }
}

struct WeekWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "week", provider: Provider()) { e in
            Group {
                if let s = e.snapshot { WeekGoalsView(lines: s.lines) } else { OpenStint() }
            }
            .foregroundStyle(Theme.ink).environment(\.colorScheme, .light)
            .containerBackground(Theme.paper, for: .widget)
        }
        .configurationDisplayName("This week")
        .description("Time per project against your weekly goals.")
        .supportedFamilies([.systemMedium])
    }
}

private struct WeekGoalsView: View {
    let lines: [WidgetSnapshot.Line]
    var body: some View {
        let total = lines.reduce(0) { $0 + $1.weekFocusedSec }, planned = lines.compactMap(\.weeklyGoalSec).reduce(0, +)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("This week").font(.stintFixed(17, .bold))
                Spacer()
                Text(planned > 0 ? "\(spentText(total)) of \(goalText(planned))" : spentText(total)).font(.stintFixed(17))
            }
            // ponytail: four projects fit; the app shows the rest
            ForEach(lines.sorted { $0.weekFocusedSec > $1.weekFocusedSec }.prefix(4)) { l in
                HStack(alignment: .bottom, spacing: 8) {
                    Text(l.name).lineLimit(1).frame(width: Theme.labelWidth, alignment: .leading)
                    Baseline(fraction: l.weeklyGoalSec.map { Double(l.weekFocusedSec) / Double(max(1, $0)) } ?? 0, height: 10)
                    Text(spentText(l.weekFocusedSec)).frame(width: 68, alignment: .trailing)
                }
                .font(.stintFixed(15))
            }
            Spacer(minLength: 0)
        }
    }
}

/// Lock screen: the day line. Entries every 10 minutes move the marker; the numbers are as of the last sync.
struct DayLineProvider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now, snapshot: nil) }
    func getSnapshot(in context: Context, completion: @escaping @Sendable (Entry) -> Void) { completion(entry(.now, load())) }
    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<Entry>) -> Void) {
        let s = load(), now = Date.now
        completion(Timeline(entries: (0..<12).map { entry(now.addingTimeInterval(Double($0) * 600), s) }, policy: .atEnd))
    }
    private func load() -> WidgetSnapshot? { SnapshotStore.defaultURL.flatMap(SnapshotStore.read(from:)) }
    private func entry(_ d: Date, _ s: WidgetSnapshot?) -> Entry { Entry(date: d, snapshot: s?.asOf(d, calendar: PeriodCalendar(timeZone: .current))) }
}

struct DayLineWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "dayline", provider: DayLineProvider()) { e in
            Group {
                if let l = e.snapshot?.day, let s = e.snapshot {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(spentText(l.focusedSec)), \(l.done) of \(l.total)").font(.stintFixed(17, .bold)).lineLimit(1).minimumScaleFactor(0.7).widgetAccentable()
                        DayLineBar(line: l, height: 9, ink: .primary, ticks: false)
                        Text(e.date.timeIntervalSince(s.generatedAt) > 30 * 60
                             ? "As of \(clockText(s.generatedAt))" : timeLeft(l, at: e.date))
                            .font(.stintFixed(13)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                } else if e.snapshot != nil { Text("Open Stint to start your day").font(.stintFixed(15)) } else { OpenStint() }
            }
            .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Day line")
        .description("Focused time and tasks done, along your working day.")
        .supportedFamilies([.accessoryRectangular])
    }
}

@main
struct StintWidgets: WidgetBundle {
    var body: some Widget { WeekWidget(); DayLineWidget(); LiveSessionWidget() }
}
