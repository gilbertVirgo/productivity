import StintData
import SwiftUI
import SwiftData
import AppKit
import Core

/// Settings › a project.
struct ProjectEditor: View {
    @Environment(\.modelContext) private var ctx
    @Bindable var project: Project
    let onArchive: () -> Void
    @State private var newDomain = ""
    @State private var confirmArchive = false

    /// Binding that stamps `updatedAt` on every edit.
    private func edit<T>(_ kp: ReferenceWritableKeyPath<Project, T>) -> Binding<T> {
        Binding(get: { project[keyPath: kp] }, set: { project[keyPath: kp] = $0; project.updatedAt = .now })
    }

    private func rules(_ kind: AllowKind) -> [AllowRule] {
        project.allowRules.filter { $0.kind == kind.rawValue }.sorted { $0.createdAt < $1.createdAt }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            TextField("Project name", text: edit(\.name)).font(.stint(26, .bold))
            VStack(spacing: 0) {
                Row("Menu bar", opens: true, bold: false) {
                    TextField("Short name", text: Binding(
                        get: { project.shortName ?? "" },
                        set: { project.shortName = $0.isEmpty ? nil : $0; project.updatedAt = .now }),
                              prompt: Text(String(project.name.prefix(12))).foregroundStyle(Theme.soft))
                }
                GoalRow(initial: project.weeklyHoursGoal.map { "\($0)" } ?? "") { v in
                    project.weeklyHoursGoal = v; project.updatedAt = .now
                }
                flag("Off Mac", "No idle or off-task checks while it’s current", edit(\.offMac))
                flag("Friends", "See its goal on your shared page", edit(\.shared))
                if project.shared {
                    Row("Shown as") { TextField("Name friends see", text: edit(\.shareAlias)) }
                }
            }
            VStack(spacing: 0) {
                Heading("On task")
                ForEach(Array(rules(.app).enumerated()), id: \.element.id) { i, r in
                    Row(i == 0 ? "Apps" : "", opens: i == 0) { Text(r.label.isEmpty ? r.value : r.label).help(r.value) } value: { remove(r) }
                }
                Row(rules(.app).isEmpty ? "Apps" : "", opens: rules(.app).isEmpty) {
                    Button("Add app", action: addApp).buttonStyle(WordStyle(size: 15, height: 20))
                }
                ForEach(Array(rules(.domain).enumerated()), id: \.element.id) { i, r in
                    Row(i == 0 ? "Websites" : "", opens: i == 0) { Text(r.value) } value: { remove(r) }
                }
                Row(rules(.domain).isEmpty ? "Websites" : "", opens: rules(.domain).isEmpty) {
                    TextField("Add website, such as figma.com", text: $newDomain,
                              prompt: Text("Add website, such as figma.com").foregroundStyle(Theme.soft)).onSubmit(addDomain)
                }
            }
            VStack(spacing: 0) {
                Heading("Icon")
                Rule().padding(.bottom, 12)
                IconPicker(selection: edit(\.icon))
            }
            Button("Archive project") { confirmArchive = true }.buttonStyle(WordStyle(size: 15, color: Theme.error))
                .confirmationDialog("Archive \(project.name)?", isPresented: $confirmArchive) {
                    Button("Archive project", role: .destructive) {
                        project.archivedAt = .now; project.updatedAt = .now; ctx.saveLogged(); onArchive()
                    }
                } message: { Text("Its tasks leave your day. Time already tracked stays.") }
        }
    }

    private func flag(_ label: String, _ detail: String, _ on: Binding<Bool>) -> some View {
        Row(label) { Text(detail).foregroundStyle(Theme.soft) } value: {
            Button(on.wrappedValue ? "Yes" : "No") { on.wrappedValue.toggle() }.buttonStyle(WordStyle(size: 15, height: 20, cue: .choice))
                .accessibilityLabel("\(label): \(detail)").accessibilityValue(on.wrappedValue ? "Yes" : "No")
        }
    }

    private func remove(_ r: AllowRule) -> some View {
        Button("Remove") {
            ctx.insert(Tombstone(table: "project_allow", rowID: r.id, at: .now))
            ctx.delete(r); project.updatedAt = .now; ctx.saveLogged()
        }
        .buttonStyle(WordStyle(weight: .regular, size: 13, color: Theme.soft, height: 20))
        .accessibilityLabel("Remove \(r.label.isEmpty ? r.value : r.label)")
    }

    private func addRule(_ entry: AllowEntry, label: String = "") {
        guard !entry.value.isEmpty, !project.allowEntries.contains(entry) else { return }
        let r = AllowRule(entry, label: label)
        ctx.insert(r)
        r.project = project
        project.updatedAt = .now
        ctx.saveLogged()
    }

    private func addDomain() {
        addRule(AllowEntry(.domain, newDomain))
        newDomain = ""
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        addRule(AllowEntry(.app, id), label: url.deletingPathExtension().lastPathComponent)
    }
}

/// Weekly hours: empty clears the goal, positive saves, anything else shows an inline error and is not saved.
private struct GoalRow: View {
    let apply: (Double?) -> Void
    @State private var text: String
    @State private var error: String?

    init(initial: String, apply: @escaping (Double?) -> Void) {
        self.apply = apply
        _text = State(initialValue: initial.hasSuffix(".0") ? String(initial.dropLast(2)) : initial)
    }

    var body: some View {
        Row("Goal") {
            TextField("None", text: $text, prompt: Text("None").foregroundStyle(Theme.soft)).accessibilityLabel("Weekly goal in hours")
                .onChange(of: text) { _, t in
                    switch GoalInput.parse(t) {
                    case .empty: error = nil; apply(nil)
                    case let .value(v): error = nil; apply(v)
                    case let .invalid(m): error = m
                    }
                }
            if let error { Text(error).font(.stint(13)).foregroundStyle(Theme.error) }
        } value: { Text("hours a week") }
    }
}
