import Foundation
import Core

/// An open session as the phone sees it: the Mac's (the server row plus its events, as of the Mac's last checkpoint) or the phone's own.
public struct RunningSession: Sendable, Equatable, Codable {
    public var id: UUID, projectID: UUID, firstTaskID: UUID?
    public var startedAt: Date
    /// The row's `updated_at`: the Mac's last checkpoint (every ~15 s while running).
    public var lastSeen: Date
    public var events: [SessionEvent]
    /// Which device records it.
    public var device: String
    public var onPhone: Bool { device == Ledger.phone }

    public init(id: UUID, projectID: UUID, firstTaskID: UUID?, startedAt: Date, lastSeen: Date, events: [SessionEvent],
                device: String = Ledger.mac) {
        self.id = id; self.projectID = projectID; self.firstTaskID = firstTaskID
        self.startedAt = startedAt; self.lastSeen = lastSeen; self.events = events; self.device = device
    }

    public init(row: SessionRow, events: [SessionEventRow]) {
        self.init(id: row.id, projectID: row.projectID, firstTaskID: row.firstTaskID,
                  startedAt: row.startedAt, lastSeen: row.updatedAt,
                  events: SessionEvent.list(events), device: row.device)
    }

    public init(_ r: SessionRecord) {
        self.init(id: r.id, projectID: r.projectID, firstTaskID: r.firstTaskID, startedAt: r.startedAt, lastSeen: r.updatedAt,
                  events: r.events, device: r.device)
    }

    public func totals(at now: Date) -> SessionTotals { sessionTotals(start: startedAt, end: now, events: events) }
    public func summary(at now: Date) -> SessionSummary {
        let t = totals(at: now)
        return SessionSummary(projectID: projectID, startedAt: startedAt, focusedSec: t.focusedSec, breakSec: t.breakSec)
    }

    /// Focused stretches up to `now`, or to the Mac's last checkpoint once it has gone quiet.
    public func stretches(at now: Date, colorHex: String) -> [DayLine.Stretch] {
        focusedStretches(start: startedAt, end: isStale(at: now) ? lastSeen : now, events: events)
            .map { DayLine.Stretch(start: $0.start, end: $0.end, colorHex: colorHex) }
    }

    private func isOpen(_ start: SessionEventType, _ end: SessionEventType) -> Bool {
        events.last { $0.type == start || $0.type == end }?.type == start
    }
    public var onBreak: Bool { isOpen(.breakStart, .breakEnd) }
    public var offTask: Bool { isOpen(.offtaskStart, .offtaskEnd) }
    /// Idle or asleep.
    public var paused: Bool { isOpen(.idleStart, .idleEnd) || isOpen(.sleep, .wake) }
    /// No checkpoint for 2 min: the Mac quit, slept or lost network. A phone stint doesn't checkpoint.
    public func isStale(at now: Date) -> Bool { !onPhone && now.timeIntervalSince(lastSeen) > 120 }
}

public extension SessionEvent {
    static func list(_ rows: [SessionEventRow]) -> [SessionEvent] {
        rows.compactMap { e in SessionEventType(rawValue: e.type).map { SessionEvent($0, at: e.at, detail: e.detail.isEmpty ? nil : e.detail) } }
    }
}

/// The server's sessions as last fetched, kept on the phone so it can count without a network.
public struct SessionFeed: Codable, Sendable {
    public var rows: [SessionTotalsRow] = []
    public var events: [SessionEventRow] = []
    public var running: RunningSession?
    public init() {}

    /// The running stint, read before the totals, unless they list it closed since: then it would run on to now in `sure`.
    public static func running(_ run: RunningSession?, after rows: [SessionTotalsRow]) -> RunningSession? {
        run.flatMap { r in rows.contains { $0.sessionID == r.id && $0.endedAt != nil } ? nil : r }
    }

    /// What the phone's own stints have to yield to.
    public func others(than own: Set<UUID>) -> [Stint] {
        rows.filter { $0.endedAt != nil && !own.contains($0.sessionID) }.map { Stint(id: $0.sessionID, startedAt: $0.startedAt, endedAt: $0.endedAt) }
            + [running].compactMap { $0 }.filter { !own.contains($0.id) }.map { Stint(id: $0.id, startedAt: $0.startedAt, endedAt: nil, events: $0.events) }
    }
}
