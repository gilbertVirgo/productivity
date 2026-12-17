import AppKit
import SwiftUI
import Core

func appName(_ bundleID: String) -> String {
    if let n = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName { return n }
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
        return FileManager.default.displayName(atPath: url.path)
    }
    return bundleID
}

@MainActor
final class NudgePanelController {
    private var panel: NSPanel?
    private let content: (AppState) -> AnyView

    /// Never made key: these panels appear on their own and mustn't steal the keystrokes of the app in front.
    init(content: @escaping (AppState) -> AnyView) { self.content = content }

    var isShowing: Bool { panel != nil }

    func show(_ app: AppState) {
        guard panel == nil else { return }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 10),
                        styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .floating; p.isFloatingPanel = true; p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.titleVisibility = .hidden; p.titlebarAppearsTransparent = true
        p.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: content(app))
        p.contentView = host
        p.setContentSize(host.fittingSize)
        if let f = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: f.maxX - p.frame.width - 16, y: f.maxY - p.frame.height - 16))
        }
        p.orderFrontRegardless()
        panel = p
    }

    func hide() { panel?.close(); panel = nil }

    func refit() { if let p = panel, let v = p.contentView { p.setContentSize(v.fittingSize) } }
}

struct NudgeView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        if app.nudge != nil { OffTaskDial(size: 132).frame(width: 400).stintLook().ignoresSafeArea() }
    }
}

/// "Looks like Halden" (spec 2026-11-26 §5.4), then the undo that follows it.
struct SuggestView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        Group {
            if let s = app.suggestion, let to = app.findProject(s.projectID) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Looks like \(to.name)").font(.stint(21, .bold))
                    Text("\(s.host ?? appName(s.bundleID)) is on \(to.name)’s list. You’re tracking \(app.task?.shownTitle ?? "another task"). If you ignore this, the time counts as off task.")
                        .fixedSize(horizontal: false, vertical: true)
                    // The group's tasks; with none, a new Untitled one in it.
                    let tasks = app.suggestedTasks().prefix(3)
                    if !tasks.isEmpty { Text("Switch from \(clockText(s.since)) to") }
                    ForEach(Array(tasks.enumerated()), id: \.element.id) { i, t in
                        Button(t.shownTitle) { app.acceptSuggestion(t) }.buttonStyle(BlockStyle(filled: i == 0)).lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        if tasks.isEmpty { Button("Switch from \(clockText(s.since))") { app.acceptSuggestion() }.buttonStyle(BlockStyle(filled: true)) }
                        Button("Stay on \(app.task?.shownTitle ?? "this")") { app.staySuggestion() }.buttonStyle(BlockStyle()).lineLimit(1)
                    }
                }
            } else if app.asksToContinue, let r = app.phone {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Your iPhone is recording \(app.findTask(r.firstTaskID)?.shownTitle ?? "a task")").font(.stint(21, .bold)).fixedSize(horizontal: false, vertical: true)
                    Text("Since \(clockText(r.startedAt)). Continue here to have this Mac record it from now on.").fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Continue on this Mac") { app.continueHere() }.buttonStyle(BlockStyle(filled: true))
                        Button("Keep on iPhone") { app.keepOnPhone() }.buttonStyle(BlockStyle())
                    }
                }
            } else if let u = app.undo, let to = app.task {
                HStack(spacing: 12) {
                    Text("\(to.shownTitle)").bold() + Text(", counted from \(clockText(u.since))")
                    Spacer(minLength: 0)
                    Button("Undo") { app.undoSwitch() }.buttonStyle(BlockStyle(fills: false))
                }
            }
        }
        .padding(16).frame(width: 400, alignment: .leading)
        .overlay(alignment: .top) { Rule() }.overlay(alignment: .bottom) { Rule() }
        .stintLook().ignoresSafeArea()
    }
}

/// A planned block's start, or the running block's time up (spec 2026-12-15 §5; boards mNudges, pCheck). Ignored, nothing changes.
struct PlanAlertView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        if let a = app.planAlert {
            VStack(alignment: .leading, spacing: 12) {
                Text(a.title).font(.stint(21, .bold)).fixedSize(horizontal: false, vertical: true)
                let more = a.kind == .nudge ? nudgeText(a) : a.body
                if !more.isEmpty { Text(more).fixedSize(horizontal: false, vertical: true) }
                HStack(spacing: 8) {
                    switch a.kind {
                    case .nudge:
                        Button("Start") { app.startPlanned(a.task) }.buttonStyle(BlockStyle(filled: true))
                        Button("Not now") { app.planAlert = nil }.buttonStyle(BlockStyle())
                    case .checkIn:
                        Button("Done") { app.checkIn(.done, task: a.task) }.buttonStyle(BlockStyle(filled: true))
                        Button("15 more") { app.checkIn(.more, task: a.task) }.buttonStyle(BlockStyle()).accessibilityLabel("15 more minutes")
                        Button("Talk") { app.talkAbout(a.task) }.buttonStyle(BlockStyle()).accessibilityLabel("Talk it through")
                    }
                }
            }
            .padding(16).frame(width: 400, alignment: .leading)
            .overlay(alignment: .top) { Rule() }.overlay(alignment: .bottom) { Rule() }
            .stintLook().ignoresSafeArea()
        }
    }

    /// "Personal, 12:00 to 13:00. Start ends Write the outline and starts this."
    private func nudgeText(_ a: PlanAlert) -> String {
        let group = app.findTask(a.task)?.project?.name ?? WidgetSnapshot.noGroupName
        guard let now = app.findTask(app.trackedID), now.id != a.task else { return "\(group), \(a.body)." }
        return "\(group), \(a.body). Start ends \(now.shownTitle) and starts this."
    }
}
