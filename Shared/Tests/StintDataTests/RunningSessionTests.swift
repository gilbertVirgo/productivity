import Testing
import Foundation
import Core
@testable import StintData

@Suite struct RunningSessionTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: Int) -> Date { start.addingTimeInterval(TimeInterval(s)) }
    func make(_ events: [SessionEvent]) -> RunningSession {
        RunningSession(id: UUID(), projectID: UUID(), firstTaskID: nil, startedAt: start, lastSeen: at(600), events: events)
    }

    @Test func summaryExcludesBreakFromFocus() {
        let r = make([SessionEvent(.breakStart, at: at(300)), SessionEvent(.breakEnd, at: at(420))])
        #expect(r.summary(at: at(600), group: { _ in nil }).focusedSec == 480 && r.summary(at: at(600), group: { _ in nil }).breakSec == 120)
        #expect(!r.onBreak)
    }

    @Test func openStatesShow() {
        let r = make([SessionEvent(.offtaskStart, at: at(100)), SessionEvent(.breakStart, at: at(200))])
        #expect(r.onBreak && r.offTask)
        #expect(!make([SessionEvent(.offtaskStart, at: at(100)), SessionEvent(.offtaskEnd, at: at(150))]).offTask)
    }

    @Test func staleAfterTwoMinutesWithoutCheckpoint() {
        #expect(!make([]).isStale(at: at(600 + 119)))
        #expect(make([]).isStale(at: at(600 + 121)))
    }

    @Test func rowInitDropsUnknownEventTypes() {
        let row = SessionRow(id: UUID(), userID: UUID(), createdAt: start, updatedAt: at(30), projectID: UUID(), firstTaskID: nil,
                             plannedMin: 50, startedAt: start, endedAt: nil, endKind: nil, earlyReason: nil, device: "mac")
        let ev = { (t: String) in SessionEventRow(id: UUID(), userID: row.userID, sessionID: row.id, at: self.at(10), type: t) }
        let r = RunningSession(row: row, events: [ev("break_start"), ev("bogus")])
        #expect(r.events == [SessionEvent(.breakStart, at: at(10))])
        #expect(r.lastSeen == at(30))
    }

    @Test func totalsRowDecodesNullEnd() throws {
        let json = #"[{"session_id":"\#(UUID())","project_id":"\#(UUID())","started_at":"2026-11-24T09:00:00+00:00","ended_at":null,"focused_sec":60,"break_sec":0}]"#
        let rows = try SyncCoding.decoder.decode([SessionTotalsRow].self, from: Data(json.utf8))
        #expect(rows.first?.endedAt == nil && rows.first?.focusedSec == 60 && rows.first?.firstTaskID == nil) // an older view has no first_task_id
    }

    @Test func aStintsGroupIsItsTasks() { // spec 2026-12-15 §2.2
        let task = UUID(), group = UUID()
        let r = RunningSession(id: UUID(), projectID: nil, firstTaskID: task, startedAt: start, lastSeen: at(600), events: [])
        #expect(r.summary(at: at(60), group: { $0 == task ? group : nil }).projectID == group)
        #expect(r.summary(at: at(60), group: { _ in nil }).projectID == nil)
    }

    /// Read before the totals: a stint they list closed since is no longer running.
    @Test func theTotalsEndARunningStintReadBeforeThem() {
        let r = make([])
        func row(_ id: UUID, _ end: Date?) -> SessionTotalsRow {
            SessionTotalsRow(sessionID: id, projectID: r.projectID, startedAt: at(0), endedAt: end, focusedSec: 0, breakSec: 0)
        }
        #expect(SessionFeed.running(r, after: [row(r.id, at(300))]) == nil)
        #expect(SessionFeed.running(r, after: [row(r.id, nil)])?.id == r.id)
        #expect(SessionFeed.running(r, after: [row(UUID(), at(300))])?.id == r.id)
        #expect(SessionFeed.running(nil, after: []) == nil)
    }
}
