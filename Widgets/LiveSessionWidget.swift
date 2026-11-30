import ActivityKit
import WidgetKit
import SwiftUI
import Core

struct LiveSessionWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StintActivityAttributes.self) { ctx in
            LockScreen(state: ctx.state)
                .activityBackgroundTint(Look(ctx.state.status).ground).activitySystemActionForegroundColor(Look(ctx.state.status).figure)
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Text(ctx.state.projectName).font(.stintFixed(17, .semibold)).lineLimit(1) }
                DynamicIslandExpandedRegion(.trailing) { Clock(state: ctx.state).font(.dial(34)).frame(maxWidth: 110, alignment: .trailing) }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(Look.words(ctx.state)).font(.stintFixed(17)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Text(ctx.state.projectName.prefix(8)).font(.stintFixed(15, .bold)).foregroundStyle(Theme.signal).lineLimit(1)
            } compactTrailing: {
                Clock(state: ctx.state).font(.stintFixed(15, .bold)).foregroundStyle(Theme.signal).frame(maxWidth: 56)
            } minimal: {
                Image(systemName: ctx.state.icon ?? "timer").foregroundStyle(Theme.signal)
            }
            .keylineTint(Theme.signal)
        }
    }
}

/// Ground and figures by state, the same as the dial in the app.
private struct Look {
    let ground: Color, figure: Color
    init(_ s: LiveSessionState.Status) {
        switch s {
        case .focused: (ground, figure) = (Theme.signal, Theme.ink)
        case .offTask: (ground, figure) = (Theme.ink, Theme.signal)
        case .onBreak, .paused: (ground, figure) = (Theme.grey, Theme.ink)
        case .ended: (ground, figure) = (Theme.paper, Theme.ink)
        }
    }

    static func words(_ s: LiveSessionState) -> String {
        switch s.status {
        case .focused: s.taskTitle ?? "Focused"
        case .offTask: "Off task"
        case .onBreak: "On break"
        case .paused: "Paused"
        case .ended: "Stopped"
        }
    }
}

private struct LockScreen: View {
    let state: LiveSessionState
    /// The phone's own copy of the day: pushes from the Mac don't carry it.
    private var day: DayLine? {
        let s = SnapshotStore.defaultURL.flatMap(SnapshotStore.read(from:))
        return s?.asOf(.now, calendar: PeriodCalendar(timeZone: .current)).day
    }

    var body: some View {
        let look = Look(state.status)
        VStack(spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.projectName).font(.stintFixed(15, .semibold)).lineLimit(1)
                    Text(Look.words(state)).font(.stintFixed(17, .bold)).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Clock(state: state).font(.dial(64)).minimumScaleFactor(0.4).lineLimit(1)
                    .frame(maxWidth: 170, alignment: .trailing).padding(.vertical, -8)
            }
            if let l = day {
                DayLineBar(line: l, height: 12, ink: look.figure, ticks: false, live: state.countFromDate.map { (since: $0, ground: look.ground) })
                HStack { Text(clockText(l.from)); Spacer(); Text(doneText(l)); Spacer(); Text(clockText(l.to)) }
                    .font(.stintFixed(15)).lineLimit(1)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .foregroundStyle(look.figure)
        .environment(\.colorScheme, .light)
    }
}

/// Counts up from the stint's start without pushes. Stopped (break, paused, off task): a still focused-time number.
private struct Clock: View {
    let state: LiveSessionState
    var body: some View {
        Group {
            if let from = state.countFromDate { Text(from, style: .timer) } else { Text(runningText(state.focusedSec)) }
        }
        .multilineTextAlignment(.trailing)
    }
}
