import Foundation
import SwiftData
import Supabase
import Core

/// One turn of the conversation: what was said, by the person ("user") or by Stint ("assistant").
public struct PlanTurn: Codable, Equatable, Sendable {
    public var role: String, text: String
    public init(role: String, text: String) { self.role = role; self.text = text }
}

/// What `plan-day` is told each turn (spec 2026-12-15 §4.2). Times of day are minutes from local midnight.
public struct PlanRequest: Encodable, Sendable {
    struct Block: Encodable, Sendable { let task: String, start: Int, minutes: Int }
    struct State: Encodable, Sendable { let start: Int, end: Int, breaks: [PlanBreak], blocks: [Block] }
    struct TaskInfo: Encodable, Sendable {
        let id: UUID, title: String, group_id: UUID?, estimate_min: Int?, usual_min: Int?, today_min: Int, done: Bool
    }
    struct Group: Encodable, Sendable { let id: UUID, name: String }
    struct Usual: Encodable, Sendable { let title: String, minutes: Int }
    /// What was recorded today, for remove_past and corrections.
    struct Past: Encodable, Sendable { let task: UUID?, from: String, to: String }
    let messages: [PlanTurn]
    let mode: String
    let now: String
    let plan: State
    let tasks: [TaskInfo]
    let groups: [Group]
    let usual: [Usual]
    let today: [Past]

    /// Open tasks, and those done today; `todayMin`: each task's focused minutes today; `bars`: today's recorded time.
    @MainActor
    public static func make(_ ctx: ModelContext, turns: [PlanTurn], mode: TalkMode, plan: Plan, now: Date, usual: [String: Int],
                            todayMin: [UUID: Int], bars: [(task: UUID?, span: DateInterval)] = []) -> PlanRequest {
        let today = Calendar.current.dateInterval(of: .day, for: now)!
        let tasks = ((try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.deletedAt == nil }))) ?? [])
            .filter { $0.project?.archivedAt == nil && ($0.doneAt.map(today.contains) ?? true) && !$0.title.isEmpty }
            .sorted { ($0.updatedAt, $0.id.uuidString) > ($1.updatedAt, $1.id.uuidString) }.prefix(200)
        let groups = (try? ctx.fetch(FetchDescriptor<Project>(predicate: #Predicate { $0.archivedAt == nil }))) ?? []
        return PlanRequest(
            messages: turns, mode: mode.rawValue, now: Planned.wireNow(now),
            plan: State(start: plan.start, end: plan.end, breaks: plan.breaks, blocks: plan.blocks.map { Block(task: $0.task, start: $0.start, minutes: $0.minutes) }),
            tasks: tasks.map { TaskInfo(id: $0.id, title: $0.title, group_id: $0.project?.id, estimate_min: $0.estimateMin,
                                        usual_min: usual[$0.title.lowercased()], today_min: todayMin[$0.id] ?? 0, done: $0.doneAt != nil) },
            groups: groups.map { Group(id: $0.id, name: $0.name) },
            usual: usual.sorted { $0.key < $1.key }.prefix(150).map { Usual(title: $0.key, minutes: $0.value) },
            today: bars.prefix(100).map { Past(task: $0.task, from: Planned.wireNow($0.span.start), to: Planned.wireNow($0.span.end)) })
    }
}

extension SyncEngine {
    /// Calls the `plan-day` edge function with the signed-in user's token. Throws on any non-2xx; `PlanningUnavailable` when
    /// the server has no AI key (503).
    public func planDay(_ request: PlanRequest) async throws -> PlanReply {
        do { return try await client.functions.invoke("plan-day", options: FunctionInvokeOptions(body: request), decoder: JSONDecoder()) }
        catch FunctionsError.httpError(code: 503, _) { throw PlanningUnavailable() }
    }
}

public struct PlanningUnavailable: LocalizedError {
    public init() {}
    public var errorDescription: String? { "Planning by talking isn’t available. Drag tasks onto the day instead." }
}
