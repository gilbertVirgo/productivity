import Foundation
import Core
import StintData

/// A running stint whose start can be moved back: what the dial's "since" opens.
struct Earlier: Equatable {
    /// `taskID`: the stint's task; `projectID`: its recorded project (old stints).
    let id: UUID, taskID: UUID?, projectID: UUID?
    /// Where it begins on the dial, exactly: `Ledger.chainStart`.
    let start: Date
}

extension RunningSession {
    /// What the dial says while it runs. Added time that leads straight into it counts as its own.
    func dial(lead: Int, start: Date?, at now: Date) -> (sec: Int, since: String) {
        (totals(at: now).focusedSec + lead, "since \(clockText(start ?? startedAt))")
    }
}
