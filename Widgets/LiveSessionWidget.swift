import ActivityKit
import WidgetKit
import SwiftUI
import Core

struct LiveSessionWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StintActivityAttributes.self) { ctx in
            LockScreen(state: ctx.state).padding().activityBackgroundTint(LockScreen.ground).activitySystemActionForegroundColor(.white)
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Text(ctx.state.projectName).font(.headline).lineLimit(1) }
                DynamicIslandExpandedRegion(.trailing) { Clock(state: ctx.state).font(.title3) }
                DynamicIslandExpandedRegion(.bottom) {
                    if let t = ctx.state.taskTitle { Text(t).font(.callout).lineLimit(1) } else { Status(state: ctx.state) }
                }
            } compactLeading: {
                Image(systemName: symbol(ctx.state.status)).foregroundStyle(statusTint(ctx.state.status))
            } compactTrailing: {
                Clock(state: ctx.state).frame(maxWidth: 52)
            } minimal: {
                Image(systemName: symbol(ctx.state.status)).foregroundStyle(statusTint(ctx.state.status))
            }
        }
    }
}

private struct LockScreen: View {
    let state: LiveSessionState
    static let ground = Color(hex: "#0E1622")
    /// The phone's own copy of the day: pushes from the Mac don't carry it.
    private var day: DayLine? {
        let s = SnapshotStore.defaultURL.flatMap(SnapshotStore.read(from:))
        return s?.asOf(.now, calendar: PeriodCalendar(timeZone: .current)).day
    }

    var body: some View {
        VStack(spacing: 10) {
            session
            if let l = day { dayLine(l) }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private func dayLine(_ l: DayLine) -> some View {
        let clock = Date.FormatStyle(date: .omitted, time: .shortened)
        let live = state.countFromDate.map { (since: $0, color: Color(hex: PictureColor.readable(state.colorHex))) }
        var bright = l
        bright.stretches = l.stretches.map { .init(start: $0.start, end: $0.end, colorHex: PictureColor.readable($0.colorHex)) }
        return VStack(spacing: 2) {
            DayLineBar(line: bright, now: .now, height: 14, track: Color(hex: "#34404F"), live: live, tickSpace: 10)
            HStack {
                Text(l.from.formatted(clock)); Spacer(); Text(doneText(l)); Spacer(); Text(l.to.formatted(clock))
            }
            .font(.caption).foregroundStyle(Color(hex: "#D5DEE8"))
        }
        .accessibilityElement(children: .combine)
    }

    private var session: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: state.icon ?? "circle.fill").foregroundStyle(Color(hex: state.colorHex))
                    Text(state.projectName).font(.headline).lineLimit(1)
                }
                if let t = state.taskTitle { Text(t).font(.subheadline).lineLimit(1) }
                Status(state: state)
            }
            Spacer()
            Clock(state: state).font(.system(size: 34, weight: .semibold))
        }
    }
}

/// Counts up from the stretch start without pushes. Stopped (break, paused, off task): a still focused-time number.
private struct Clock: View {
    let state: LiveSessionState
    var body: some View {
        Group {
            if let from = state.countFromDate {
                Text(from, style: .timer)
            } else if state.status == .ended {
                Image(systemName: "checkmark.circle.fill")
            } else {
                Text(remainingText(state.focusedSec))
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
    }
}

private struct Status: View {
    let state: LiveSessionState
    var body: some View {
        Text(label(state.status)).font(.caption.weight(.semibold)).foregroundStyle(statusTint(state.status))
    }
}

private func label(_ s: LiveSessionState.Status) -> String {
    switch s {
    case .focused: "Focused"
    case .offTask: "Off task"
    case .onBreak: "On break"
    case .paused: "Paused"
    case .ended: "Stopped"
    }
}

private func symbol(_ s: LiveSessionState.Status) -> String {
    switch s {
    case .focused: "timer"
    case .offTask: "exclamationmark.circle"
    case .onBreak: "cup.and.saucer"
    case .paused: "pause.circle"
    case .ended: "checkmark.circle"
    }
}

private func statusTint(_ s: LiveSessionState.Status) -> Color { s == .offTask ? Theme.warn : .accentColor }
