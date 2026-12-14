import SwiftUI
import SwiftData
import Core
import StintData

/// The Speak key: ink, mic then the word. It acts; it isn't a place (DESIGN.md, "If it can be pressed").
struct SpeakKey: View {
    var width: CGFloat? = 96
    var height: CGFloat = 44
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) { Image(systemName: "mic.fill").accessibilityHidden(true); Text("Speak") }
                .font(.stint(15, .semibold)).foregroundStyle(Theme.paper)
                .frame(maxWidth: width == nil ? .infinity : nil).frame(width: width, height: height).background(Theme.ink).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Say what needs doing")
    }
}

/// Speak, in place of the task list: listen, then check the new tasks (the phone's Speak, spec 2026-11-30 §4).
/// ponytail: no new-project naming or time pickers here; a sheet would close the panel. Say the project, or fix the row on the phone.
struct MacSpeakForm: View {
    let projects: [Project]
    let close: () -> Void
    @Environment(AppState.self) private var app
    @Environment(SyncCoordinator.self) private var sync
    @Environment(\.modelContext) private var ctx
    @State private var model: DictateModel?

    var body: some View {
        Group {
            if let m = model {
                if m.phase == .review && !m.rows.isEmpty { check(m) } else { ramble(m) }
            }
        }
        .task { await begin() }
        .onChange(of: projects) { _, p in model?.projects = p }
        .onDisappear { model?.startOver() }
    }

    private func begin() async {
        guard model == nil else { return }
        let m = DictateModel(parse: { [sync] in try await sync.parsePlan($0, projects: $1) })
        m.projects = projects
        model = m
        #if DEBUG
        if let said = ProcessInfo.processInfo.environment["STINT_PLAN_SAY"] {
            m.transcript = said; m.phase = .listening
            try? await Task.sleep(for: .seconds(2))
            m.speechEnded(); return
        }
        #endif
        await m.record()
    }

    private func top(_ title: String, @ViewBuilder trailing: () -> some View) -> some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title).font(.stint(17, .bold)).accessibilityAddTraits(.isHeader)
                HStack { Button("Cancel", action: close).buttonStyle(WordStyle(weight: .regular, size: 15)); Spacer(); trailing() }
            }
            Rule()
        }
    }

    @ViewBuilder private func ramble(_ m: DictateModel) -> some View {
        @Bindable var model = m
        let typing = m.phase == .typing
        let busy = m.phase == .listening || m.phase == .finishing
        VStack(alignment: .leading, spacing: 12) {
            top("Speak") {
                if typing {
                    Button("Speak") { Task { await m.record() } }.buttonStyle(WordStyle(weight: .regular, size: 15)).disabled(m.sorting)
                } else {
                    Button("Type") { m.toggleTyping() }.buttonStyle(WordStyle(weight: .regular, size: 15)).disabled(busy)
                }
            }
            if typing {
                TextField("What needs doing?", text: $model.transcript, prompt: Text("What needs doing?").foregroundStyle(Theme.soft), axis: .vertical)
                    .lineLimit(3...).font(.stint(21, .semibold))
            } else {
                Text(m.transcript.isEmpty ? "What needs doing?" : m.transcript).font(.stint(21, .semibold))
                    .foregroundStyle(m.transcript.isEmpty ? Theme.soft : Theme.ink).fixedSize(horizontal: false, vertical: true)
                if m.transcript.isEmpty { Text("Add call the bank. Book the dentist for Thursday.").font(.stint(13)).foregroundStyle(Theme.soft) }
            }
            VStack(spacing: 0) {
                ForEach(Array(m.rows.enumerated()), id: \.element.id) { i, d in
                    Row(i == 0 ? "Heard" : "", opens: i == 0, thin: i > 0) { Text(d.title) } value: {
                        Text([projectName(d), d.past.map { PastRange.text($0, now: .now) }].compactMap { $0 }.joined(separator: ", "))
                    }
                }
            }
            if let msg = m.message { Text(msg).font(.stint(13)).foregroundStyle(Theme.error) }
            if case let .unavailable(why) = m.speech.mode { Text(why).font(.stint(13)).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true) }
            if typing {
                Button(m.sorting ? "Sorting" : "Make tasks") { m.makeTasks() }
                    .buttonStyle(BlockStyle(filled: true, height: 40))
                    .disabled(m.sorting || m.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                MacVoiceLevel(listening: m.phase == .listening, speech: m.speech)
                Button(m.phase == .listening ? "Stop listening" : m.phase == .finishing ? "Sorting" : "Start listening") {
                    if m.phase == .listening { m.stop() } else { Task { await m.record() } }
                }
                .buttonStyle(BlockStyle(filled: true, height: 40)).disabled(m.phase == .finishing)
            }
        }
        .padding(.bottom, 16)
    }

    @ViewBuilder private func check(_ m: DictateModel) -> some View {
        @Bindable var model = m
        let n = VoiceTasks.checkedCount(m.rows)
        let missing = m.rows.filter { $0.checked && projectName($0) == nil }.count
        let past = AddTimeCheck.spoken(m.rows, taken: app.taken(now: .now), now: .now, name: projectTitle)
        VStack(alignment: .leading, spacing: 12) {
            top("New tasks") { Button("Say more") { Task { await m.record() } }.buttonStyle(WordStyle(weight: .regular, size: 15)) }
                .padding(.bottom, -12)
            VStack(spacing: 0) { ForEach($model.rows) { $d in row($d, past[d.id]); Theme.line.frame(height: 1) } }
            if let msg = m.message { Text(msg).font(.stint(13)).foregroundStyle(Theme.error) }
            if missing > 0 { Text(missing == 1 ? "1 task needs a project" : "\(missing) tasks need a project").font(.stint(13)).foregroundStyle(Theme.error) }
            Button("Add \(n) \(n == 1 ? "task" : "tasks")") { save(m, shown: past) }
                .buttonStyle(BlockStyle(filled: true, height: 40))
                .disabled(m.sorting || !VoiceTasks.canSave(m.rows))
        }
        .padding(.bottom, 16)
    }

    private func row(_ d: Binding<DraftTask>, _ check: AddTimeCheck?) -> some View {
        let v = d.wrappedValue
        return HStack(alignment: .top, spacing: 0) {
            Button { d.wrappedValue.checked.toggle() } label: {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(v.checked ? Theme.paper : .clear)
                    .frame(width: 22, height: 22).background(v.checked ? Theme.ink : Theme.paper)
                    .overlay(Rectangle().strokeBorder(Theme.ink, lineWidth: 2))
                    .frame(width: 36, height: 36, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(v.checked ? "Included" : "Left out")
            VStack(alignment: .leading, spacing: 2) {
                if v.taskID != nil { Text(v.title) } else { TextField("Task", text: d.title, axis: .vertical) }
                Group {
                    if !v.checked {
                        Text("Left out").foregroundStyle(Theme.soft)
                    } else if v.taskID != nil {
                        Text("\(projectName(v) ?? ""), already on your board").foregroundStyle(Theme.soft)
                    } else {
                        let colour = projectName(v) == nil ? Theme.error : Theme.soft
                        Menu {
                            ForEach(projects) { p in Button(p.name) { d.wrappedValue.projectID = p.id } }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(v.projectID == nil ? VoiceTasks.newProjectName(v).map { "New project: \($0)" } ?? "Choose project" : projectName(v) ?? "Choose project")
                                    .font(.stint(13, projectName(v) == nil ? .semibold : .regular)).foregroundStyle(colour)
                                Chevron.choice(size: 13, color: colour)
                            }
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    }
                    if v.checked, let r = v.past {
                        Text(PastRange.text(r, now: .now)).foregroundStyle(v.pastGuessed ? Theme.soft : Theme.ink)
                        if let c = check { Text(c.problem ?? c.note ?? "Adds \(spentText(c.sec))").foregroundStyle(c.problem == nil ? Theme.soft : Theme.error) }
                    }
                }
                .font(.stint(13))
            }
            .padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func projectName(_ d: DraftTask) -> String? { projects.first { $0.id == d.projectID }?.name ?? VoiceTasks.newProjectName(d) }
    private func projectTitle(_ id: UUID) -> String { projects.first { $0.id == id }?.name ?? "A project" }

    /// Tasks first, then the time of past rows, through Add time, as the phone saves them. Amounts that changed since shown save nothing.
    private func save(_ m: DictateModel, shown: [UUID: AddTimeCheck]) {
        let now = Date.now
        let fresh = AddTimeCheck.spoken(m.rows, taken: app.taken(now: now), now: now, name: projectTitle)
        guard Set(fresh.keys) == Set(shown.keys), fresh.allSatisfy({ id, f in shown[id].map { AddPress.same($0.free, f.free) } ?? false }) else {
            m.message = "Some times changed. Check them and press again."; return
        }
        do {
            let planned = Set(m.rows.filter { $0.checked && $0.past == nil }.map(\.id))
            let ids = try m.savePlan(added: [], in: ctx)
            m.rows.removeAll { planned.contains($0.id) } // saved: a second press mustn't save them again
            let pasts = try m.savePast(in: ctx)
            app.tasksChanged()
            guard !ids.isEmpty || !pasts.isEmpty else { m.message = "Those tasks are already done. Say or add another."; return }
            var lost = false
            for p in pasts where p.span.start < now {
                if !app.addTime(p.projectID, DateInterval(start: p.span.start, end: min(p.span.end, now))) { lost = true }
            }
            if lost { m.rows.removeAll(where: \.checked); m.message = "Couldn't add the time. Use Add time."; return }
            close()
        } catch { m.message = "Couldn't save: \(error.localizedDescription)" }
    }
}

/// How loud you are, as bars moving left.
private struct MacVoiceLevel: View {
    let listening: Bool
    let speech: SpeechCapture
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var past: [Float] = Array(repeating: 0, count: 45)

    var body: some View {
        Canvas { ctx, size in
            let step = size.width / CGFloat(past.count)
            for (i, v) in past.enumerated() {
                let h = 6 + CGFloat(still ? (listening ? 0.15 : 0) : v) * (size.height - 6)
                ctx.fill(Path(CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2, width: step - 3, height: h)), with: .color(Theme.ink))
            }
        }
        .frame(height: 44)
        .onChange(of: speech.level) { _, v in past.removeFirst(); past.append(listening ? v : 0) }
        .onChange(of: listening) { _, on in if !on { past = Array(repeating: 0, count: past.count) } }
        .accessibilityHidden(true)
    }
}
