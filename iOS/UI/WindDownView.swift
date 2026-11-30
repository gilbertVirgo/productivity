import SwiftUI
import SwiftData
import Core
import StintData

/// Done, not finished, then the run-down picture (spec 2026-11-30 §5). Opens on the picture once the day is wrapped up.
struct WindDownView: View {
    let close: () -> Void
    @Environment(PhoneSync.self) private var sync
    @Query private var tasks: [TaskItem]
    @State private var choices: [UUID: WindDown.Choice] = [:]
    @State private var checking = true

    private var lines: [WidgetSnapshot.Line] { sync.snapshot?.asOf(.now, calendar: sync.cal).lines ?? [] }
    private var done: [TaskItem] { WindDown.done(sync.board(tasks)) }

    var body: some View {
        Group {
            if sync.today.finished {
                SharePicture(title: "Share the run-down", namesKey: "rundown.names", dismissTitle: "Close", close: close) {
                    RundownPicture(date: .now, rundown: Rundown.make(done: done, lines: lines), line: sync.dayLine(tasks), names: $0)
                }
            } else { wrapUp }
        }
        .task { await sync.refresh(); checking = false }
    }

    private var wrapUp: some View {
        let plan = sync.today, open = WindDown.unfinished(plan, tasks: tasks), done = done
        let r = Rundown.make(done: done, lines: lines)
        let count = "\(done.count) \(done.count == 1 ? "task" : "tasks") done"
        return VStack(spacing: 0) {
            TopRow(title: "Wind down", leave: "Not yet", close: close) { EmptyView() }
            ScrollView {
                VStack(spacing: 0) {
                    Dial(tone: .paper, left: "That’s the day", right: Date.now.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)),
                         figure: r.showsTime ? spentText(r.totalSec) : "\(done.count)", task: count, note: note)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    VStack(alignment: .leading, spacing: 16) {
                        if !open.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                Text("Not finished").font(.stint(17, .bold)).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
                                ForEach(open) { t in choice(t) }
                            }
                        }
                        VStack(spacing: 0) {
                            ForEach(Array(done.enumerated()), id: \.element.id) { i, t in
                                Row(i == 0 ? "Done" : "", opens: i == 0) { Text(t.title) } value: {
                                    Text(plan.isPlanned && !plan.taskIDs.contains(t.id) ? "Not planned" : t.project?.menuTitle ?? "")
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
            HStack(spacing: 8) {
                Button("Finish and share") { finish(open) }.buttonStyle(BlockStyle(filled: true, height: 52))
                Button("Finish") { finish(open); close() }.buttonStyle(BlockStyle(height: 52)).frame(width: 120)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .overlay(alignment: .top) { Rule() }
        }
        .background(Theme.paper.ignoresSafeArea())
    }

    private var note: String? {
        if checking { return "Updating" }
        guard let s = sync.snapshot else { return "Focused time isn’t available right now." }
        return sync.lastError != nil ? "Focused time as of \(clockText(s.generatedAt))" : nil
    }

    private func choice(_ t: TaskItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(t.title).frame(maxWidth: .infinity, alignment: .leading)
                Text(t.project?.menuTitle ?? "").font(.stint(15)).foregroundStyle(Theme.soft)
            }
            HStack(spacing: -2) {
                ForEach(WindDown.Choice.allCases, id: \.self) { c in
                    let on = (choices[t.id] ?? .tomorrow) == c
                    Button(c == .tomorrow ? "Tomorrow" : c == .done ? "It’s done" : "Drop") { choices[t.id] = c }
                        .buttonStyle(BlockStyle(filled: on, height: 44)).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain).accessibilityLabel("What to do with \(t.title)")
        }
        .padding(.top, 10).padding(.bottom, 14)
        .overlay(alignment: .top) { Rule() }
    }

    private func finish(_ open: [TaskItem]) {
        WindDown.apply(choices, to: open, now: .now)
        sync.setPlan { $0.finished = true }
        sync.boardChanged()
    }
}
