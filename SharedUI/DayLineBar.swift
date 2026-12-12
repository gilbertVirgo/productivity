import SwiftUI
import Core

/// The day as a line: bars of focused work standing on a ruled baseline, a tick per hour.
struct DayLineBar: View {
    let line: DayLine
    var height: CGFloat = 14
    /// The newest stretch is still growing: yellow, outlined unless `outlined` is off (the phone).
    var running = false
    var outlined = true
    var ink = Theme.ink
    var ticks = true
    /// Set by the Live Activity: the stretch running since then grows by itself, over this ground.
    var live: (since: Date, ground: Color)?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .bottomLeading) {
                if let live {
                    // The timer bar is the only thing that moves on the lock screen by itself, so it fills the whole
                    // day and everything before this stretch is painted back over it.
                    ProgressView(timerInterval: line.from...max(line.to, line.from.addingTimeInterval(1)), countsDown: false,
                                 label: { EmptyView() }, currentValueLabel: { EmptyView() })
                        .tint(ink).labelsHidden()
                        .scaleEffect(y: height / 2, anchor: .center).frame(width: w, height: height).clipped()
                    live.ground.frame(width: w * line.position(live.since), height: height)
                }
                if ticks {
                    ForEach(hours, id: \.self) { h in
                        ink.frame(width: 1, height: 8).offset(x: min(w - 1, w * line.position(h)))
                    }
                }
                ForEach(Array(line.stretches.enumerated()), id: \.offset) { i, s in
                    let end = live.map { min(s.end, $0.since) } ?? s.end
                    if end > s.start {
                        bar(running && i == line.stretches.count - 1)
                            .frame(width: max(2, w * (line.position(end) - line.position(s.start))), height: height)
                            .offset(x: min(w - 2, w * line.position(s.start)))
                    }
                }
            }
            .frame(width: w, height: geo.size.height, alignment: .bottomLeading)
        }
        .frame(height: height)
        .padding(.bottom, 2)
        .overlay(alignment: .bottom) { ink.frame(height: 2) }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func bar(_ now: Bool) -> some View {
        if now { Theme.signal.overlay(Rectangle().strokeBorder(outlined ? ink : .clear, lineWidth: 2)) } else { ink }
    }

    private var hours: [Date] {
        let c = Calendar.current
        var out: [Date] = [line.from], d = c.nextDate(after: line.from, matching: DateComponents(minute: 0), matchingPolicy: .nextTime)
        while let h = d, h < line.to, out.count < 25 { out.append(h); d = c.date(byAdding: .hour, value: 1, to: h) }
        return out + [line.to]
    }
}

/// Total, done, the line, and what's left of the day.
struct DayLineView: View {
    let line: DayLine
    let now: Date
    var running = false
    /// Pressing it opens a screen: a chevron after the done count says so.
    var opens = false
    /// For large text sizes. Not on the Mac: shrinking text here sends AppKit into an endless layout pass.
    #if os(macOS)
    private let shrink: CGFloat = 1
    #else
    private let shrink: CGFloat = 0.5
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(spentText(line.focusedSec)).font(.stint(26, .bold)).lineLimit(1).minimumScaleFactor(shrink)
                Spacer(minLength: 12)
                Text(doneText(line)).font(.stint(17)).lineLimit(1).minimumScaleFactor(shrink)
                if opens { Chevron.opens(size: 17) }
            }
            DayLineBar(line: line, running: running)
            HStack {
                Text(clockText(line.from)); Spacer(minLength: 4); Text(timeLeft(line, at: now)); Spacer(minLength: 4); Text(clockText(line.to))
            }
            .font(.stint(15)).lineLimit(1).minimumScaleFactor(shrink)
        }
        .foregroundStyle(Theme.ink)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Today: \(spentText(line.focusedSec)) focused, \(doneText(line)), \(timeLeft(line, at: now))")
    }
}

/// "3h 25m left", "Starts 9:00", "Past 17:00".
func timeLeft(_ line: DayLine, at now: Date) -> String {
    guard let left = line.leftSec(at: now) else { return "Starts \(clockText(line.planFrom))" }
    return left >= 60 ? "\(spentText(left)) left" : "Past \(clockText(line.planTo))"
}

func doneText(_ line: DayLine) -> String { line.total == 0 ? "No tasks yet" : "\(line.done) of \(line.total) done" }
