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
                    RundownPicture(date: .now, rundown: Rundown.make(done: done, lines: lines), names: $0)
                }
            } else { wrapUp }
        }
        .task { await sync.refresh(); checking = false }
    }

    private var wrapUp: some View {
        let plan = sync.today, open = WindDown.unfinished(plan, tasks: tasks), done = done
        let r = Rundown.make(done: done, lines: lines)
        return NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("That’s the day").font(.title.bold())
                        Text("\(done.count) \(done.count == 1 ? "task" : "tasks") done" + (r.showsTime ? ", \(spokenTime(r.totalSec)) focused" : ""))
                            .foregroundStyle(.secondary)
                        if checking { Text("Updating…").font(.footnote).foregroundStyle(.secondary) }
                        else if sync.lastError != nil, let s = sync.snapshot {
                            Text("Focused time as of \(s.generatedAt.formatted(date: .omitted, time: .shortened))").font(.footnote).foregroundStyle(Theme.warn)
                        } else if sync.snapshot == nil {
                            Text("Focused time isn’t available right now.").font(.footnote).foregroundStyle(Theme.warn)
                        }
                    }
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                }
                if !done.isEmpty {
                    Section("Done") {
                        ForEach(done) { t in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(t.title)
                                Text((t.project?.name ?? "") + (plan.isPlanned && !plan.taskIDs.contains(t.id) ? " · Not planned" : ""))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !open.isEmpty {
                    Section("Not finished") {
                        ForEach(open) { t in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(t.title)
                                Text(t.project?.name ?? "").font(.footnote).foregroundStyle(.secondary)
                                Picker("What to do with \(t.title)", selection: Binding(get: { choices[t.id] ?? .tomorrow }, set: { choices[t.id] = $0 })) {
                                    Text("Tomorrow").tag(WindDown.Choice.tomorrow)
                                    Text("It’s done").tag(WindDown.Choice.done)
                                    Text("Drop").tag(WindDown.Choice.drop)
                                }
                                .pickerStyle(.segmented).labelsHidden()
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Not yet", action: close) } }
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 4) {
                    Button { finish(open) } label: { Text("Finish and share").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 36) }
                        .buttonStyle(.borderedProminent)
                    Button("Finish without sharing") { finish(open); close() }.frame(minHeight: 44)
                }
                .padding(.horizontal, 16).padding(.top, 8).background(.bar)
            }
        }
    }

    private func finish(_ open: [TaskItem]) {
        WindDown.apply(choices, to: open, now: .now)
        sync.setPlan { $0.finished = true }
        sync.boardChanged()
    }
}
