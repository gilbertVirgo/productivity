import SwiftUI
import StintData

/// `plan` makes the day's plan (or shows its picture); `speak` adds tasks to whatever is there already.
enum Cover: String, Identifiable { case plan, speak, windDown; var id: String { rawValue } }
enum Screen { case day, week }
enum PhoneSheet: Hashable, Identifiable {
    case settings, newProject, time(TimeForm)
    var id: Self { self }
    /// What is up once `form` has closed itself: another sheet may have come up since.
    static func after(_ form: TimeForm, _ up: PhoneSheet?) -> PhoneSheet? { up == .time(form) ? nil : up }
}

/// Day and Week; Settings is a sheet; speaking, planning and wind-down are full-screen covers.
struct RootView: View {
    @Environment(PhoneSync.self) private var sync
    @Environment(Pings.self) private var pings
    @Environment(\.modelContext) private var ctx
    @State private var cover: Cover?
    @State private var sheet: PhoneSheet?
    @State private var screen = Screen.day
    @State private var created: Project?
    private var signedIn: Bool { if case .signedIn = sync.state { true } else { false } }
    /// A ping waits while someone is dictating, or mid-project.
    private var waits: Bool { pings.busy || sheet == .newProject }

    var body: some View {
        content
            .background(Theme.paper.ignoresSafeArea())
            .foregroundStyle(Theme.ink).tint(Theme.ink).font(.stint())
            .onChange(of: signedIn, initial: true) { was, now in
                // Launch starts signed out until the session resumes: only a real sign-out clears the pings.
                if now { pings.start() } else if was { pings.stop(); cover = nil; sheet = nil; screen = .day }
            }
            .task(id: Trigger(route: pings.route, ready: signedIn && !waits)) { await follow() }
    }

    private struct Trigger: Equatable { var route: Ping?; var ready: Bool }

    private func follow() async {
        guard let ping = pings.route, signedIn, !waits else { return }
        let want: Cover = ping == .morning ? .plan : .windDown
        if cover != want {
            if cover != nil || sheet != nil {
                cover = nil; sheet = nil
                // ponytail: SwiftUI drops a presentation made mid-dismissal; a fixed wait outlasts the animation
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled else { return }
            }
            cover = want
        }
        pings.route = nil
    }

    @ViewBuilder private var content: some View {
        if signedIn {
            Group {
                switch screen {
                case .day:
                    BoardView(cover: $cover, nav: nav, newProject: { created = Project.makeNew(in: ctx); ctx.saveLogged(); sheet = .newProject },
                              openForm: { sheet = .time($0) })
                case .week:
                    WeekView(windDown: { cover = .windDown })
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            nav.background(Theme.paper).overlay(alignment: .top) { Theme.line.frame(height: 1) }
                        }
                }
            }
            .fullScreenCover(item: $cover) { c in
                Group {
                    switch c {
                    case .plan: PlanDayView(close: { cover = nil })
                    case .speak: PlanDayView(adding: true, close: { cover = nil })
                    case .windDown: WindDownView(close: { cover = nil })
                    }
                }
                .foregroundStyle(Theme.ink).tint(Theme.ink).font(.stint())
            }
            .sheet(item: $sheet) { s in
                Group {
                    switch s {
                    case .settings: SettingsSheet()
                    case .time(let form): TimeSheet(form: form) { sheet = .after(form, sheet) }
                    case .newProject: if let created { NavigationStack { ProjectEditorView(project: created, isNew: true, close: { sheet = nil }) } }
                    }
                }
                .foregroundStyle(Theme.ink).tint(Theme.ink).font(.stint()).presentationBackground(Theme.paper)
            }
        } else { SignInView() }
    }

    private var nav: NavRow { NavRow(screen: $screen, speak: { cover = .speak }) { sheet = .settings } }
}

/// The last row of both screens: a tab bar. Day and Week switch screens; Settings opens its sheet.
/// The current tab: filled icon, ink, bold. The others: outline icon, soft.
/// Speak sits between them as an ink key, standing a little proud of the bar: it acts, it doesn't switch.
struct NavRow: View {
    @Binding var screen: Screen
    let speak: () -> Void
    let settings: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            tab("Day", "list.bullet.rectangle", on: screen == .day) { screen = .day }
            tab("Week", "chart.bar", on: screen == .week) { screen = .week }
            speakKey
            tab("Settings", "gearshape", on: false, action: settings)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var speakKey: some View {
        Button(action: speak) {
            VStack(spacing: 2) {
                Image(systemName: "mic.fill").font(.system(size: 22, weight: .semibold)).frame(height: 26)
                Text("Speak").font(.stint(13, .semibold))
            }
            .foregroundStyle(Theme.paper)
            .frame(width: 64, height: 64)
            .background(Theme.ink)
            .offset(y: -10)
            .frame(maxWidth: .infinity, minHeight: 49)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Speak")
        .accessibilityHint("Say tasks, or time you’ve already spent")
    }

    private func tab(_ title: String, _ symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: on ? symbol + ".fill" : symbol).font(.system(size: 20, weight: on ? .semibold : .regular)).frame(height: 24)
                Text(title).font(.stint(13, on ? .bold : .regular))
            }
            .foregroundStyle(on ? Theme.ink : Theme.soft)
            .frame(maxWidth: .infinity, minHeight: 49)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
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
