import StintData
import SwiftUI
import SwiftData
import Core

/// The window: the day's timeline, full width, no sidebar (decision 57). The conversation opens as a right-hand column.
struct MainWindow: View {
    @Environment(AppState.self) private var app
    @Environment(SyncCoordinator.self) private var sync
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @State private var talk: TalkModel?

    var body: some View {
        HStack(spacing: 0) {
            DayScreen(source: app, settings: { openSettings() }, openSpeak: { app.talk = .plan }, talking: talk != nil,
                      week: { openWindow(id: "week") }) { MacStrip() }
                .padding(.top, 28) // the window's own buttons
                .frame(maxWidth: .infinity)
            if let talk {
                Theme.line.frame(width: 1)
                TalkView(model: talk, thread: true, close: { app.talk = nil }).frame(width: 400).padding(.top, 28)
            }
        }
        .ignoresSafeArea()
        .frame(minWidth: 720, minHeight: 600)
        .stintLook()
        .onAppear { app.now = Date() }
        .onChange(of: app.talk, initial: true) { _, mode in
            talk = mode.map { [app, sync] in
                TalkModel(mode: $0, source: app, ask: { try await sync.planDay($0) },
                          stints: { ((try? app.context.fetch(FetchDescriptor<SessionRecord>())) ?? []).map { ($0.firstTaskID, $0.focusedSec) } },
                          opener: app.talkOpener)
            }
            app.talkOpener = nil
        }
    }
}

/// This week's time by group, its own window (opened by Week in the day's header).
struct WeekWindow: View {
    @Environment(AppState.self) private var app
    var body: some View {
        TimelineView(.everyMinute) { tl in
            ScrollView { WeekTotals(rows: app.weekTotals(now: tl.date), now: tl.date).padding(24).padding(.top, 12) }
        }
        .frame(minWidth: 360, minHeight: 300)
        .stintLook()
    }
}

extension View {
    func stintLook() -> some View {
        font(.stint(15)).foregroundStyle(Theme.ink).tint(Theme.ink).textFieldStyle(.plain).background(Theme.paper.ignoresSafeArea())
    }
}

/// Settings, its own window (sMacSettings): groups, workday and account on the left, the chosen one on the right.
struct SettingsScreen: View {
    private enum Pane: Hashable { case project(UUID), account }
    @Environment(\.modelContext) private var ctx
    @Environment(SyncCoordinator.self) private var sync
    @Query(filter: #Predicate<Project> { $0.archivedAt == nil }, sort: \Project.createdAt) private var projects: [Project]
    @State private var pane: Pane?
    @State private var start = Workday.start
    @State private var end = Workday.end

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Settings").font(.stint(26, .bold)).accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) {
                        Heading("Groups")
                        ForEach(Array(projects.enumerated()), id: \.element.id) { i, p in
                            item(.project(p.id)) {
                                Row(opens: i == 0, bold: false) {
                                    Text(p.name).font(.stint(15, shown == .project(p.id) ? .bold : .regular)).lineLimit(1)
                                } value: { Chevron.opens() }
                                .overlay(alignment: .leading) { ProjectIcon(name: p.name, icon: p.icon, size: 15).frame(width: 24, alignment: .leading) }
                            }
                        }
                        Button {
                            let p = Project.makeNew(in: ctx)
                            ctx.saveLogged()
                            pane = .project(p.id)
                        } label: { Row(opens: projects.isEmpty) { Text("New group").font(.stint(15, .semibold)).underline() }.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                    }
                    Row("Workday", opens: true) {
                        HStack(spacing: 6) { time("Starts", $start, Workday.startKey); Text("to"); time("Ends", $end, Workday.endKey) }
                    }
                    item(.account) { Row("Account", opens: true, bold: shown == .account) { Text(accountText).lineLimit(1) } value: { Chevron.opens() } }
                }
                .padding(.horizontal, 16).padding(.top, 32).padding(.bottom, 16)
            }
            .frame(width: 320)
            Theme.line.frame(width: 1)
            ScrollView {
                Group {
                    switch shown {
                    case .project(let id): if let p = projects.first(where: { $0.id == id }) { ProjectEditor(project: p) { pane = nil }.id(p.id) }
                    case .account, nil: AccountView()
                    }
                }
                .padding(.horizontal, 24).padding(.top, 32).padding(.bottom, 24)
                .frame(maxWidth: 560, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 860, minHeight: 560)
        .stintLook()
    }

    private var shown: Pane? {
        if case .project(let id) = pane, !projects.contains(where: { $0.id == id }) { return projects.first.map { .project($0.id) } }
        return pane ?? projects.first.map { .project($0.id) }
    }

    private var accountText: String {
        guard case .signedIn = sync.state else { return "Not signed in" }
        return sync.lastError == nil ? "Signed in" : "Not synced"
    }

    private func time(_ label: String, _ m: Binding<Int>, _ key: String) -> some View {
        DatePicker(label, selection: Binding(
            get: { Calendar.current.startOfDay(for: .now).addingTimeInterval(Double(m.wrappedValue) * 60) },
            set: {
                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                m.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
                UserDefaults.standard.set(m.wrappedValue, forKey: key)
            }), displayedComponents: .hourAndMinute).labelsHidden().datePickerStyle(.field).fixedSize()
    }

    private func item(_ p: Pane, @ViewBuilder _ label: () -> some View) -> some View {
        Button { pane = p } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityAddTraits(shown == p ? .isSelected : [])
    }
}
