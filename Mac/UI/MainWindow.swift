import StintData
import SwiftUI
import SwiftData
import Core

enum MainSection: String, CaseIterable, Identifiable {
    case day = "Day", week = "Week", settings = "Settings"
    var id: String { rawValue }
}

struct MainWindow: View {
    @State private var section = MainSection.day
    @State private var speaking = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(MainSection.allCases) { s in
                    // Day, Week, Speak, Settings: the phone's tab bar. Speak acts; it isn't a place.
                    if s == .settings { SpeakKey(width: nil) { section = .day; speaking = true }.padding(.vertical, 8) }
                    tab(s)
                }
                Spacer()
            }
            .padding(.horizontal, 16).padding(.top, 48).frame(width: 140)
            Theme.line.frame(width: 1)
            Group {
                switch section {
                case .day: DayScreen(speaking: $speaking)
                case .week: WeekScreen()
                case .settings: SettingsScreen()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea()
        .frame(minWidth: 900, minHeight: 600)
        .stintLook()
    }

    /// Drawn like the phone's tab bar: icon and word; the current one filled, ink, bold, the others soft.
    private func tab(_ s: MainSection) -> some View {
        let on = section == s
        let symbol = switch s {
        case .day: "list.bullet.rectangle"
        case .week: "chart.bar"
        case .settings: "gearshape"
        }
        return Button { section = s } label: {
            HStack(spacing: 10) {
                Image(systemName: on ? symbol + ".fill" : symbol).font(.system(size: 16, weight: on ? .semibold : .regular)).frame(width: 20)
                Text(s.rawValue).font(.stint(15, on ? .bold : .regular))
            }
            .foregroundStyle(on ? Theme.ink : Theme.soft)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension View {
    func stintLook() -> some View {
        font(.stint(15)).foregroundStyle(Theme.ink).tint(Theme.ink).textFieldStyle(.plain).background(Theme.paper.ignoresSafeArea())
    }
}

/// The menu bar panel with more room.
private struct DayScreen: View {
    @Environment(AppState.self) private var app
    @Query private var tasks: [TaskItem]
    @Query(filter: #Predicate<Project> { $0.archivedAt == nil }, sort: \Project.name) private var projects: [Project]
    @Binding var speaking: Bool
    @State private var form: TimeForm?
    @State private var drawn = Date.now

    var body: some View {
        let _ = app.drew("screen")
        let board = Board.make(tasks: tasks, trackedProjectID: app.running?.projectID, now: max(drawn, .now), calendar: PeriodCalendar(timeZone: .current))
        VStack(spacing: 0) {
            MacDial(current: board.current, projects: projects, size: 176, top: 28) { form = app.earlier.map { .earlier($0.id) } }
            MacDayLine(tasks: tasks, drawn: drawn, stints: projects.isEmpty ? nil : { form = .stints }).padding(16)
            ZStack {
                VStack(spacing: 0) {
                    ScrollView { MacTaskList(board: board, projects: projects) { form = .add }.padding(.horizontal, 16) }
                    Theme.line.frame(height: 1)
                    MacQuickAdd(projects: projects, defaultProjectID: board.current?.project?.id ?? app.running?.projectID)
                        .padding(.horizontal, 16).frame(height: 48)
                }
                .away(form != nil || speaking)
                if let form { ScrollView { MacTimeForm(form: form, projects: projects) { self.form = nil } } }
                else if speaking { ScrollView { MacSpeakForm(projects: projects) { speaking = false }.padding(.horizontal, 16).frame(maxWidth: 592, alignment: .leading) }.frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
        .onAppear { app.now = Date(); drawn = app.now }
        .onChange(of: form) { _, f in if f != nil { speaking = false } }
        .onChange(of: speaking) { _, on in if on { form = nil } }
        .onDisappear { form = nil; speaking = false } // a closed window keeps its state too
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in drawn = .now }
    }
}

struct WeekScreen: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var ctx
    @Query(filter: #Predicate<Project> { $0.archivedAt == nil }, sort: \Project.name) private var projects: [Project]
    @Query private var allProjects: [Project]
    @Query private var sessions: [SessionRecord]   // observed so numbers refresh when a session closes
    @Query(sort: \GoalResultRecord.periodStart, order: .reverse) private var results: [GoalResultRecord]

    private let cal = PeriodCalendar(timeZone: .current)

    var body: some View {
        let _ = app.changes
        let week = cal.weekInterval(containing: app.now)
        let summaries = Ledger.summaries(ctx, since: week.start)
        let secs = projects.map { focused($0, summaries, week) }
        let planned = projects.compactMap(\.weeklyHoursGoal).reduce(0, +)
        VStack(spacing: 0) {
            Dial(tone: .paper, left: "This week", right: weekRange(week), figure: spentText(secs.reduce(0, +)),
                 task: planned > 0 ? "of \(goalText(Int(planned * 3600))) planned" : "No weekly goals yet", size: 152)
                .padding(.top, 28)
            ScrollView {
                HStack(alignment: .top, spacing: 40) {
                    VStack(alignment: .leading, spacing: 18) {
                        Heading("This week").padding(.bottom, -12)
                        if projects.isEmpty { Text("Add a project in Settings to see your week.") }
                        ForEach(Array(zip(projects, secs)), id: \.0.id) { p, s in
                            GoalBar(name: p.name, sec: s, goalSec: p.weeklyHoursGoal.map { Int($0 * 3600) })
                        }
                    }
                    .frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 22) {
                        let past = weekResults(results)
                        if past.isEmpty {
                            VStack(spacing: 0) { Heading("Last week"); Row(opens: true) { Text("Results appear after a week with goals closes.") } }
                        }
                        ForEach(past) { w in
                            VStack(spacing: 0) {
                                Heading(weekTitle(w.weekStart, now: app.now))
                                ForEach(Array(w.results.enumerated()), id: \.element.id) { i, r in
                                    ResultRow(result: r, name: allProjects.first { $0.id == r.projectID }?.name ?? "Project", opens: i == 0)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 16).padding(.vertical, 24)
            }
        }
        .onAppear { app.now = Date() }
    }

    private func focused(_ p: Project, _ summaries: [SessionSummary], _ week: DateInterval) -> Int {
        var sec = focusedSec(summaries, projectID: p.id, in: week)
        if let e = app.tracker.engine, app.project?.id == p.id, e.startedAt >= week.start, e.startedAt < week.end {
            sec += e.totals(at: app.now).focusedSec
        }
        if let r = app.phone, r.projectID == p.id, r.startedAt >= week.start, r.startedAt < week.end { sec += r.totals(at: app.now).focusedSec }
        return sec
    }
}

/// Projects, friends and account in one list; the chosen one on the right.
struct SettingsScreen: View {
    private enum Pane: Hashable { case project(UUID), friends, account }
    @Environment(\.modelContext) private var ctx
    @Environment(SyncCoordinator.self) private var sync
    @Query(filter: #Predicate<Project> { $0.archivedAt == nil }, sort: \Project.createdAt) private var projects: [Project]
    @State private var pane: Pane?

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(spacing: 0) {
                        Heading("Projects")
                        ForEach(Array(projects.enumerated()), id: \.element.id) { i, p in
                            item(.project(p.id)) {
                                Row(opens: i == 0, bold: false) {
                                    Text(p.name).font(.stint(15, shown == .project(p.id) ? .bold : .regular)).lineLimit(1)
                                } value: { opens(p.weeklyHoursGoal.map { "\(goalText(Int($0 * 3600))) a week" } ?? "No goal") }
                                .overlay(alignment: .leading) { ProjectIcon(name: p.name, icon: p.icon, size: 15).frame(width: 24, alignment: .leading) }
                            }
                        }
                        Button {
                            let p = Project.makeNew(in: ctx)
                            ctx.saveLogged()
                            pane = .project(p.id)
                        } label: { Row(opens: projects.isEmpty) { Text("New project").font(.stint(15, .semibold)).underline() }.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                    }
                    VStack(spacing: 0) {
                        item(.friends) { Row("Friends", opens: true, bold: shown == .friends) { Text("Shared links") } value: { opens(nil) } }
                        item(.account) { Row("Account", opens: true, bold: shown == .account) { Text(accountText).lineLimit(1) } value: { opens(nil) } }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 44).padding(.bottom, 16)
            }
            .frame(width: 320)
            Theme.line.frame(width: 1)
            ScrollView {
                Group {
                    switch shown {
                    case .project(let id): if let p = projects.first(where: { $0.id == id }) { ProjectEditor(project: p) { pane = nil }.id(p.id) }
                    case .friends: FriendsView()
                    case .account, nil: AccountView()
                    }
                }
                .padding(.horizontal, 24).padding(.top, 44).padding(.bottom, 24)
                .frame(maxWidth: 560, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var shown: Pane? {
        if case .project(let id) = pane, !projects.contains(where: { $0.id == id }) { return projects.first.map { .project($0.id) } }
        return pane ?? projects.first.map { .project($0.id) }
    }

    private var accountText: String {
        guard case .signedIn = sync.state else { return "Not signed in" }
        return sync.lastError == nil ? "Signed in" : "Not synced"
    }

    /// A row's value, then the chevron that says it opens a pane.
    private func opens(_ value: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) { if let value { Text(value) }; Chevron.opens() }
    }

    private func item(_ p: Pane, @ViewBuilder _ label: () -> some View) -> some View {
        Button { pane = p } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityAddTraits(shown == p ? .isSelected : [])
    }
}
