import Foundation
import SwiftData
import Core

@MainActor
public enum VoiceSave {
    /// Saves checked drafts as `source = "voice"` tasks at the end of each group's list (or with no group). Returns how many were saved.
    public static func save(_ drafts: [DraftTask], projects: [Project], in ctx: ModelContext) throws -> Int {
        let byID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var next: [UUID: Int] = [:]
        var saved = 0
        for d in drafts where d.checked {
            let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let p = d.projectID.flatMap { byID[$0] }
            guard !title.isEmpty, p != nil || d.projectID == nil else { continue }
            let key = p?.id ?? WidgetSnapshot.noGroup
            let sort = next[key] ?? (((p?.tasks ?? (try? ctx.fetch(FetchDescriptor<TaskItem>()).filter { $0.project == nil }) ?? []).map(\.sort).max() ?? -1) + 1)
            next[key] = sort + 1
            let t = TaskItem(title: title, estimateMin: d.estimateMin, estimateGuessed: d.estimateMin != nil && d.estimateGuessed,
                             source: "voice", sort: sort)
            ctx.insert(t)
            t.project = p
            saved += 1
        }
        try ctx.save()
        return saved
    }
}
