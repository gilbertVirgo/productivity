import SwiftUI
import Core

/// The day as a line (spec 2026-11-30 day line): stretches, completion ticks above, and where now is.
struct DayLineBar: View {
    let line: DayLine
    let now: Date
    var height: CGFloat = 20
    var track = Color(.systemGray4)
    /// One colour instead of project colours, where the system tints everything (lock screen widgets).
    var mono = false
    /// Set by the Live Activity: the stretch running since then grows by itself, without updates.
    var live: (since: Date, color: Color)?
    var tickSpace: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .topLeading) {
                ForEach(Array(line.ticks.enumerated()), id: \.offset) { _, t in
                    Circle().frame(width: 7, height: 7).offset(x: min(w - 7, max(0, w * line.position(t) - 3.5)))
                }
                ZStack(alignment: .topLeading) {
                    track
                    if let live {
                        // The timer bar is the only thing that moves on the lock screen by itself, so it fills the whole
                        // day and everything before this stretch is painted back over it.
                        ProgressView(timerInterval: line.from...max(line.to, line.from.addingTimeInterval(1)), countsDown: false,
                                     label: { EmptyView() }, currentValueLabel: { EmptyView() })
                            .tint(live.color).labelsHidden()
                            .scaleEffect(y: height / 2, anchor: .center).frame(width: w, height: height)
                        track.frame(width: w * line.position(live.since))
                    }
                    ForEach(Array(line.stretches.enumerated()), id: \.offset) { _, s in
                        if let end = live.map({ min(s.end, $0.since) }) ?? s.end as Date?, end > s.start {
                            (mono ? Color.primary : Color(hex: s.colorHex))
                                .frame(width: max(2, w * (line.position(end) - line.position(s.start))))
                                .offset(x: w * line.position(s.start))
                        }
                    }
                }
                .frame(width: w, height: height)
                .clipShape(RoundedRectangle(cornerRadius: height / 4))
                .offset(y: tickSpace)
                if live == nil {
                    Capsule().frame(width: 3, height: height + 8)
                        .offset(x: min(w - 3, max(0, w * line.position(now) - 1.5)), y: tickSpace - 4)
                }
            }
        }
        .frame(height: height + tickSpace + 4)
        .accessibilityHidden(true)
    }
}

/// "3 h 25 m left", "Starts 9:00", "Past 16:45".
func timeLeft(_ line: DayLine, at now: Date) -> String {
    let clock = Date.FormatStyle(date: .omitted, time: .shortened)
    guard let left = line.leftSec(at: now) else { return "Starts \(line.planFrom.formatted(clock))" }
    return left >= 60 ? "\(spokenTime(left)) left" : "Past \(line.planTo.formatted(clock))"
}

/// "1 h 05 m", "50 m".
func spokenTime(_ sec: Int) -> String {
    let m = max(0, sec) / 60
    return m < 60 ? "\(m) m" : String(format: "%d h %02d m", m / 60, m % 60)
}

func doneText(_ line: DayLine) -> String { line.total == 0 ? "No tasks yet" : "\(line.done) of \(line.total) done" }
