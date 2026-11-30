import SwiftUI
import SwiftData
import Core
import StintData

/// Ramble → check → goals picture (spec 2026-11-30 §4). Opens on the picture when today is already planned.
struct PlanDayView: View {
    let close: () -> Void
    @Environment(PhoneSync.self) private var sync
    @Environment(Pings.self) private var pings
    @Environment(\.modelContext) private var ctx
    @Query private var tasks: [TaskItem]
    @Query(filter: #Predicate<Project> { $0.archivedAt == nil }, sort: \Project.name) private var projects: [Project]
    @State private var model: DictateModel?
    @State private var added: [UUID] = []
    @State private var newName = ""
    @State private var naming: UUID?

    var body: some View {
        Group {
            if sync.today.isPlanned {
                SharePicture(title: "Share today’s goals", namesKey: "goals.names", dismissTitle: "Not today", close: close) {
                    GoalsPicture(date: .now, tasks: DayPlanning.tasks(sync.today, in: tasks), names: $0)
                }
            } else if let model {
                planning(model)
            } else {
                Color(.systemBackground)
            }
        }
        .task { await begin() }
        .onDisappear { pings.busy = false; model?.startOver() }
    }

    private func begin() async {
        guard model == nil, !sync.today.isPlanned else { return }
        pings.busy = true
        let m = DictateModel(parse: { try await sync.parsePlan($0, projects: $1) })
        m.projects = projects
        model = m
        #if DEBUG
        // The simulator has no on-device speech.
        if let said = ProcessInfo.processInfo.environment["STINT_PLAN_SAY"] {
            m.transcript = said; m.phase = .listening
            try? await Task.sleep(for: .seconds(4))
            m.speechEnded(); return
        }
        #endif
        await m.record()
    }

    @ViewBuilder private func planning(_ m: DictateModel) -> some View {
        NavigationStack {
            Group {
                if m.phase == .review && !m.rows.isEmpty { check(m) } else { ramble(m) }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close) } }
        }
        .onChange(of: projects) { _, p in m.projects = p }
        .alert("New project", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Project name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Use") {
                let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !n.isEmpty, let i = m.rows.firstIndex(where: { $0.id == naming }) { m.rows[i].projectID = nil; m.rows[i].newProject = n }
            }
        }
    }

    // MARK: ramble

    @ViewBuilder private func ramble(_ m: DictateModel) -> some View {
        @Bindable var model = m
        let typing = m.phase == .typing
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if typing {
                            TextField("What do you want to get done today?", text: $model.transcript, axis: .vertical)
                                .font(.title2).lineLimit(4...)
                        } else {
                            Text(m.transcript.isEmpty ? "What do you want to get done today?" : m.transcript)
                                .font(.title2).foregroundStyle(m.transcript.isEmpty ? .secondary : .primary)
                        }
                        if !m.rows.isEmpty { Divider() }
                        ForEach(m.rows) { d in
                            HStack(alignment: .firstTextBaseline) {
                                Text(d.title)
                                Spacer(minLength: 12)
                                Text(projectName(d) ?? "").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        if m.sorting { Text("Sorting…").font(.subheadline).foregroundStyle(.secondary) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: m.transcript) { _, _ in if !typing { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: m.rows.count) { _, _ in if !typing { proxy.scrollTo("end", anchor: .bottom) } }
            }
            VStack(spacing: 8) {
                if let msg = m.message { Text(msg).font(.footnote).foregroundStyle(Theme.warn) }
                if case let .unavailable(why) = m.speech.mode { Text(why).font(.footnote).foregroundStyle(Theme.warn) }
                if typing {
                    Button { m.makeTasks() } label: {
                        Text(m.sorting ? "Sorting…" : "Make tasks").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(m.sorting || m.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Dictate instead") { Task { await m.record() } }.frame(minHeight: 44).disabled(m.sorting)
                } else {
                    ListeningOrb(phase: m.phase, speech: m.speech) {
                        if m.phase == .listening { m.stop() } else { Task { await m.record() } }
                    }
                    Button("Type instead") { m.toggleTyping() }.frame(minHeight: 44)
                        .disabled(m.phase == .listening || m.phase == .finishing)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 8)
        }
        .navigationTitle("Plan your day")
    }

    private func projectName(_ d: DraftTask) -> String? {
        projects.first { $0.id == d.projectID }?.name ?? VoiceTasks.newProjectName(d)
    }

    // MARK: check

    @ViewBuilder private func check(_ m: DictateModel) -> some View {
        @Bindable var model = m
        let open = DayPlanning.open(tasks)
        let extras = added.compactMap { id in open.first { $0.id == id } }
            .filter { e in !m.rows.contains { $0.checked && $0.taskID == e.id } }
        let left = DayPlanning.leftovers(open, rows: m.rows, added: added)
        let n = VoiceTasks.checkedCount(m.rows) + extras.count
        let missing = m.rows.filter { $0.checked && projectName($0) == nil }.count
        List {
            Section {
                ForEach($model.rows) { $d in row($d) }
                ForEach(extras) { t in
                    HStack {
                        cardLabel(t, note: "Added")
                        Spacer()
                        Button("Remove") { added.removeAll { $0 == t.id } }.buttonStyle(.bordered)
                    }
                }
            } footer: {
                if let msg = m.message { Text(msg).foregroundStyle(Theme.warn) }
                else if m.edited { Text("Saying more will re-sort your tasks.") }
            }
            if !left.isEmpty {
                Section("Left over, not mentioned") {
                    ForEach(left) { t in
                        HStack {
                            cardLabel(t, note: nil)
                            Spacer()
                            Button("Add") { added.append(t.id) }.buttonStyle(.bordered).accessibilityLabel("Add \(t.title)")
                        }
                    }
                }
            }
        }
        .navigationTitle("Today’s plan")
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Say more") { Task { await m.record() } } } }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                if missing > 0 { Text(missing == 1 ? "1 task needs a project" : "\(missing) tasks need a project").font(.footnote).foregroundStyle(Theme.warn) }
                Button { save(m) } label: {
                    Text("Start the day with \(n) \(n == 1 ? "task" : "tasks")").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .disabled(m.sorting || !VoiceTasks.canSave(m.rows))
            }
            .padding(.horizontal, 16).padding(.vertical, 8).background(.bar)
        }
    }

    private func cardLabel(_ t: TaskItem, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(t.title)
            Text([t.project?.name, note].compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func row(_ d: Binding<DraftTask>) -> some View {
        let v = d.wrappedValue
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Button { d.wrappedValue.checked.toggle() } label: {
                Image(systemName: v.checked ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(v.checked ? Theme.accent : .secondary)
            }
            .buttonStyle(.borderless).accessibilityLabel(v.checked ? "Included" : "Left out")
            VStack(alignment: .leading, spacing: 4) {
                if v.taskID != nil {
                    Text(v.title)
                    Text("\(projectName(v) ?? "") · already on your board").font(.footnote).foregroundStyle(.secondary)
                } else {
                    TextField("Task", text: d.title, axis: .vertical)
                    Menu {
                        ForEach(projects) { p in Button(p.name) { d.wrappedValue.projectID = p.id } }
                        Divider()
                        Button("New project…", systemImage: "plus") { newName = v.newProject ?? ""; naming = v.id }
                    } label: {
                        Text(v.projectID == nil ? VoiceTasks.newProjectName(v).map { "New: \($0)" } ?? "Choose project" : projectName(v) ?? "Choose project")
                            .font(.footnote.weight(.semibold)).frame(minHeight: 32)
                    }
                    .tint(projectName(v) == nil && v.checked ? Theme.warn : Theme.accent)
                }
            }
            .opacity(v.checked ? 1 : 0.5)
        }
    }

    private func save(_ m: DictateModel) {
        do {
            let ids = try m.savePlan(added: added, in: ctx)
            guard !ids.isEmpty else { m.message = "Those tasks are already done. Say or add another."; return }
            sync.setPlan { $0.taskIDs = ids; $0.skipped = false }
            pings.busy = false
            sync.syncSoon()
        } catch { m.message = "Couldn't save: \(error.localizedDescription)" }
    }
}
