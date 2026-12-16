import SwiftUI
import SwiftData
import StintData
import Core

/// One screen, the day's timeline (decision 47). Settings is a sheet from the gear; Speak and the reminders open the
/// conversation over the lower half; winding down can end with the day's picture.
struct RootView: View {
    @Environment(PhoneSync.self) private var sync
    @Environment(Pings.self) private var pings
    @Environment(\.modelContext) private var ctx
    @State private var talk: TalkModel?
    @State private var settings = false
    @State private var picture = false
    private var signedIn: Bool { if case .signedIn = sync.state { true } else { false } }

    var body: some View {
        content
            .background(Theme.paper.ignoresSafeArea())
            .foregroundStyle(Theme.ink).tint(Theme.ink).font(.stint())
            .onChange(of: signedIn, initial: true) { was, now in
                // Launch starts signed out until the session resumes: only a real sign-out clears the pings.
                if now { pings.start() } else if was { pings.stop(); talk = nil; settings = false }
            }
            .task(id: Trigger(route: pings.route, ready: signedIn)) { await follow() }
    }

    private struct Trigger: Equatable { var route: Ping?; var ready: Bool }

    /// The morning reminder opens planning, the evening one winding down; not over a conversation already open.
    private func follow() async {
        guard let ping = pings.route, signedIn else { return }
        if talk == nil {
            if settings || picture {
                settings = false; picture = false
                // ponytail: SwiftUI drops a presentation made mid-dismissal; a fixed wait outlasts the animation
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled else { return }
            }
            open(ping == .morning ? .plan : .windDown)
        }
        pings.route = nil
    }

    private func open(_ mode: TalkMode) {
        guard talk == nil else { return }
        talk = TalkModel(mode: mode, source: sync, ask: { [sync] in try await sync.planDay($0) }, stints: { [sync] in sync.pastStints })
    }

    @ViewBuilder private var content: some View {
        if signedIn {
            DayScreen(source: sync, settings: { settings = true }, openSpeak: { open(.plan) }, talking: talk != nil,
                      panel: talk.map { m in AnyView(TalkView(model: m, close: { talk = nil }, share: { picture = true })) }) { PhoneStrip() }
                .fullScreenCover(isPresented: $picture) {
                    SharePicture(title: "Share today’s picture", namesKey: "day.names", dismissTitle: "Not now", close: { picture = false }) {
                        GoalsPicture(date: .now, tasks: doneToday, names: $0)
                    }
                    .foregroundStyle(Theme.ink).tint(Theme.ink).font(.stint())
                }
                .sheet(isPresented: $settings) {
                    SettingsSheet().foregroundStyle(Theme.ink).tint(Theme.ink).font(.stint()).presentationBackground(Theme.paper)
                }
        } else { SignInView() }
    }

    private var doneToday: [TaskItem] {
        ((try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.doneAt != nil && $0.deletedAt == nil }))) ?? [])
            .filter { Calendar.current.isDateInToday($0.doneAt!) }.sorted { $0.doneAt! < $1.doneAt! }
    }
}

/// The strip (decision 55): what is tracked right now, by the Mac or by this phone. Its own second timer.
struct PhoneStrip: View {
    @Environment(PhoneSync.self) private var sync
    @Environment(\.modelContext) private var ctx

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let now = max(tl.date, .now)
            VStack(spacing: 0) {
                if let r = sync.running { running(r, now) } else {
                    Strip(tone: .paper, title: "Not tracking") {
                        Button("Start") { sync.startUntitled() }.disabled(sync.waiting).accessibilityLabel("Start without a task")
                    }
                }
                if let note = sync.commandStatus {
                    Text(note).font(.stint(15)).foregroundStyle(Theme.soft).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 4)
                }
            }
        }
    }

    @ViewBuilder private func running(_ r: RunningSession, _ now: Date) -> some View {
        let task = Ledger.task(ctx, r.firstTaskID), title = task?.shownTitle ?? "Tracking"
        let group = task.map { $0.project?.name ?? WidgetSnapshot.noGroupName }, figure = runningText(sync.dial(at: now)?.sec ?? 0, of: task)
        if r.isStale(at: now) {
            Strip(tone: .grey, title: "Your Mac isn’t responding", group: "Last seen \(clockText(r.lastSeen))") {
                // ponytail: a stint from a Mac without tasks can't be taken over; gone once both run this build.
                Button("Track on iPhone") { if let t = r.firstTaskID { send(.switchTo(taskID: t)) } }.disabled(sync.waiting || r.firstTaskID == nil)
                stop
            }
        } else if r.onBreak {
            let since = r.events.last { $0.type == .breakStart }?.at ?? now
            Strip(tone: .grey, title: "On break", group: title, figure: runningText(Int(now.timeIntervalSince(since)))) {
                Button("Resume") { send(.breakEnd) }.disabled(sync.waiting)
                stop
            }
        } else if r.paused {
            Strip(tone: .grey, title: title, group: "Away from your Mac", figure: figure) { stop }
        } else if r.offTask {
            let e = r.events.last { $0.type == .offtaskStart }
            Strip(tone: .ink, title: "Off task", group: e?.detail?["domain"], figure: runningText(Int(now.timeIntervalSince(e?.at ?? now)))) { stop }
        } else {
            Strip(tone: .signal, title: title, group: group, figure: figure) { stop }
        }
    }

    private var stop: some View { Button("Stop") { send(.stop) }.disabled(sync.waiting).accessibilityLabel("Stop tracking") }
    private func send(_ c: SessionCommand) { Task { await sync.send(c) } }
}

/// Covers and sheets: leave on the left, title, one more word on the right.
struct TopRow<Trailing: View>: View {
    let title: String
    let leave: String
    let close: () -> Void
    @ViewBuilder var trailing: Trailing
    var body: some View {
        ZStack {
            Text(title).font(.stint(17, .semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
            HStack { Button(leave, action: close).buttonStyle(WordStyle(weight: .regular)); Spacer(); trailing }
        }
        .padding(.horizontal, 16)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .background(Theme.paper)
    }
}
