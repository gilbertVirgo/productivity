import SwiftUI
import SwiftData
import Core
import StintData

/// Settings, one page (decision 53): Groups, Workday, Reminders, Account.
struct SettingsSheet: View {
    @Environment(PhoneSync.self) private var sync
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var ctx
    @Query(filter: #Predicate<Project> { $0.archivedAt == nil }, sort: \Project.createdAt) private var projects: [Project]
    @State private var path: [Project] = []
    @State private var createdID: UUID?

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                HStack {
                    Text("Settings").font(.stint(26, .bold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Close") { dismiss() }.buttonStyle(WordStyle())
                }
                .padding(.horizontal, 16).padding(.top, 8)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        VStack(spacing: 0) {
                            Heading("Groups")
                            ForEach(Array(projects.enumerated()), id: \.element.id) { i, p in
                                Button { createdID = nil; path.append(p) } label: {
                                    ProjectRow(project: p, opens: i == 0)
                                }
                                .buttonStyle(.plain)
                            }
                            Button {
                                let p = Project.makeNew(in: ctx); ctx.saveLogged()
                                createdID = p.id; path.append(p)
                            } label: { Row(opens: projects.isEmpty, bold: false) { Text("New group").fontWeight(.semibold).underline() }.contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                        }
                        WorkdaySection()
                        RemindersSection()
                        AccountSection()
                        Text("Off Mac and on-task apps and websites are set on your Mac.").font(.stint(15)).foregroundStyle(Theme.soft)
                    }
                    .padding(16)
                }
            }
            .background(Theme.paper)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Project.self) { p in ProjectEditorView(project: p, isNew: p.id == createdID, close: { dismiss() }) }
        }
    }
}

private struct ProjectRow: View {
    let project: Project
    let opens: Bool
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        Row(opens: opens) {
            Text(project.name)
        } value: {
            Chevron.opens(size: 17)
        }
        .overlay(alignment: .leading) {
            if !type.isAccessibilitySize { ProjectIcon(name: project.name, icon: project.icon, size: 18).frame(width: 28, alignment: .leading) }
        }
        .contentShape(Rectangle())
    }
}

/// Settings › Project.
struct ProjectEditorView: View {
    @Bindable var project: Project
    var isNew = false
    let close: () -> Void
    @Environment(PhoneSync.self) private var sync
    @Environment(\.dismiss) private var dismiss
    @State private var confirmArchive = false

    private func edit<T>(_ kp: ReferenceWritableKeyPath<Project, T>) -> Binding<T> {
        Binding(get: { project[keyPath: kp] }, set: { project[keyPath: kp] = $0; project.updatedAt = .now })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(project.name.isEmpty ? "Group" : project.name).font(.stint(26, .bold)).accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    Row("Name", opens: true, bold: false) { TextField("Name", text: edit(\.name)) }
                    Row("Menu bar") {
                        TextField("Short name", text: Binding(
                            get: { project.shortName ?? "" },
                            set: { project.shortName = $0.isEmpty ? nil : $0; project.updatedAt = .now }),
                                  prompt: Text(project.menuTitle).foregroundStyle(Theme.soft))
                    }
                }
                VStack(spacing: 0) {
                    Heading("Icon")
                    Rule().padding(.bottom, 12)
                    IconPicker(selection: edit(\.icon))
                }
                if !isNew {
                    Button("Archive group") { confirmArchive = true }.buttonStyle(WordStyle(color: Theme.error))
                        .confirmationDialog("Archive \(project.name)?", isPresented: $confirmArchive, titleVisibility: .visible) {
                            Button("Archive group", role: .destructive) {
                                project.archivedAt = .now; project.updatedAt = .now
                                sync.boardChanged(); dismiss()
                            }
                        } message: { Text("Its tasks leave your day. Time already tracked stays.") }
                }
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.paper)
        .foregroundStyle(Theme.ink)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.paper, for: .navigationBar)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(action: close) { Text("Close").underline() }.font(.stint(17, .semibold)) } }
        .onDisappear { sync.boardChanged() }
    }
}

/// Settings › Workday (decision 38): stored here; planning uses it (stage 3).
private struct WorkdaySection: View {
    @State private var start = Workday.start
    @State private var end = Workday.end

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Heading("Workday")
            HStack {
                Text("Hours")
                Spacer()
                picker("Starts", $start, Workday.startKey)
                Text("to")
                picker("Ends", $end, Workday.endKey)
            }
            .padding(.vertical, 6)
            .overlay(alignment: .top) { Rule() }
        }
    }

    private func picker(_ label: String, _ m: Binding<Int>, _ key: String) -> some View {
        DatePicker(label, selection: Binding(
            get: { Calendar.current.startOfDay(for: .now).addingTimeInterval(Double(m.wrappedValue) * 60) },
            set: {
                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                m.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
                UserDefaults.standard.set(m.wrappedValue, forKey: key)
            }), displayedComponents: .hourAndMinute).labelsHidden()
    }
}

/// Settings › Reminders (spec 2026-11-30 §7).
private struct RemindersSection: View {
    @Environment(Pings.self) private var pings
    @Environment(\.openURL) private var openURL
    @State private var times: [Ping: Date] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Heading("Reminders, weekdays")
            Row(pings.on ? "On" : "Off", opens: true) {
                if pings.on && pings.blocked { Text("Notifications are off for Stint, so reminders can’t show.").font(.stint(15)).foregroundStyle(Theme.error) }
            } value: {
                Button(pings.on ? "Turn off" : "Turn on") {
                    pings.on.toggle()
                    if pings.on, pings.status == .notDetermined { Task { await pings.requestPermission() } }
                }
                .buttonStyle(WordStyle(height: 24, cue: .choice))
            }
            if pings.on {
                time("Plan my day", .morning)
                time("Wind down", .evening)
                if pings.status == .notDetermined {
                    Button("Allow notifications") { Task { await pings.requestPermission() } }.buttonStyle(WordStyle())
                }
                if pings.blocked {
                    Button("Allow in iOS Settings") { if let u = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(u) } }.buttonStyle(WordStyle())
                }
            }
        }
    }

    private func time(_ title: String, _ p: Ping) -> some View {
        HStack {
            Text(title)
            Spacer()
            DatePicker(title, selection: Binding(
                get: { times[p] ?? Calendar.current.startOfDay(for: .now).addingTimeInterval(Double(pings.minute(p)) * 60) },
                set: {
                    let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                    times[p] = $0
                    pings.setMinute(p, (c.hour ?? 0) * 60 + (c.minute ?? 0))
                }), displayedComponents: .hourAndMinute).labelsHidden()
        }
        .padding(.vertical, 6)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }
}
