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
    @State private var editing: EditedRange?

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
        .sheet(item: $editing) { e in
            PastRangeSheet(range: e.range) { r in
                if let i = m.rows.firstIndex(where: { $0.id == e.id }) { m.rows[i].past = r; m.rows[i].pastGuessed = false }
            }
            .presentationDetents([.medium])
        }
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
                                Row(i == 0 ? "Heard" : "", opens: i == 0) { Text(d.title) } value: {
                                    Text([projectName(d), d.past.map { PastRange.text($0, now: .now) }].compactMap { $0 }.joined(separator: ", "))
                                }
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

    private func projectTitle(_ id: UUID) -> String { projects.first { $0.id == id }?.name ?? "A project" }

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
        let past = AddTimeCheck.spoken(m.rows, taken: sync.taken(now: .now), now: .now, name: projectTitle)
        VStack(spacing: 0) {
            TopRow(title: adding ? "New tasks" : "Today’s plan", leave: "Cancel", close: close) {
                Button("Say more") { Task { await m.record() } }.buttonStyle(WordStyle(weight: .regular))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(spacing: 0) {
                        Rule()
                        ForEach($model.rows) { $d in row($d, past[d.id]); hair }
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
                Button(adding ? "Add \(things)" : "Start the day with \(things)") { save(m, shown: past) }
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

    private func row(_ d: Binding<DraftTask>, _ check: AddTimeCheck?) -> some View {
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
                if v.checked, let r = v.past {
                    Button(PastRange.text(r, now: .now)) { editing = EditedRange(id: v.id, range: r) }
                        .buttonStyle(WordStyle(weight: .regular, size: 15, color: v.pastGuessed ? Theme.soft : Theme.ink))
                        .accessibilityHint(v.pastGuessed ? "A guess. Change the times" : "Change the times")
                    if let c = check {
                        Text(c.problem ?? c.note ?? "Adds \(spentText(c.sec))").font(.stint(15))
                            .foregroundStyle(c.problem == nil ? Theme.soft : Theme.error)
                    }
                }
            }
            .padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }

    /// Tasks first, then the time of past rows, through Add time (spec 2026-12-03 §4). Amounts that changed since shown save nothing.
    private func save(_ m: DictateModel, shown: [UUID: AddTimeCheck]) {
        let now = Date.now, taken = sync.taken(now: now)
        let fresh = AddTimeCheck.spoken(m.rows, taken: taken, now: now, name: projectTitle)
        guard Set(fresh.keys) == Set(shown.keys), fresh.allSatisfy({ id, f in shown[id].map { AddPress.same($0.free, f.free) } ?? false }) else {
            m.message = "Some times changed. Check them and press again."; return // the next render shows the new amounts
        }
        // A Mac stint that isn't responding covers its sleep when it wakes: time after it was last seen is the task's only.
        let seen = taken.compactMap(\.seen).min()
        do {
            let planned = Set(m.rows.filter { $0.checked && $0.past == nil }.map(\.id))
            let ids = try m.savePlan(added: added, in: ctx)
            m.rows.removeAll { planned.contains($0.id) } // saved: a second press mustn't save them again
            let pasts = try m.savePast(in: ctx)
            guard !ids.isEmpty || !pasts.isEmpty else { m.message = "Those tasks are already done. Say or add another."; return }
            var lost = false
            for p in pasts where p.span.start < now {
                let span = DateInterval(start: p.span.start, end: min(p.span.end, now))
                if let seen, span.end > seen { continue }
                if !sync.addTime(p.projectID, span, taskID: p.taskID) { lost = true }
            }
            if !adding && !ids.isEmpty { sync.setPlan { $0.taskIDs = ids; $0.skipped = false } }
            // With no plan yet these are just tasks: they mustn't stop the morning question.
            if adding && sync.today.isPlanned && !ids.isEmpty { sync.setPlan { p in p.taskIDs += ids.filter { !p.taskIDs.contains($0) } } }
            sync.boardChanged()
            if lost {
                // The tasks are saved: leave them off the screen so they aren't saved twice.
                m.rows.removeAll(where: \.checked); m.message = "Couldn't add the time. Use Add time."; speak("Couldn't add the time. Use Add time.")
                return
            }
            pings.busy = false
            if adding { close() }
            else if ids.isEmpty { m.startOver() } // only past rows: still unplanned, so the question stays
            else { sync.syncSoon() }
        } catch { m.message = "Couldn't save: \(error.localizedDescription)" }
    }
}

/// The row whose spoken range is being changed.
private struct EditedRange: Identifiable { let id: UUID, range: DateInterval }

/// Day, From and To for a spoken past range. Today or yesterday, never across midnight.
private struct PastRangeSheet: View {
    let range: DateInterval
    let done: (DateInterval) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var yesterday = false
    @State private var from = Date.now
    @State private var to = Date.now

    var body: some View {
        let cal = Calendar.current
        let day = cal.startOfDay(for: yesterday ? cal.date(byAdding: .day, value: -1, to: .now)! : .now)
        let made = PastRange.make(day: day, from: from, to: to)
        VStack(alignment: .leading, spacing: 0) {
            TopRow(title: "Times", leave: "Cancel", close: { dismiss() }) {
                Button("Done") { if let made { done(made); dismiss() } }.buttonStyle(WordStyle()).disabled(made == nil)
            }
            VStack(alignment: .leading, spacing: 0) {
                Picker("Day", selection: $yesterday) { Text("Today").tag(false); Text("Yesterday").tag(true) }
                    .pickerStyle(.segmented).padding(.vertical, 10)
                Row("From") { DatePicker("From", selection: $from, displayedComponents: .hourAndMinute).labelsHidden().onTheLine() }
                Row("To") { DatePicker("To", selection: $to, displayedComponents: .hourAndMinute).labelsHidden().onTheLine() }
                if made == nil { Text("To must be after From").font(.stint(15)).foregroundStyle(Theme.error).padding(.top, 8) }
            }
            .padding(16)
            Spacer(minLength: 0)
        }
        .background(Theme.paper.ignoresSafeArea())
        .onAppear { yesterday = !cal.isDateInToday(range.start); from = range.start; to = range.end }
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
