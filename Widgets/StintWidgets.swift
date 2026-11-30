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
    var body: some View { Text("Open Stint to sign in").font(.caption).foregroundStyle(.secondary) }
}

struct WeekWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "week", provider: Provider()) { e in
            Group {
                if let s = e.snapshot {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("This week").font(.caption.bold())
                        WeekBars(lines: Array(s.lines.prefix(4)))
                        Spacer(minLength: 0)
                    }
                } else { OpenStint() }
            }
            .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("This week")
        .description("Hours per project against your weekly goals.")
        .supportedFamilies([.systemMedium])
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "today", provider: Provider()) { e in
            Group {
                if let s = e.snapshot {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Today").font(.caption.bold())
                        Text("\(hours(s.todayFocusedSec)) h").font(.title.bold()).monospacedDigit()
                        Text(s.todayGoalSec > 0 ? "of \(hours(s.todayGoalSec)) h goal" : "no daily goal today")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text("\(s.pointsToday) pts today").font(.caption.bold())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else { OpenStint() }
            }
            .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Today")
        .description("Focused time against today's goals, and points.")
        .supportedFamilies([.systemSmall])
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
                        Text("\(spokenTime(l.focusedSec)) · \(doneText(l))").font(.headline).lineLimit(1).minimumScaleFactor(0.7).widgetAccentable()
                        DayLineBar(line: l, now: e.date, height: 12, track: .primary.opacity(0.25), mono: true, tickSpace: 8)
                        Text(e.date.timeIntervalSince(s.generatedAt) > 30 * 60
                             ? "As of \(s.generatedAt.formatted(date: .omitted, time: .shortened))" : timeLeft(l, at: e.date))
                            .font(.caption).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                } else if e.snapshot != nil { Text("Open Stint to start your day").font(.caption) } else { OpenStint() }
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
    var body: some Widget { WeekWidget(); TodayWidget(); DayLineWidget(); LiveSessionWidget() }
}
