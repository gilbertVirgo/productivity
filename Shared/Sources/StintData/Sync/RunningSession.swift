import Foundation
import Core

/// An open session as the phone sees it: the Mac's (the server row plus its events, as of the Mac's last checkpoint) or the phone's own.
public struct RunningSession: Sendable, Equatable, Codable {
    /// `projectID`: recorded project (old stints only); `firstTaskID`: its task.
    public var id: UUID, projectID: UUID?, firstTaskID: UUID?
    public var startedAt: Date
    /// The row's `updated_at`: the Mac's last checkpoint (every ~15 s while running).
    public var lastSeen: Date
    public var events: [SessionEvent]
    /// Which device records it.
    public var device: String
    public var onPhone: Bool { device == Ledger.phone }

    public init(id: UUID, projectID: UUID?, firstTaskID: UUID?, startedAt: Date, lastSeen: Date, events: [SessionEvent],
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
    /// `group`: a task's current group (spec 2026-12-15 §2.2).
    public func summary(at now: Date, group: (UUID) -> UUID?) -> SessionSummary {
        let t = totals(at: now)
        return SessionSummary(projectID: firstTaskID.map(group) ?? projectID, startedAt: startedAt, focusedSec: t.focusedSec, breakSec: t.breakSec)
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
    /// When each listed stint's events were read: only those stints' events are known here (R1).
    public var fetched: [UUID: Date] = [:]
    /// When this device first read each listed stint as ended, by its own clock (R20).
    public var firstRead: [UUID: Date] = [:]
    /// Each read stint's listed focused and break seconds at the read: the server counts them from its events, so a change means
    /// events arrived since (a push whose events failed, then came later).
    public var readTotals: [UUID: [Int]] = [:]
    public init() {}

    enum CodingKeys: String, CodingKey { case rows, events, running, fetched, firstRead, readTotals }
    public init(from d: Decoder) throws { // a feed saved by an older build has no `fetched`
        let c = try d.container(keyedBy: CodingKeys.self)
        rows = try c.decode([SessionTotalsRow].self, forKey: .rows); events = try c.decode([SessionEventRow].self, forKey: .events)
        running = try c.decodeIfPresent(RunningSession.self, forKey: .running); fetched = try c.decodeIfPresent([UUID: Date].self, forKey: .fetched) ?? [:]
        firstRead = try c.decodeIfPresent([UUID: Date].self, forKey: .firstRead) ?? [:]
        readTotals = try c.decodeIfPresent([UUID: [Int]].self, forKey: .readTotals) ?? [:]
    }

    /// Read (again): never read, or not yet read 10 minutes after this device first read it ended (R20). A Mac pushes a row, then its
    /// events, maybe long after the stint ended (offline, asleep); a read in between misses them. Ages by this device's clock only.
    /// Also when the row's totals changed since the read.
    public func wantsEvents(_ r: SessionTotalsRow) -> Bool {
        guard r.endedAt != nil, let last = fetched[r.sessionID] else { return r.endedAt != nil }
        return last < (firstRead[r.sessionID] ?? last).addingTimeInterval(600)
            || readTotals[r.sessionID].map { $0 != [r.focusedSec, r.breakSec] } == true
    }

    /// Keeps what was just read for `ids`, and what was read before for stints still listed.
    public mutating func keep(_ read: [SessionEventRow], of ids: [UUID], at now: Date) {
        let listed = Set(rows.map(\.sessionID)), got = Set(ids)
        events = events.filter { listed.contains($0.sessionID) && !got.contains($0.sessionID) } + read
        fetched = fetched.filter { listed.contains($0.key) }; firstRead = firstRead.filter { listed.contains($0.key) }
        readTotals = readTotals.filter { listed.contains($0.key) }
        let ended = Dictionary(rows.filter { $0.endedAt != nil }.map { ($0.sessionID, $0) }, uniquingKeysWith: { a, _ in a })
        for id in ids {
            fetched[id] = now
            guard let r = ended[id] else { continue }
            if firstRead[id] == nil { firstRead[id] = now }
            readTotals[id] = [r.focusedSec, r.breakSec]
        }
    }

    /// A finished row as the parts see it; events only if read.
    public func recorded(_ r: SessionTotalsRow) -> Recorded? {
        guard let end = r.endedAt else { return nil }
        return Recorded(id: r.sessionID, projectID: r.projectID, taskID: r.firstTaskID, start: r.startedAt, end: end,
                        events: fetched[r.sessionID] == nil ? nil : SessionEvent.list(events.filter { $0.sessionID == r.sessionID }),
                        totals: SessionTotals(focusedSec: r.focusedSec, breakSec: r.breakSec))
    }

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
