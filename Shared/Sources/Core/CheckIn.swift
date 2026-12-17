import Foundation

/// A nudge at a planned block's start, or the check-in at the end of the block that is running (spec 2026-12-15 §5).
public struct PlanAlert: Equatable, Sendable {
    public enum Kind: String, Sendable { case nudge, checkIn = "checkin" }
    public var kind: Kind, task: UUID, at: Date, title: String, body: String
    public init(kind: Kind, task: UUID, at: Date, title: String, body: String) {
        self.kind = kind; self.task = task; self.at = at; self.title = title; self.body = body
    }
    /// One per block: scheduling again replaces it.
    public var id: String { "plan.\(kind.rawValue).\(task.uuidString)" }
}

public enum CheckIn {
    public enum Answer: Sendable { case done, more }
    /// 15 more.
    public static let more = 15
    /// Unanswered this long after its end, a check-in stops the task at its end.
    public static let grace: TimeInterval = 10 * 60

    /// What is due after `now`: a nudge at each block's start (none for the running task's), and the running block's check-in
    /// at its end. Ignored, nothing changes; blocks in the past give none. A block starting as the running one ends gets no nudge:
    /// the check-in already says it is next. Sorted by time.
    public static func alerts(_ blocks: [(task: UUID, title: String, start: Date, minutes: Int)], running: UUID?, now: Date,
                              clock: (Date) -> String) -> [PlanAlert] {
        let sorted = blocks.sorted { $0.start < $1.start }
        var out: [PlanAlert] = []
        for b in sorted {
            let end = b.start.addingTimeInterval(Double(b.minutes) * 60)
            if b.task == running {
                guard end > now else { continue }
                let next = sorted.first { $0.task != b.task && $0.start >= b.start }
                let stops = "If you don’t answer by \(clock(end.addingTimeInterval(grace))), it stops at \(clock(end))."
                out.append(PlanAlert(kind: .checkIn, task: b.task, at: end, title: "\(b.title)’s time is up",
                                     body: (next.map { "\($0.title) is next, at \(clock($0.start)). " } ?? "") + stops))
            } else if b.start > now {
                out.append(PlanAlert(kind: .nudge, task: b.task, at: b.start, title: "\(b.title), planned for now", body: "\(clock(b.start)) to \(clock(end))"))
            }
        }
        if let c = out.first(where: { $0.kind == .checkIn }) { out.removeAll { $0.kind == .nudge && $0.at == c.at } }
        return out.sorted { $0.at < $1.at }
    }

    /// Done: the block leaves the plan, and the next one (by start, from this one's) is to start. More: only this block grows;
    /// later blocks stay where they are (decision 8).
    public static func answer(_ a: Answer, task: String, plan: Plan) -> (plan: Plan, next: PlanBlock?) {
        guard let b = plan.blocks.first(where: { $0.task == task }) else { return (plan, nil) }
        switch a {
        case .done:
            let next = plan.blocks.filter { $0.task != task && $0.start >= b.start }.min { $0.start < $1.start }
            return (plan.applying([.done(task: task)], from: plan.start) { _ in 0 }, next)
        case .more:
            return (plan.applying([.setLength(task: task, minutes: b.minutes + more)], from: plan.start) { _ in 0 }, nil)
        }
    }

    /// Talk's first words (spec §5): nothing moves until you say.
    public static func opener(next: (title: String, start: Date)?, now: Date, clock: (Date) -> String) -> String {
        guard let next else { return "How much longer?" }
        let five = (now.timeIntervalSince1970 / 300).rounded(.up) * 300 + 20 * 60
        let start = max(next.start, Date(timeIntervalSince1970: five))
        return "How much longer? 20 minutes means \(next.title) starts at \(clock(start)), or we can shorten it."
    }
}
