import AppKit
import SwiftUI
import StintData
import Core

enum Switcher {
    enum Press: Equatable { case open, close, flipBack }

    /// The previous project first (Return flips back), then the rest by name.
    static func order(_ projects: [Project], current: UUID?, previous: UUID?) -> [Project] {
        let sorted = projects.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        guard let previous, previous != current, let p = sorted.first(where: { $0.id == previous }) else { return sorted }
        return [p] + sorted.filter { $0.id != previous }
    }

    static func filter(_ projects: [Project], query: String) -> [Project] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return projects }
        return projects.filter { $0.name.localizedCaseInsensitiveContains(q) || ($0.shortName ?? "").localizedCaseInsensitiveContains(q) }
    }

    /// Active cards whose title or project matches.
    static func filterCards(_ cards: [TaskItem], query: String) -> [TaskItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return cards }
        return cards.filter { $0.title.localizedCaseInsensitiveContains(q) || ($0.project?.name ?? "").localizedCaseInsensitiveContains(q) }
    }

    /// Up to 9 rows: matching Active cards first, then matching projects (spec 2026-11-27 §6).
    static func rows(cards: [TaskItem], projects: [Project], query: String) -> [Row] {
        Array((filterCards(cards, query: query).map(Row.card) + filter(projects, query: query).map(Row.project)).prefix(9))
    }

    enum Row: Identifiable {
        case card(TaskItem), project(Project)
        var id: UUID { switch self { case .card(let t): t.id; case .project(let p): p.id } }
    }

    /// A second press within 0.4 s of the first, while the panel is open, flips back to the previous project.
    static func pressAction(sinceLast: TimeInterval?, isOpen: Bool) -> Press {
        guard isOpen else { return .open }
        if let s = sinceLast, s < 0.4 { return .flipBack }
        return .close
    }
}

/// A panel that can take typing without activating Stint.
private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class SwitcherController {
    private var panel: NSPanel?
    private var lastPress: Date?
    private var resignObserver: NSObjectProtocol?

    func hotkeyPressed(_ app: AppState) {
        let now = Date()
        let action = Switcher.pressAction(sinceLast: lastPress.map { now.timeIntervalSince($0) }, isOpen: panel != nil)
        lastPress = now
        switch action {
        case .open: show(app)
        case .close: hide()
        case .flipBack: hide(); app.switchToPrevious()
        }
    }

    private func show(_ app: AppState) {
        let rows = Switcher.order(app.activeProjects, current: app.tracker.currentID, previous: app.tracker.previousID)
        let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 10),
                         styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating; p.isFloatingPanel = true; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.titleVisibility = .hidden; p.titlebarAppearsTransparent = true; p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        let host = NSHostingView(rootView: SwitcherView(projects: rows, cards: app.board().active, close: { [weak self] in self?.hide() })
            .environment(app))
        p.contentView = host
        p.setContentSize(host.fittingSize)
        p.center()
        p.makeKeyAndOrderFront(nil)
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: p, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
        panel = p
    }

    func hide() {
        if let o = resignObserver { NotificationCenter.default.removeObserver(o); resignObserver = nil }
        panel?.close(); panel = nil
    }
}

/// Spotlight-style switcher (mockup "Mac · ⌃⌥Space switcher"). 1–9 or Return switches, ⌘S stops, ⌘B breaks, Esc closes.
struct SwitcherView: View {
    @Environment(AppState.self) private var app
    let projects: [Project]
    let cards: [TaskItem]
    let close: () -> Void
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        let rows = Switcher.rows(cards: cards, projects: projects, query: query)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Switch").font(.stint(21, .bold)).frame(width: Theme.labelWidth, alignment: .leading)
                TextField("Task or project", text: $query, prompt: Text("Task or project").foregroundStyle(Theme.soft))
                    .textFieldStyle(.plain).font(.stint(21)).focused($focused)
                    .onSubmit { pick(rows.first) }
                    .onKeyPress(characters: .decimalDigits) { press in
                        guard let n = Int(press.characters), n >= 1, n <= rows.count else { return .ignored }
                        pick(rows[n - 1]); return .handled
                    }
                    .onExitCommand(perform: close)
                Text(app.trackedID.flatMap(app.findProject).map { "On \($0.menuTitle)" } ?? "Not tracking").font(.stint(15)).foregroundStyle(Theme.soft).lineLimit(1)
            }.padding(.horizontal, 16).frame(height: 68)
            Rule()
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in row(i, r, opens: i == firstProject(rows)) }
                if rows.isEmpty { Text("Nothing matches").frame(maxWidth: .infinity, minHeight: 58) }
            }
            Rule()
            HStack(spacing: 16) {
                hint("1–\(max(1, rows.count))", "switch")
                hint("⌃⌥Space", "back to \(app.previousProject?.menuTitle ?? "previous")")
                hint("⌘S", "stop"); hint("⌘B", "break"); hint("esc", "close")
            }
            .font(.stint(13)).lineLimit(1).padding(.horizontal, 16).padding(.vertical, 14)
        }
        .frame(width: 600)
        .font(.stint(17)).foregroundStyle(Theme.ink).background(Theme.paper.ignoresSafeArea())
        .background {
            Button("Stop") { app.stop(); close() }.keyboardShortcut("s", modifiers: .command).hidden()
            Button("Break") { app.tracker.onBreak ? app.resume() : app.takeBreak(); close() }
                .keyboardShortcut("b", modifiers: .command).hidden()
        }
        .onAppear { DispatchQueue.main.async { focused = true } } // the non-activating panel isn't key yet
    }

    private func row(_ i: Int, _ r: Switcher.Row, opens: Bool) -> some View {
        let first = i == 0
        return Button { pick(r) } label: {
            HStack(spacing: 0) {
                Text("\(i + 1)").fontWeight(.bold).frame(width: Theme.labelWidth, alignment: .leading)
                switch r {
                case .card(let t):
                    Text(t.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text((t.project?.menuTitle ?? "") + (t.id == app.board().current?.id ? ", now" : "")).font(.stint(15)).lineLimit(1).padding(.leading, 12)
                case .project(let p):
                    ProjectIcon(name: p.name, icon: p.icon, size: 15).frame(width: 28, alignment: .leading)
                    Text(p.name + (p.id == app.tracker.currentID ? ", now" : p.id == app.tracker.previousID ? ", previous" : ""))
                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text(spentText(app.focusedToday(p.id))).font(.stint(15)).padding(.leading, 12)
                }
            }
            .font(.stint(17))
            .padding(.horizontal, 16).frame(height: 58)
            .background(first ? Theme.signal : Theme.paper)
            .overlay(alignment: .top) { if opens { Rule() } else if i > 0 { Theme.line.frame(height: 1) } }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    /// Tasks and projects are two groups when both show.
    private func firstProject(_ rows: [Switcher.Row]) -> Int? {
        let i = rows.firstIndex { if case .project = $0 { true } else { false } }
        return i == 0 ? nil : i
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) { Text(key).font(.stint(13, .bold)); Text(label) }
    }

    private func pick(_ r: Switcher.Row?) {
        switch r {
        case .card(let t): app.tap(t)
        case .project(let p): app.switchTo(p)
        case nil: break
        }
        close()
    }
}
