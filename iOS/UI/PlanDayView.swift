import SwiftUI
import SwiftData
import Core
import StintData

/// Ramble → check → picture of the plan (spec 2026-11-30 §4). Opens on the picture when today is already planned.
/// `adding` is the Speak button: the same two steps, adding tasks to whatever is there already.
struct PlanDayView: View {
    var adding = false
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
            if sync.today.isPlanned && !adding {
                SharePicture(title: "Share today’s plan", namesKey: "goals.names", dismissTitle: "Not today", close: close) {
                    GoalsPicture(date: .now, tasks: DayPlanning.tasks(sync.today, in: tasks), names: $0)
                }
            } else if let model {
                planning(model)
            } else {
                Theme.paper.ignoresSafeArea()
            }
        }
        .task { await begin() }
        .onDisappear { pings.busy = false; model?.startOver() }
    }

    private func begin() async {
        guard model == nil, adding || !sync.today.isPlanned else { return }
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
        Group {
            if m.phase == .review && !m.rows.isEmpty { check(m) } else { ramble(m) }
        }
        .background(Theme.paper.ignoresSafeArea())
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
        let busy = m.phase == .listening || m.phase == .finishing
        let question = adding ? "What needs doing?" : "What do you want to get done today?"
        VStack(spacing: 0) {
            TopRow(title: adding ? "Speak" : "Plan my day", leave: "Cancel", close: close) {
                if typing {
                    Button("Speak") { Task { await m.record() } }.buttonStyle(WordStyle(weight: .regular)).disabled(m.sorting)
                } else {
                    Button("Type") { m.toggleTyping() }.buttonStyle(WordStyle(weight: .regular)).disabled(busy)
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        Group {
                            if typing {
                                TextField(question, text: $model.transcript, prompt: Text(question).foregroundStyle(Theme.soft), axis: .vertical).lineLimit(4...)
                            } else {
                                Text(m.transcript.isEmpty ? question : m.transcript).foregroundStyle(m.transcript.isEmpty ? Theme.soft : Theme.ink)
                            }
                        }
                        .font(.stint(26, .semibold))
                        VStack(spacing: 0) {
                            ForEach(Array(m.rows.enumerated()), id: \.element.id) { i, d in
                                Row(i == 0 ? "Heard" : "", opens: i == 0) { Text(d.title) } value: { Text(projectName(d) ?? "") }
                            }
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: m.transcript) { _, _ in if !typing { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: m.rows.count) { _, _ in if !typing { proxy.scrollTo("end", anchor: .bottom) } }
            }
            VStack(alignment: .leading, spacing: 12) {
                if let msg = m.message { Text(msg).font(.stint(15)).foregroundStyle(Theme.error) }
                if case let .unavailable(why) = m.speech.mode { Text(why).font(.stint(15)).foregroundStyle(Theme.error) }
                if typing {
                    Button(m.sorting ? "Sorting" : "Make tasks") { m.makeTasks() }
                        .buttonStyle(BlockStyle(filled: true, height: 56))
                        .disabled(m.sorting || m.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    VoiceLevel(listening: m.phase == .listening, speech: m.speech)
                    Button(m.phase == .listening ? "Stop listening" : m.phase == .finishing ? "Sorting" : "Start listening") {
                        if m.phase == .listening { m.stop() } else { Task { await m.record() } }
                    }
                    .buttonStyle(BlockStyle(filled: true, height: 56)).disabled(m.phase == .finishing)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 12)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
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
        let left = adding ? [] : DayPlanning.leftovers(open, rows: m.rows, added: added)
        let n = VoiceTasks.checkedCount(m.rows) + extras.count
        let missing = m.rows.filter { $0.checked && projectName($0) == nil }.count
        let things = "\(n) \(n == 1 ? "task" : "tasks")"
        VStack(spacing: 0) {
            TopRow(title: adding ? "New tasks" : "Today’s plan", leave: "Cancel", close: close) {
                Button("Say more") { Task { await m.record() } }.buttonStyle(WordStyle(weight: .regular))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(spacing: 0) {
                        Rule()
                        ForEach($model.rows) { $d in row($d); hair }
                        ForEach(extras) { t in pick(t, note: "Added", action: "Remove") { added.removeAll { $0 == t.id } }; hair }
                    }
                    if let msg = m.message { Text(msg).font(.stint(15)).foregroundStyle(Theme.error) }
                    else if m.edited { Text("Saying more will sort your tasks again.").font(.stint(15)).foregroundStyle(Theme.soft) }
                    if !left.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Left over, not mentioned").font(.stint(17, .bold)).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
                            Rule()
                            ForEach(left) { t in pick(t, note: nil, action: "Add") { added.append(t.id) }; hair }
                        }
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            VStack(alignment: .leading, spacing: 10) {
                if missing > 0 { Text(missing == 1 ? "1 task needs a project" : "\(missing) tasks need a project").font(.stint(15)).foregroundStyle(Theme.error) }
                Button(adding ? "Add \(things)" : "Start the day with \(things)") { save(m) }
                    .buttonStyle(BlockStyle(filled: true, height: 56))
                    .disabled(m.sorting || !VoiceTasks.canSave(m.rows))
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
    }

    private var hair: some View { Theme.line.frame(height: 1) }

    private func pick(_ t: TaskItem, note: String?, action: String, _ run: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title)
                Text([t.project?.name, note].compactMap { $0 }.joined(separator: ", ")).font(.stint(15)).foregroundStyle(Theme.soft)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action, action: run).buttonStyle(BlockStyle(fills: false, height: 44)).accessibilityLabel("\(action) \(t.title)")
        }
        .padding(.vertical, 10)
    }

    private func row(_ d: Binding<DraftTask>) -> some View {
        let v = d.wrappedValue
        return HStack(alignment: .top, spacing: 0) {
            Button { d.wrappedValue.checked.toggle() } label: {
                Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(v.checked ? Theme.paper : .clear)
                    .frame(width: 28, height: 28).background(v.checked ? Theme.ink : Theme.paper)
                    .overlay(Rectangle().strokeBorder(Theme.ink, lineWidth: 2))
                    .frame(width: 44, height: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(v.checked ? "Included" : "Left out")
            VStack(alignment: .leading, spacing: 2) {
                if v.taskID != nil { Text(v.title) } else { TextField("Task", text: d.title, axis: .vertical) }
                if !v.checked {
                    Text("Left out").font(.stint(15)).foregroundStyle(Theme.soft)
                } else if v.taskID != nil {
                    Text("\(projectName(v) ?? ""), already on your board").font(.stint(15)).foregroundStyle(Theme.soft)
                } else {
                    Menu {
                        ForEach(projects) { p in Button(p.name) { d.wrappedValue.projectID = p.id } }
                        Divider()
                        Button("New project", systemImage: "plus") { newName = v.newProject ?? ""; naming = v.id }
                    } label: {
                        let colour = projectName(v) == nil ? Theme.error : Theme.soft
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(v.projectID == nil ? VoiceTasks.newProjectName(v).map { "New project: \($0)" } ?? "Choose project" : projectName(v) ?? "Choose project")
                                .font(.stint(15, projectName(v) == nil ? .semibold : .regular)).foregroundStyle(colour)
                            Chevron.choice(color: colour)
                        }
                        .frame(minHeight: 28, alignment: .leading).contentShape(Rectangle())
                    }
                }
            }
            .padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }

    private func save(_ m: DictateModel) {
        do {
            let ids = try m.savePlan(added: added, in: ctx)
            guard !ids.isEmpty else { m.message = "Those tasks are already done. Say or add another."; return }
            pings.busy = false
            if adding {
                // With no plan yet these are just tasks: they mustn't stop the morning question.
                if sync.today.isPlanned { sync.setPlan { p in p.taskIDs += ids.filter { !p.taskIDs.contains($0) } } }
                sync.boardChanged()
                close()
            } else {
                sync.setPlan { $0.taskIDs = ids; $0.skipped = false }
                sync.syncSoon()
            }
        } catch { m.message = "Couldn't save: \(error.localizedDescription)" }
    }
}

/// How loud you are, as bars moving left. The one thing in the app that keeps moving. Redraws on its own.
private struct VoiceLevel: View {
    let listening: Bool
    let speech: SpeechCapture
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var past: [Float] = Array(repeating: 0, count: 45)

    var body: some View {
        Canvas { ctx, size in
            let step = size.width / CGFloat(past.count)
            for (i, v) in past.enumerated() {
                let h = 6 + CGFloat(still ? (listening ? 0.15 : 0) : v) * (size.height - 6)
                ctx.fill(Path(CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2, width: step - 4, height: h)), with: .color(Theme.ink))
            }
        }
        .frame(height: 64)
        .onChange(of: speech.level) { _, v in past.removeFirst(); past.append(listening ? v : 0) }
        .onChange(of: listening) { _, on in if !on { past = Array(repeating: 0, count: past.count) } }
        .accessibilityHidden(true)
    }
}
