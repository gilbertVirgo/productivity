import AppKit
import Carbon.HIToolbox
import SwiftUI
import StintData
import Core

enum Switcher {
    enum Press: Equatable { case open, close, flipBack }

    /// The previous task first (Return flips back), then the rest as the board orders them (spec 2026-12-15 §2.2).
    static func order(_ tasks: [TaskItem], current: UUID?, previous: UUID?) -> [TaskItem] {
        guard let previous, previous != current, let p = tasks.first(where: { $0.id == previous }) else { return tasks }
        return [p] + tasks.filter { $0.id != previous }
    }

    /// Up to 9 tasks whose title or group matches.
    static func rows(_ tasks: [TaskItem], query: String) -> [TaskItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return Array(tasks.filter {
            q.isEmpty || $0.shownTitle.localizedCaseInsensitiveContains(q) || ($0.project?.name ?? "").localizedCaseInsensitiveContains(q)
                || ($0.project?.shortName ?? "").localizedCaseInsensitiveContains(q)
        }.prefix(9))
    }

    /// A second press within 0.4 s of the first, while the panel is open, flips back to the previous task.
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
        let b = app.board()
        let previous = app.previousTask.map { [$0] } ?? [] // even when it is done or in Later
        let tasks = Switcher.order(previous + (b.active + b.pending).filter { $0.id != app.previousTask?.id },
                                   current: app.tracker.currentID, previous: app.tracker.previousID)
        let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 10),
                         styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating; p.isFloatingPanel = true; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.titleVisibility = .hidden; p.titlebarAppearsTransparent = true; p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        let host = NSHostingView(rootView: SwitcherView(tasks: tasks, close: { [weak self] in self?.hide() })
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

/// Spotlight-style switcher (mockup "Mac · ⌃⌥Space switcher"). ↑↓ select, Return or 1–9 switches, ⌘S stops, ⌘B breaks, Esc closes.
struct SwitcherView: View {
    @Environment(AppState.self) private var app
    let tasks: [TaskItem]
    let close: () -> Void
    @State private var query = ""
    @State private var selected = 0
    @State private var keyMonitor: Any?
    @FocusState private var focused: Bool

    var body: some View {
        let rows = Switcher.rows(tasks, query: query)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Switch").font(.stint(21, .bold)).frame(width: Theme.labelWidth, alignment: .leading)
                TextField("Task or group", text: $query, prompt: Text("Task or group").foregroundStyle(Theme.soft))
                    .textFieldStyle(.plain).font(.stint(21)).focused($focused)
                    .onChange(of: query) { selected = 0 }
                Text(app.findTask(app.trackedID).map { "On \($0.shownTitle)" } ?? "Not tracking").font(.stint(15)).foregroundStyle(Theme.soft).lineLimit(1)
            }.padding(.horizontal, 16).frame(height: 68)
            Rule()
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, t in row(i, t) }
                if rows.isEmpty { Text("Nothing matches").frame(maxWidth: .infinity, minHeight: 58) }
            }
            Rule()
            HStack(spacing: 16) {
                hint("↑↓ ↩", "switch"); hint("1–\(max(1, rows.count))", "jump")
                hint("⌃⌥Space", "back to \(app.previousTask?.shownTitle ?? "previous")")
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
        .onAppear {
            DispatchQueue.main.async { focused = true } // the non-activating panel isn't key yet
            // Handle navigation at the window level so it works whether or not the text field holds focus.
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in handleKey(e) ? nil : e }
        }
        .onDisappear { if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil } }
    }

    /// True when the key was consumed.
    private func handleKey(_ e: NSEvent) -> Bool {
        let rows = Switcher.rows(tasks, query: query)
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        switch Int(e.keyCode) {
        case kVK_Escape: close(); return true
        case kVK_Return, kVK_ANSI_KeypadEnter: pick(rows.indices.contains(selected) ? rows[selected] : rows.first); return true
        case kVK_DownArrow: if !rows.isEmpty { selected = (selected + 1) % rows.count }; return true
        case kVK_UpArrow: if !rows.isEmpty { selected = (selected - 1 + rows.count) % rows.count }; return true
        default: break
        }
        guard mods.isEmpty, let c = e.charactersIgnoringModifiers else { return false }
        if let n = Int(c), n >= 1, n <= rows.count { pick(rows[n - 1]); return true }
        if !focused, !c.isEmpty, c.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
            query += c; focused = true; return true // focus lost: keep the keystroke anyway
        }
        return false
    }

    private func row(_ i: Int, _ t: TaskItem) -> some View {
        let first = i == selected
        return Button { pick(t) } label: {
            HStack(spacing: 0) {
                Text("\(i + 1)").fontWeight(.bold).frame(width: Theme.labelWidth, alignment: .leading)
                Text(t.shownTitle + (t.id == app.tracker.currentID ? ", now" : t.id == app.tracker.previousID ? ", previous" : ""))
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text(t.project?.menuTitle ?? "").font(.stint(15)).lineLimit(1).padding(.leading, 12)
                Text(spentText(app.focusedToday(task: t.id))).font(.stint(15)).padding(.leading, 12)
            }
            .font(.stint(17))
            .padding(.horizontal, 16).frame(height: 58)
            .background(first ? Theme.signal : Theme.paper)
            .overlay(alignment: .top) { if i > 0 { Theme.line.frame(height: 1) } }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) { Text(key).font(.stint(13, .bold)); Text(label) }
    }

    private func pick(_ t: TaskItem?) {
        if let t { app.tap(t) }
        close()
    }
}
