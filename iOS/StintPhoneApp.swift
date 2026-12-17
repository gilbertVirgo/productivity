import SwiftUI
import SwiftData
import StintData
import BackgroundTasks

@main
struct StintPhoneApp: App {
    let container: ModelContainer
    @State private var sync: PhoneSync
    @State private var pings: Pings
    @Environment(\.scenePhase) private var phase

    init() {
        let c: ModelContainer
        do { c = try ModelContainer(for: Schema(StintSchema.models)) } catch { fatalError("store: \(error)") }
        container = c
        let s = PhoneSync(context: c.mainContext), p = Pings()
        p.onReminder = { await s.answerReminder($0) }
        p.onPlan = { await s.answerPlan($0, task: $1) }
        s.onPlanAlerts = { p.plan($0) }
        _sync = State(initialValue: s)
        _pings = State(initialValue: p)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(sync)
                .environment(pings)
                .modelContainer(container)
                .onChange(of: phase) { _, p in
                    // .inactive is transient (control centre, app switcher): keep realtime through it.
                    if p == .active { pings.reschedule(); Task { await sync.setActive(true) } }
                    else if p == .background { Self.scheduleRefresh(); Task { await sync.setActive(false) } }
                }
        }
        .backgroundTask(.appRefresh(Self.refreshID)) {
            Self.scheduleRefresh()
            await sync.backgroundRefresh()
        }
    }

    nonisolated static let refreshID = "dev.stint.ios.refresh"
    /// iOS decides when it actually runs.
    nonisolated static func scheduleRefresh() {
        let r = BGAppRefreshTaskRequest(identifier: refreshID)
        r.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }
}
