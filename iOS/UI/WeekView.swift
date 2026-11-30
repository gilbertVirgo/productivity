import SwiftUI
import SwiftData
import Core
import StintData

/// Week: focused time against the plan, project by project, then the weeks before it.
struct WeekView: View {
    let windDown: () -> Void
    @Environment(PhoneSync.self) private var sync
    @Query(sort: \GoalResultRecord.periodStart, order: .reverse) private var results: [GoalResultRecord]
    @Query private var allProjects: [Project]

    var body: some View {
        let lines = sync.snapshot?.lines ?? []
        let week = sync.cal.weekInterval(containing: .now)
        let total = lines.reduce(0) { $0 + $1.weekFocusedSec }, planned = lines.compactMap(\.weeklyGoalSec).reduce(0, +)
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(spacing: 0) {
                    ForEach(lines) { GoalBar(name: $0.name, sec: $0.weekFocusedSec, goalSec: $0.weeklyGoalSec).padding(.vertical, 10) }
                    if lines.isEmpty { Row { Text(sync.snapshot == nil ? "Updating" : "Add a project in Settings to see your week.") } }
                }
                Button("Wind down today", action: windDown).buttonStyle(BlockStyle())
                ForEach(weekResults(results)) { w in
                    VStack(spacing: 0) {
                        Heading(weekTitle(w.weekStart))
                        ForEach(Array(w.results.enumerated()), id: \.element.id) { i, r in
                            ResultRow(result: r, name: allProjects.first { $0.id == r.projectID }?.name ?? "Project", opens: i == 0)
                        }
                    }
                }
            }
            .padding(16)
        }
        .scrollContentBackground(.hidden)
        .refreshable { await sync.refresh() }
        .safeAreaInset(edge: .top, spacing: 0) {
            Dial(tone: .paper, left: "This week", right: weekRange(week), figure: spentText(total),
                 task: planned > 0 ? "of \(goalText(planned)) planned" : "No weekly goals yet", size: 124)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }
}
