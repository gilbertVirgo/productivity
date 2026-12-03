# Change Project Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let either device move finished time (a whole stint or part of one) to another project, without changing any recorded row.

**Architecture:** A move is an append-only `time_move` row (from the recorded project, a range, to a project). One pure Core function lays moves over a recorded stint and gives its parts, each a project, a range and totals (prefix differences of `sessionTotals`). The Mac's `Ledger.summaries` and the phone's snapshot go through the parts, so every per-project figure follows. On the server a new view `credited_totals` does the same with a SQL port, for goals and the share page. The merge, trims, Add time's occupied time, points and the Live Activity keep reading recorded rows.

**Tech Stack:** Swift 6, SwiftUI, SwiftData, swift-testing, Supabase (Postgres, pgTAP), xcodegen. No new dependency. One migration.

**Spec:** `docs/superpowers/specs/2026-12-01-change-project-design.md`. Research: `.superpowers/sdd/2026-11-30-add-time/change-project-research.md`. Rulings: `.superpowers/sdd/2026-12-03-change-project/progress.md` (R1 to R15 and the user's answers on B9, B12, B15).

## Global Constraints

- Base: fa6ada1 (Add time shipped). The research read 99f6be2; every file:line below was re-read at fa6ada1 plus the working tree on 2026-12-03. Re-read every file a task names before editing it: line numbers drift.
- Implementer rules: `.superpowers/sdd/2026-11-30-add-time/implementer-rules.md`, all of them. In particular: work on `main`, no branches or worktrees; stage explicit paths only; never push; never touch hosted Supabase, installed apps, devices or the booted iPhone 18 Pro simulator; local Supabase is shared (no reset, stop, restart, migrate, no psql); mutation runs only on a scratch copy.
- **Never edit or stage** `Mac/UI/Switcher.swift`, `README.md`, `project.yml` (the user's), `build/`, `docs/superpowers/` (the controller's).
- **Another session ("Stint follow-up fixes after Add time") edits** `Settle.swift`, `Settling.swift`, `Added.swift`, `PhoneSync.swift`, `AddTime.swift`, `AppState.swift`, `SyncCoordinator.swift`, `MacTests/SyncCoordinatorTests.swift`, `MergeTests.swift` on main now (uncommitted in the tree on 2026-12-03). Tasks marked **FLAG** touch one of these: before dispatch the controller checks `git status` and the other session, and dispatches only once that file is committed by them. Every Swift task also compiles `Settle.swift`/`Settling.swift`: a half-edited tree there breaks builds; wait, don't fix it.
- Mac tests: `PRODUCT_BUNDLE_IDENTIFIER=dev.stint.mac.alt8`, `-derivedDataPath` in the task's own scratch folder, never the repo's `DerivedData/`. Leftover test hosts from DerivedData or scratchpad paths may be quit (user: "Yes, test copies only"); never `/Applications/Stint.app`.
- Phone tests: throwaway simulator `xcrun simctl create StintMoves "iPhone 17"` (created by Task 6, reused by Task 8, deleted by the controller at the end); uninstall `dev.stint.*` from it before each run.
- `swift test` needs `--disable-sandbox`. Integration: `STINT_SUPABASE_URL=http://127.0.0.1:54321 STINT_SUPABASE_ANON_KEY=$(supabase status -o env | grep ANON | cut -d'"' -f2)`.
- Time: every move edge and `created_at` is a whole millisecond (`Credit.ms`, rounded, never floored). A move edge within 2 ms of a stint edge is that edge (R4). Parts never use `Stint.clip` (R4, research B5).
- A part keeps its stint's `startedAt` for which day and week it counts in (R5).
- DESIGN.md: lines not boxes, yellow only for tracking, a menu value shows up and down chevrons, a row that opens a screen a right chevron, no em dashes or middle dots in copy. Finished time `1h 42m`.
- Copy, exactly: "Stints", "Move part", "Stint", "From", "To", "Project", "Moves", "Move 42m" (`Move \(spentText(sec))`), "Cancel", "To must be after From", "No focused time in this range.", "Couldn’t save. Try again." Proposed, controller to confirm before Task 7 (the spec has none): R1's reason "This stint’s details haven’t reached your iPhone yet." and the stale-row announcement "This stint has changed."

## How the findings are answered

| Item | Answer | Where |
|---|---|---|
| B1 phone lacks Mac events | R1: fetch for today, rows a move splits, the Stints day; cache with age; page `events(of:)`; missing events: whole-row moves from totals, a split shows whole on its recorded project, Move part shows a reason | T1 (`exact`), T4 (paging, feed cache), T6 |
| B2 re-adding moved time | R2: `addTime` writes a move back in the same save | T3 |
| B3 fast clock | R3: `created_at = max(now, newest overlapping same-from move + 1 ms)`, parity per device | T3 `stamp` |
| B4, B5 edges, sums | R4: integer-ms cuts, 2 ms snap, prefix differences | T1, T2 |
| B6 period | R5: parts keep the stint's start; list groups by it | T1 `Part.stintStart`, T5, T6 |
| B7 old server | R6: hosted migration before any new app; no soft-fail | Ship, gate H |
| B8 share updated_at | R7: `max(part_end)` from `credited_totals` | T2 |
| B9 friends' closed days | User "Keep it met": closed days of this week come from `goal_result` | T2 |
| B10 archived project | R8: menu = active + row's recorded + shown | T7 `StintsMenu` |
| B11 downgrade cursor | R9: no local moves, pull from the start | T4 |
| B12 lead over moved added time | User "From 09:52": the chain holds only added rows wholly credited to the running project | T3 (`chainStart`) |
| B13 late same-project stint | R10: accept, Limits | controller spec edit |
| B14 rise under 0.005 h | R11: existing, separate, Limits | controller spec edit |
| B15 points paid again | User "Accept it": Limits | controller spec edit |
| B16 Add time words | R12: name the credited project | T3 `credited`, T5, T6, T8 |
| 4.1, 4.2, 4.3 | Spec rule 1; ids compare as `uuidString` (= Postgres byte order) | T1, T2 vectors V8, V9, V15 |
| 4.4 | R3 | T3 |
| 4.5, 4.9 | Spec rule 4: moves apply by recorded project and time, so a trimmed stint or added row keeps what is left | T1 (by range), T3 test |
| 4.6 | R10 | Limits |
| 4.7, 4.8, 4.28 | R2 | T3 |
| 4.10 | R4 snap | T1, T2 V11 |
| 4.11 | Research rec (ledger: recommendations stand unless noted): a midnight-split stint is two rows; each moves alone | T5/T6 rows |
| 4.12 | R5 | T1 |
| 4.13 | Existing (archived project leaves phone Week lines) | none |
| 4.14 | R8 | T7 |
| 4.15 | FK cascade on the server only; no app path deletes projects | T2 comment |
| 4.16 | Parts keep unknown project ids; names fall back to "Another project" | T1 (no drop), T7 `name` |
| 4.17 | By id | none |
| 4.18 | Spec §6: a move without its stint does nothing | T1 (pure by range) |
| 4.19 | R1 | T6 |
| 4.20, 4.21 | Research rec: accept | none |
| 4.22 | Zero-length rows are never parts | T1, T3 `parts` |
| 4.23, 4.24, 4.25, 4.26 | R14 | T1 `Credit.rows`, T7 |
| 4.27 | B12 above | T3 |
| 4.29 | `Ledger.whole` | T5, T6 |
| 4.30 | Phone `unsyncedCount`, Mac `resetSyncState` | T6, T5 |
| 4.31 | Limits line (reinstalled Mac lists only what it pulled) | controller spec edit |
| 4.32, 4.33 | Existing; `closeStretch` reads records itself | none |
| 4.34, 4.35 | R14: fresh lookup at press; the shown project makes no move | T3 `move` |
| Day line | R15: unchanged | none |

`Mac/UI/Switcher.swift` needs nothing: its only time figure is `app.focusedToday(p.id)` (line 177), which goes through `Ledger.summaries` and so becomes credited in Task 3.

## Files

- Create `Shared/Sources/Core/Moves.swift` (T1): `Move`, `Recorded`, `Part`, `Credit` (ms, segments, parts, totals, rows).
- Create `supabase/migrations/20261203000014_time_move.sql` (T2), `supabase/tests/08_time_move_test.sql`; modify `supabase/tests/03_realtime_test.sql`.
- Modify `Shared/Sources/StintData/Models.swift` (T3: `TimeMove`, schema list); create `Shared/Sources/StintData/Moves.swift` (T3); modify `Ledger.swift` (`summaries`), `Added.swift` (FLAG: `addTime` move back, `chainStart`).
- Modify `Sync/Rows.swift`, `Sync/Mapping.swift`, `Sync/SyncEngine.swift`, `Sync/RunningSession.swift` (T4).
- Modify `Mac/App/AppState.swift` (FLAG), `Mac/App/SyncCoordinator.swift` (FLAG) (T5).
- Modify `iOS/PhoneSync.swift` (FLAG) (T6).
- Create `SharedUI/Stints.swift` (T7); modify `SharedUI/AddTime.swift` (FLAG, visibility only in T7; `TimeForm.stints` and the Added list's words in T8).
- Modify `Mac/UI/MenuBarView.swift`, `Mac/UI/MainWindow.swift`, `iOS/UI/BoardView.swift`, `DESIGN.md` (T8).
- Tests: `Shared/Tests/CoreTests/MovesTests.swift` (T1), `Shared/Tests/StintDataTests/MovesTests.swift` (T3), `Shared/Tests/StintDataTests/MoveSyncTests.swift` and `SyncIntegrationTests.swift` (T4), `MacTests/AppStateTests.swift` (T5), `iOSTests/PhoneSyncTests.swift` (T6), `MacTests/StintsTests.swift` (T7, T8).
- No `project.yml` change: Mac and iPhone targets take `SharedUI/` and `MacTests/` as folders; the widgets list their files one by one and need nothing new. Run `xcodegen generate` after adding a file (the project is gitignored).

## Order and parallel groups

```
{T1 ∥ T2} → gate L (local apply) → T3 → T4 → {T5 ∥ T6} → T7 → T8 → final review → ship (gate H, installs)
```
- **T1 ∥ T2**: no shared file (Swift Core vs SQL only).
- **T5 ∥ T6**: T5 edits `Mac/App/*` and `MacTests/AppStateTests.swift`; T6 edits `iOS/PhoneSync.swift` and `iOSTests/PhoneSyncTests.swift`. Both compile `Shared/` and `SharedUI/`, which neither changes. Separate DerivedData. No new file, so neither runs xcodegen.
- Everything else is serial: each later Swift task changes files that every build compiles (`Shared/`, `SharedUI/`).
- FLAG tasks: T3 (`Added.swift`), T5 (`AppState.swift`, `SyncCoordinator.swift`), T6 (`PhoneSync.swift`), T7 and T8 (`AddTime.swift`).

## Shared vectors (T1 in Swift, T2 in SQL; identical inputs and expected output)

Projects P (recorded), F, Q. Vector k is on 2026-11-k UTC (so no move reaches another vector). Unless said otherwise the stint is P, 08:40:00.000 to 09:52:00.000, with `break_start` 09:10:00.000 and `break_end` 09:22:00.000 (focused 3600, break 720). Moves are created at 10:00:00.000 unless said. Output: parts in order, `project start-end focused/break`, clock in UTC with ms.

| V | Moves | Parts |
|---|---|---|
| 1 | P→F 08:40-09:52 | F 08:40:00.000-09:52:00.000 3600/720 |
| 2 | P→F 08:40-09:00 | F 08:40:00.000-09:00:00.000 1200/0; P 09:00:00.000-09:52:00.000 2400/720 |
| 3 | P→F 09:00-09:30 | P 08:40:00.000-09:00:00.000 1200/0; F 09:00:00.000-09:30:00.000 1080/720; P 09:30:00.000-09:52:00.000 1320/0 |
| 4 | P→F 09:40-09:52 | P 08:40:00.000-09:40:00.000 2880/720; F 09:40:00.000-09:52:00.000 720/0 |
| 5 | P→F 09:15-10:30 | P 08:40:00.000-09:15:00.000 1800/300; F 09:15:00.000-09:52:00.000 1800/420 |
| 6 | P→F whole at 10:00; P→Q whole at 10:05 | Q 08:40:00.000-09:52:00.000 3600/720 |
| 7 | P→F whole at 10:00; P→P 09:00-09:52 at 10:05 | F 08:40:00.000-09:00:00.000 1200/0; P 09:00:00.000-09:52:00.000 2400/720 |
| 8 | id …a1 P→F 08:40-09:20; id …a2 P→Q 09:00-09:52; both 10:00:00.000 | F 08:40:00.000-09:20:00.000 1800/600; Q 09:20:00.000-09:52:00.000 1800/120 |
| 9 | as 8, …a2 at 10:00:00.001 | F 08:40:00.000-09:00:00.000 1200/0; Q 09:00:00.000-09:52:00.000 2400/720 |
| 10 | stint starts 08:39:59.999; P→F 08:40:00.001-09:52:00.000 | F 08:39:59.999-09:52:00.000 3601/720 |
| 11a | stint P 08:00:00.000-08:40:00.000, no events; P→F 08:39:59.999-09:52:00.000 | P 08:00:00.000-08:40:00.000 2400/0 |
| 11b | the base stint, same day, same move | F 08:40:00.000-09:52:00.000 3600/720 |
| 12 | Q→F whole | P 08:40:00.000-09:52:00.000 3600/720 |
| 13 | P→F 09:00-09:00 | P 08:40:00.000-09:52:00.000 3600/720 |
| 14 | P→F 10:00-11:00 | P 08:40:00.000-09:52:00.000 3600/720 |
| 15 | id …b2 P→F whole; id …b1 P→Q whole; both 10:00:00.000 | Q 08:40:00.000-09:52:00.000 3600/720 |
| 16 | P→F 09:00:00.400-09:30:00.600 | P 08:40:00.000-09:00:00.400 1200/0; F 09:00:00.400-09:30:00.600 1080/720; P 09:30:00.600-09:52:00.000 1320/0 |

Move ids: `50000000-0000-0000-0000-0000000000a1`, `…a2`, `…b1`, `…b2`; others any. Project ids: P `40000000-0000-0000-0000-00000000000a`, F `…0b`, Q `…0c`.

---

### Task 1: Core parts

**Files:** Create `Shared/Sources/Core/Moves.swift`, `Shared/Tests/CoreTests/MovesTests.swift`

**Interfaces:**
- Consumes: `sessionTotals(start:end:events:)`, `SessionTotals` (+), `SessionSummary` (Core).
- Produces: `Move`, `Recorded`, `Part`, `SessionTotals.-`, `SessionTotals.isZero`, `Credit.ms(_:) -> Int64`, `Credit.date(_:) -> Date`, `Credit.Segment`, `Credit.segments(project:start:end:moves:) -> [Segment]`, `Credit.parts(_:moves:) -> [Part]`, `Credit.totals(_:from:to:) -> SessionTotals?`, `Credit.rows(_:) -> [Part]`.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import Core

@Suite struct MovesTests {
    let P = UUID(uuidString: "40000000-0000-0000-0000-00000000000A")!, F = UUID(uuidString: "40000000-0000-0000-0000-00000000000B")!
    let Q = UUID(uuidString: "40000000-0000-0000-0000-00000000000C")!
    func id(_ s: String) -> UUID { UUID(uuidString: "50000000-0000-0000-0000-0000000000" + s.uppercased())! }
    let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    func at(_ k: Int, _ t: String) -> Date { iso.date(from: String(format: "2026-11-%02dT", k) + t + "Z")! }
    func name(_ p: UUID) -> String { p == P ? "P" : p == F ? "F" : p == Q ? "Q" : "?" }
    func clock(_ d: Date) -> String { // from whole ms: a formatter can print .998 for .999
        let m = Credit.ms(d) % 86_400_000
        return String(format: "%02d:%02d:%02d.%03d", m / 3_600_000, m / 60_000 % 60, m / 1000 % 60, m % 1000)
    }
    func stint(_ k: Int, _ s: String = "08:40:00.000", _ e: String = "09:52:00.000", breaks: Bool = true) -> Recorded {
        let ev = breaks ? [SessionEvent(.breakStart, at: at(k, "09:10:00.000")), SessionEvent(.breakEnd, at: at(k, "09:22:00.000"))] : []
        return Recorded(id: UUID(), projectID: P, start: at(k, s), end: at(k, e), events: ev,
                        totals: sessionTotals(start: at(k, s), end: at(k, e), events: ev))
    }
    func mv(_ k: Int, _ f: UUID, _ t: UUID, _ s: String, _ e: String, _ c: String = "10:00:00.000", id: UUID = UUID()) -> Move {
        Move(id: id, fromProject: f, toProject: t, start: at(k, s), end: at(k, e), createdAt: at(k, c))
    }
    func said(_ r: Recorded, _ m: [Move]) -> String {
        Credit.parts(r, moves: m).map { "\(name($0.projectID)) \(clock($0.start))-\(clock($0.end)) \($0.totals.focusedSec)/\($0.totals.breakSec)" }.joined(separator: "; ")
    }

    @Test func sharedVectors() { // supabase/tests/08_time_move_test.sql has the same: keep them equal
        #expect(said(stint(1), [mv(1, P, F, "08:40:00.000", "09:52:00.000")]) == "F 08:40:00.000-09:52:00.000 3600/720")
        #expect(said(stint(2), [mv(2, P, F, "08:40:00.000", "09:00:00.000")]) == "F 08:40:00.000-09:00:00.000 1200/0; P 09:00:00.000-09:52:00.000 2400/720")
        #expect(said(stint(3), [mv(3, P, F, "09:00:00.000", "09:30:00.000")]) == "P 08:40:00.000-09:00:00.000 1200/0; F 09:00:00.000-09:30:00.000 1080/720; P 09:30:00.000-09:52:00.000 1320/0")
        #expect(said(stint(4), [mv(4, P, F, "09:40:00.000", "09:52:00.000")]) == "P 08:40:00.000-09:40:00.000 2880/720; F 09:40:00.000-09:52:00.000 720/0")
        #expect(said(stint(5), [mv(5, P, F, "09:15:00.000", "10:30:00.000")]) == "P 08:40:00.000-09:15:00.000 1800/300; F 09:15:00.000-09:52:00.000 1800/420")
        #expect(said(stint(6), [mv(6, P, F, "08:40:00.000", "09:52:00.000"), mv(6, P, Q, "08:40:00.000", "09:52:00.000", "10:05:00.000")]) == "Q 08:40:00.000-09:52:00.000 3600/720")
        #expect(said(stint(7), [mv(7, P, F, "08:40:00.000", "09:52:00.000"), mv(7, P, P, "09:00:00.000", "09:52:00.000", "10:05:00.000")]) == "F 08:40:00.000-09:00:00.000 1200/0; P 09:00:00.000-09:52:00.000 2400/720")
        #expect(said(stint(8), [mv(8, P, F, "08:40:00.000", "09:20:00.000", id: id("a1")), mv(8, P, Q, "09:00:00.000", "09:52:00.000", id: id("a2"))]) == "F 08:40:00.000-09:20:00.000 1800/600; Q 09:20:00.000-09:52:00.000 1800/120")
        #expect(said(stint(9), [mv(9, P, F, "08:40:00.000", "09:20:00.000", id: id("a1")), mv(9, P, Q, "09:00:00.000", "09:52:00.000", "10:00:00.001", id: id("a2"))]) == "F 08:40:00.000-09:00:00.000 1200/0; Q 09:00:00.000-09:52:00.000 2400/720")
        #expect(said(stint(10, "08:39:59.999"), [mv(10, P, F, "08:40:00.001", "09:52:00.000")]) == "F 08:39:59.999-09:52:00.000 3601/720")
        let m11 = [mv(11, P, F, "08:39:59.999", "09:52:00.000")]
        #expect(said(stint(11, "08:00:00.000", "08:40:00.000", breaks: false), m11) == "P 08:00:00.000-08:40:00.000 2400/0")
        #expect(said(stint(11), m11) == "F 08:40:00.000-09:52:00.000 3600/720")
        #expect(said(stint(12), [mv(12, Q, F, "08:40:00.000", "09:52:00.000")]) == "P 08:40:00.000-09:52:00.000 3600/720")
        #expect(said(stint(13), [mv(13, P, F, "09:00:00.000", "09:00:00.000")]) == "P 08:40:00.000-09:52:00.000 3600/720")
        #expect(said(stint(14), [mv(14, P, F, "10:00:00.000", "11:00:00.000")]) == "P 08:40:00.000-09:52:00.000 3600/720")
        #expect(said(stint(15), [mv(15, P, F, "08:40:00.000", "09:52:00.000", id: id("b2")), mv(15, P, Q, "08:40:00.000", "09:52:00.000", id: id("b1"))]) == "Q 08:40:00.000-09:52:00.000 3600/720")
        #expect(said(stint(16), [mv(16, P, F, "09:00:00.400", "09:30:00.600")]) == "P 08:40:00.000-09:00:00.400 1200/0; F 09:00:00.400-09:30:00.600 1080/720; P 09:30:00.600-09:52:00.000 1320/0")
    }

    @Test func withoutEventsASplitShowsWholeOnTheRecordedProject() { // R1
        var s = stint(3); s.events = nil
        let whole = Credit.parts(s, moves: [mv(3, P, F, "08:40:00.000", "09:52:00.000")])
        #expect(whole.map(\.projectID) == [F] && whole[0].totals == s.totals && !whole[0].exact) // whole moves need no events
        let part = Credit.parts(s, moves: [mv(3, P, F, "09:00:00.000", "09:30:00.000")])
        #expect(part.map(\.projectID) == [P] && part[0].totals == s.totals && !part[0].exact)
        #expect(Credit.totals(s, from: at(3, "09:00:00.000"), to: at(3, "09:30:00.000")) == nil)
        #expect(Credit.totals(s, from: s.start, to: s.end) == s.totals)
    }

    @Test func partsKeepTheStintsStart() { // R5
        let p = Credit.parts(stint(3), moves: [mv(3, P, F, "09:00:00.000", "09:30:00.000")])
        #expect(p.allSatisfy { $0.stintStart == at(3, "08:40:00.000") && $0.summary.startedAt == at(3, "08:40:00.000") })
    }

    @Test func movesFigure() {
        #expect(Credit.totals(stint(3), from: at(3, "09:00:00.000"), to: at(3, "09:30:00.000")) == SessionTotals(focusedSec: 1080, breakSec: 720))
        #expect(Credit.totals(stint(3), from: at(3, "09:12:00.000"), to: at(3, "09:20:00.000"))?.focusedSec == 0)
    }

    @Test func rowsFoldWhatHasNoFocusedTime() { // R14 4.23, 4.25
        let s = stint(3) // break 09:10-09:22 alone moved to F: no focused time, so it joins the row before it
        let rows = Credit.rows(Credit.parts(s, moves: [mv(3, P, F, "09:10:00.000", "09:22:00.000")]))
        #expect(rows.count == 1 && rows[0].projectID == P && rows[0].totals == s.totals && rows[0].start == s.start && rows[0].end == s.end)
        let all = Recorded(id: UUID(), projectID: P, start: at(3, "11:00:00.000"), end: at(3, "11:10:00.000"),
                           events: [SessionEvent(.idleStart, at: at(3, "11:00:00.000"))], totals: SessionTotals(idleSec: 600))
        #expect(Credit.rows(Credit.parts(all, moves: [])).isEmpty) // nothing focused: not shown
    }

    @Test func fuzz() { // sums, no negatives, order of moves doesn't matter, moving back restores
        var g = SplitMix(seed: 20261203)
        for _ in 0..<2000 {
            let t0 = at(1, "08:00:00.000").addingTimeInterval(Double(g.next(1000)) / 1000) // sub-second start
            let len = Double(60 + g.next(7200))
            let ev: [SessionEvent] = (0..<g.next(8)).map { _ in
                SessionEvent([.breakStart, .breakEnd, .idleStart, .idleEnd, .offtaskStart, .offtaskEnd, .sleep, .wake][g.next(8)],
                             at: t0 + Double(g.next(Int(len * 1000))) / 1000)
            }
            let s = Recorded(id: UUID(), projectID: P, start: t0, end: t0 + len, events: ev, totals: sessionTotals(start: t0, end: t0 + len, events: ev))
            let moves: [Move] = (0..<g.next(5)).map { _ in
                let a = t0 + Double(g.next(Int(len * 1000)) - 3) / 1000, b = a + Double(g.next(Int(len * 1000))) / 1000
                return Move(fromProject: [P, P, Q][g.next(3)], toProject: [P, F, Q][g.next(3)], start: a, end: b,
                            createdAt: t0 + Double(g.next(3)) / 1000) // ties on purpose
            }
            let parts = Credit.parts(s, moves: moves)
            let sum = parts.reduce(SessionTotals()) { $0 + $1.totals }
            let split = Credit.segments(project: P, start: s.start, end: s.end, moves: moves).count > 1
            #expect(sum == (split ? sessionTotals(start: Credit.date(Credit.ms(s.start)), end: Credit.date(Credit.ms(s.end)), events: ev) : s.totals))
            #expect(parts.allSatisfy { [$0.totals.focusedSec, $0.totals.breakSec, $0.totals.idleSec, $0.totals.offtaskSec, $0.totals.sleepSec].allSatisfy { $0 >= 0 } })
            #expect(zip(parts, parts.dropFirst()).allSatisfy { $0.end <= $1.start })
            #expect(Credit.parts(s, moves: moves.reversed()) == parts)
            let back = Move(fromProject: P, toProject: P, start: s.start, end: s.end, createdAt: t0 + 1)
            #expect(Credit.parts(s, moves: moves + [back]).map(\.projectID) == [P])
        }
    }
}

/// Seeded, so a failure can be run again.
struct SplitMix { var s: UInt64; init(seed: UInt64) { s = seed }
    mutating func next(_ n: Int) -> Int { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return n <= 0 ? 0 : Int((z ^ (z >> 31)) % UInt64(n)) }
}
```

- [ ] **Step 2: Run, expect FAIL** (`Move`, `Credit` undefined). `cd Shared && swift test --disable-sandbox --filter MovesTests`

- [ ] **Step 3: Implement `Shared/Sources/Core/Moves.swift`**

```swift
import Foundation

/// Recorded time given to another project (spec 2026-12-01 change project §3, §4). Never edited: a newer one is laid over it.
public struct Move: Equatable, Sendable {
    public var id: UUID
    /// Always the recorded project (rule 2). Moving back is `toProject == fromProject` (rule 3).
    public var fromProject: UUID, toProject: UUID
    public var start: Date, end: Date
    public var createdAt: Date
    public init(id: UUID = UUID(), fromProject: UUID, toProject: UUID, start: Date, end: Date, createdAt: Date) {
        self.id = id; self.fromProject = fromProject; self.toProject = toProject; self.start = start; self.end = end; self.createdAt = createdAt
    }
}

/// A finished stint or added row, as the parts see it. Moves never apply to a running stint (spec 1.4): pass finished ones only.
public struct Recorded: Equatable, Sendable {
    public var id: UUID, projectID: UUID, start: Date, end: Date
    /// nil: not known on this device (a Mac stint on the phone whose events weren't read, R1).
    public var events: [SessionEvent]?
    /// As stored or listed. Kept as they are when one project takes the whole stint.
    public var totals: SessionTotals
    public init(id: UUID, projectID: UUID, start: Date, end: Date, events: [SessionEvent]?, totals: SessionTotals) {
        self.id = id; self.projectID = projectID; self.start = start; self.end = end; self.events = events; self.totals = totals
    }
}

/// Part of a stint, with the project it counts for.
public struct Part: Equatable, Sendable {
    public var sessionID: UUID, recordedProject: UUID, projectID: UUID
    /// The stint's own start: the day and week the part counts in (R5).
    public var stintStart: Date
    public var start: Date, end: Date
    public var totals: SessionTotals
    /// Its stint's events are known here, so it can be split (Move part).
    public var exact: Bool
    public var summary: SessionSummary { SessionSummary(projectID: projectID, startedAt: stintStart, focusedSec: totals.focusedSec, breakSec: totals.breakSec) }
}

public extension SessionTotals {
    static func - (l: SessionTotals, r: SessionTotals) -> SessionTotals {
        SessionTotals(focusedSec: l.focusedSec - r.focusedSec, offtaskSec: l.offtaskSec - r.offtaskSec, breakSec: l.breakSec - r.breakSec,
                      idleSec: l.idleSec - r.idleSec, sleepSec: l.sleepSec - r.sleepSec)
    }
    var isZero: Bool { self == SessionTotals() }
}

/// Lays moves over recorded time. Ported to SQL as `credited_parts` (migration 14): keep the two in lockstep
/// (shared vectors in CoreTests/MovesTests.swift and supabase/tests/08_time_move_test.sql).
public enum Credit {
    /// The wire carries ms, so an edge can come back up to a ms off: within this of a stint edge, a move edge is that edge (R4).
    public static let snap: Int64 = 2

    /// Whole ms, rounded (as the wire and Postgres' `round` do; never floored).
    public static func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }
    public static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }

    public struct Segment: Equatable, Sendable { public var start: Int64, end: Int64, project: UUID }

    /// Which project each stretch of `[start, end]` (recorded for `project`) counts for: the newest move of `project` covering it
    /// (`createdAt` in whole ms), then the lower id (as `uuidString`, which orders like Postgres' bytes). Neighbours of one project are one.
    /// Needs no events: words and "is it split" use this alone.
    public static func segments(project: UUID, start: Date, end: Date, moves: [Move]) -> [Segment] {
        let s = ms(start), e = ms(end)
        guard e > s else { return [] }
        func edge(_ m: Int64) -> Int64 { abs(m - s) <= snap ? s : abs(m - e) <= snap ? e : min(max(m, s), e) }
        let mine = moves.filter { $0.fromProject == project }.map { (a: edge(ms($0.start)), b: edge(ms($0.end)), m: $0) }.filter { $0.b > $0.a }
        let cuts = Array(Set([s, e] + mine.flatMap { [$0.a, $0.b] })).sorted()
        var out: [Segment] = []
        for (a, b) in zip(cuts, cuts.dropFirst()) {
            let win = mine.filter { $0.a <= a && $0.b >= b }.max { x, y in
                let cx = ms(x.m.createdAt), cy = ms(y.m.createdAt)
                return cx != cy ? cx < cy : x.m.id.uuidString > y.m.id.uuidString
            }
            let p = win?.m.toProject ?? project
            if out.last?.project == p { out[out.count - 1].end = b } else { out.append(Segment(start: a, end: b, project: p)) }
        }
        return out
    }

    /// The stint's parts. One project over all of it: the stint's own totals. Split: each part is F(end) - F(start), F being the stint's
    /// running totals from its start (ms) with all its events, so the parts add up (never `Stint.clip`, research B5). Parts with nothing
    /// in any bucket are left out. Split but events unknown: the whole stint on its recorded project (R1).
    public static func parts(_ r: Recorded, moves: [Move]) -> [Part] {
        let segs = segments(project: r.projectID, start: r.start, end: r.end, moves: moves)
        func part(_ p: UUID, _ a: Date, _ b: Date, _ t: SessionTotals, _ exact: Bool) -> Part {
            Part(sessionID: r.id, recordedProject: r.projectID, projectID: p, stintStart: r.start, start: a, end: b, totals: t, exact: exact)
        }
        guard let first = segs.first else { return [] }
        if segs.count == 1 { return [part(first.project, r.start, r.end, r.totals, r.events != nil)] }
        guard let events = r.events else { return [part(r.projectID, r.start, r.end, r.totals, false)] }
        let s = date(ms(r.start))
        func f(_ c: Int64) -> SessionTotals { sessionTotals(start: s, end: date(c), events: events) }
        return segs.map { part($0.project, date($0.start), date($0.end), f($0.end) - f($0.start), true) }.filter { !$0.totals.isZero }
    }

    /// What `[from, to]` of a stint holds, its edges taken as a move's would be (Move part's figure). nil when the events aren't known here.
    public static func totals(_ r: Recorded, from: Date, to: Date) -> SessionTotals? {
        let probe = UUID()
        let segs = segments(project: r.projectID, start: r.start, end: r.end,
                            moves: [Move(fromProject: r.projectID, toProject: probe, start: from, end: to, createdAt: .distantFuture)])
        guard let mid = segs.first(where: { $0.project == probe }) else { return SessionTotals() }
        if mid.start == ms(r.start) && mid.end == ms(r.end) { return r.totals }
        guard let events = r.events else { return nil }
        let s = date(ms(r.start))
        return sessionTotals(start: s, end: date(mid.end), events: events) - sessionTotals(start: s, end: date(mid.start), events: events)
    }

    /// What the Stints list shows (R14): a part with no focused time joins the row before it in its stint (the one after, if it is
    /// first); a stint with no focused time isn't shown; neighbours of one project are one row. Sorted by start.
    public static func rows(_ parts: [Part]) -> [Part] {
        func join(_ a: Part, _ b: Part, _ project: UUID) -> Part {
            var j = a; j.start = min(a.start, b.start); j.end = max(a.end, b.end); j.totals = a.totals + b.totals
            j.projectID = project; j.exact = a.exact && b.exact; return j
        }
        var out: [Part] = []
        for ps in Dictionary(grouping: parts, by: \.sessionID).values.map({ $0.sorted { $0.start < $1.start } })
        where ps.contains(where: { $0.totals.focusedSec > 0 }) {
            var rows: [Part] = [], lead: Part?
            for p in ps {
                if p.totals.focusedSec == 0 {
                    if let last = rows.last { rows[rows.count - 1] = join(last, p, last.projectID) } else { lead = lead.map { join($0, p, p.projectID) } ?? p }
                    continue
                }
                let q = lead.map { join($0, p, p.projectID) } ?? p
                lead = nil
                if let last = rows.last, last.projectID == q.projectID { rows[rows.count - 1] = join(last, q, q.projectID) } else { rows.append(q) }
            }
            out += rows
        }
        return out.sorted { $0.start != $1.start ? $0.start < $1.start : $0.sessionID.uuidString < $1.sessionID.uuidString }
    }
}
```

- [ ] **Step 4: Run, expect PASS.** Then `cd Shared && swift test --disable-sandbox` (whole package).
- [ ] **Step 5: Mutation check** on a scratch copy of `Shared` (rule 11): flip the tie order, drop the snap, use `<` for `<= snap`, drop the zero filter, return `exact: true` without events. Each must fail a test. List survivors in the report.
- [ ] **Step 6: Commit** `git add Shared/Sources/Core/Moves.swift Shared/Tests/CoreTests/MovesTests.swift && git commit -m "feat(core): lay moves of recorded time over stints"` (with the Co-Authored-By trailer).

---

### Task 2: Migration 14 and SQL tests

**Files:** Create `supabase/migrations/20261203000014_time_move.sql`, `supabase/tests/08_time_move_test.sql`; modify `supabase/tests/03_realtime_test.sql`.

**Interfaces:**
- Consumes: `compute_session_totals` (0002), `stamp_server_updated_at` (0004), `record_goal` (0013, unchanged), `goal_status` (0009).
- Produces: table `public.time_move(id, user_id, from_project, to_project, started_at, ended_at, created_at, updated_at, server_updated_at)`; `public.credited_parts(p_user uuid, p_project uuid, p_start timestamptz, p_end timestamptz, p_events jsonb)`; view `public.credited_totals(session_id, user_id, project_id, recorded_project, started_at, ended_at, part_start, part_end, focused_sec, offtask_sec, break_sec, idle_sec, sleep_sec)`; `close_periods` and `share_data_at` reading it. `session_totals` unchanged (spec §7: older phones merge with it).

- [ ] **Step 1: Write the failing tests.** `03_realtime_test.sql`: `plan(3)`, add `select has_column('public', 'time_move', 'server_updated_at', 'moves carry a server pull cursor');` and put `'time_move'` in the publication list between `'task'` and `'treat'`.

`08_time_move_test.sql` (count the assertions and set `plan` to it; 32 as written):

```sql
begin;
select plan(32);

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000d1', 'moves@test.local'),
  ('00000000-0000-0000-0000-0000000000d2', 'goals@test.local'),
  ('00000000-0000-0000-0000-0000000000d3', 'other@test.local');
update public.profile set timezone = 'Europe/London'
 where user_id in ('00000000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-0000000000d2', '00000000-0000-0000-0000-0000000000d3');
insert into public.project (id, user_id, name, created_at) values
  ('40000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000d1', 'P', '2026-10-01'),
  ('40000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000d1', 'F', '2026-10-01'),
  ('40000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-0000000000d1', 'Q', '2026-10-01');

-- Shared vectors: Shared/Tests/CoreTests/MovesTests.swift sharedVectors has the same. Vector k is on 2026-11-k UTC.
create function pg_temp.at(k int, t text) returns timestamptz language sql as $$
  select ('2026-11-' || lpad(k::text, 2, '0') || ' ' || t || '+00')::timestamptz $$;
create function pg_temp.pid(n text) returns uuid language sql as $$
  select case n when 'P' then '40000000-0000-0000-0000-00000000000a'::uuid when 'F' then '40000000-0000-0000-0000-00000000000b'::uuid
                else '40000000-0000-0000-0000-00000000000c'::uuid end $$;
create function pg_temp.stint(k int, s text default '08:40:00.000', e text default '09:52:00.000', brk boolean default true)
returns uuid language plpgsql as $$
declare sid uuid := gen_random_uuid();
begin
  insert into public.session (id, user_id, project_id, started_at, ended_at, end_kind, device)
  values (sid, '00000000-0000-0000-0000-0000000000d1', pg_temp.pid('P'), pg_temp.at(k, s), pg_temp.at(k, e), 'stopped', 'mac');
  if brk then
    insert into public.session_event (user_id, session_id, at, type) values
      ('00000000-0000-0000-0000-0000000000d1', sid, pg_temp.at(k, '09:10:00.000'), 'break_start'),
      ('00000000-0000-0000-0000-0000000000d1', sid, pg_temp.at(k, '09:22:00.000'), 'break_end');
  end if;
  return sid;
end $$;
create function pg_temp.mv(k int, f text, t text, s text, e text, c text default '10:00:00.000', mid uuid default gen_random_uuid())
returns void language sql as $$
  insert into public.time_move (id, user_id, from_project, to_project, started_at, ended_at, created_at)
  values (mid, '00000000-0000-0000-0000-0000000000d1', pg_temp.pid(f), pg_temp.pid(t), pg_temp.at(k, s), pg_temp.at(k, e), pg_temp.at(k, c)) $$;
create function pg_temp.parts(sid uuid) returns text language sql as $$
  select string_agg(format('%s %s-%s %s/%s', pr.name, to_char(ct.part_start at time zone 'UTC', 'HH24:MI:SS.MS'),
                           to_char(ct.part_end at time zone 'UTC', 'HH24:MI:SS.MS'), ct.focused_sec, ct.break_sec), '; ' order by ct.part_start)
    from public.credited_totals ct join public.project pr on pr.id = ct.project_id where ct.session_id = sid $$;
create temp table v (name text primary key, sid uuid);

insert into v values ('1', pg_temp.stint(1)); select pg_temp.mv(1, 'P', 'F', '08:40:00.000', '09:52:00.000');
insert into v values ('2', pg_temp.stint(2)); select pg_temp.mv(2, 'P', 'F', '08:40:00.000', '09:00:00.000');
insert into v values ('3', pg_temp.stint(3)); select pg_temp.mv(3, 'P', 'F', '09:00:00.000', '09:30:00.000');
insert into v values ('4', pg_temp.stint(4)); select pg_temp.mv(4, 'P', 'F', '09:40:00.000', '09:52:00.000');
insert into v values ('5', pg_temp.stint(5)); select pg_temp.mv(5, 'P', 'F', '09:15:00.000', '10:30:00.000');
insert into v values ('6', pg_temp.stint(6)); select pg_temp.mv(6, 'P', 'F', '08:40:00.000', '09:52:00.000');
  select pg_temp.mv(6, 'P', 'Q', '08:40:00.000', '09:52:00.000', '10:05:00.000');
insert into v values ('7', pg_temp.stint(7)); select pg_temp.mv(7, 'P', 'F', '08:40:00.000', '09:52:00.000');
  select pg_temp.mv(7, 'P', 'P', '09:00:00.000', '09:52:00.000', '10:05:00.000');
insert into v values ('8', pg_temp.stint(8));
  select pg_temp.mv(8, 'P', 'F', '08:40:00.000', '09:20:00.000', '10:00:00.000', '50000000-0000-0000-0000-0000000000a1');
  select pg_temp.mv(8, 'P', 'Q', '09:00:00.000', '09:52:00.000', '10:00:00.000', '50000000-0000-0000-0000-0000000000a2');
insert into v values ('9', pg_temp.stint(9));
  select pg_temp.mv(9, 'P', 'F', '08:40:00.000', '09:20:00.000', '10:00:00.000', '50000000-0000-0000-0000-0000000000a3');
  select pg_temp.mv(9, 'P', 'Q', '09:00:00.000', '09:52:00.000', '10:00:00.001', '50000000-0000-0000-0000-0000000000a4');
insert into v values ('10', pg_temp.stint(10, '08:39:59.999')); select pg_temp.mv(10, 'P', 'F', '08:40:00.001', '09:52:00.000');
insert into v values ('11a', pg_temp.stint(11, '08:00:00.000', '08:40:00.000', false)), ('11b', pg_temp.stint(11));
  select pg_temp.mv(11, 'P', 'F', '08:39:59.999', '09:52:00.000');
insert into v values ('12', pg_temp.stint(12)); select pg_temp.mv(12, 'Q', 'F', '08:40:00.000', '09:52:00.000');
insert into v values ('13', pg_temp.stint(13)); select pg_temp.mv(13, 'P', 'F', '09:00:00.000', '09:00:00.000');
insert into v values ('14', pg_temp.stint(14)); select pg_temp.mv(14, 'P', 'F', '10:00:00.000', '11:00:00.000');
insert into v values ('15', pg_temp.stint(15));
  select pg_temp.mv(15, 'P', 'F', '08:40:00.000', '09:52:00.000', '10:00:00.000', '50000000-0000-0000-0000-0000000000b2');
  select pg_temp.mv(15, 'P', 'Q', '08:40:00.000', '09:52:00.000', '10:00:00.000', '50000000-0000-0000-0000-0000000000b1');
insert into v values ('16', pg_temp.stint(16)); select pg_temp.mv(16, 'P', 'F', '09:00:00.400', '09:30:00.600');

create function pg_temp.of(n text) returns text language sql as $$ select pg_temp.parts((select sid from v where name = n)) $$;
select is(pg_temp.of('1'), 'F 08:40:00.000-09:52:00.000 3600/720', 'V1 whole');
select is(pg_temp.of('2'), 'F 08:40:00.000-09:00:00.000 1200/0; P 09:00:00.000-09:52:00.000 2400/720', 'V2 start');
select is(pg_temp.of('3'), 'P 08:40:00.000-09:00:00.000 1200/0; F 09:00:00.000-09:30:00.000 1080/720; P 09:30:00.000-09:52:00.000 1320/0', 'V3 middle, break inside');
select is(pg_temp.of('4'), 'P 08:40:00.000-09:40:00.000 2880/720; F 09:40:00.000-09:52:00.000 720/0', 'V4 end');
select is(pg_temp.of('5'), 'P 08:40:00.000-09:15:00.000 1800/300; F 09:15:00.000-09:52:00.000 1800/420', 'V5 break across the edge, move past the end');
select is(pg_temp.of('6'), 'Q 08:40:00.000-09:52:00.000 3600/720', 'V6 chained: newest wins');
select is(pg_temp.of('7'), 'F 08:40:00.000-09:00:00.000 1200/0; P 09:00:00.000-09:52:00.000 2400/720', 'V7 moved back');
select is(pg_temp.of('8'), 'F 08:40:00.000-09:20:00.000 1800/600; Q 09:20:00.000-09:52:00.000 1800/120', 'V8 same ms: lower id');
select is(pg_temp.of('9'), 'F 08:40:00.000-09:00:00.000 1200/0; Q 09:00:00.000-09:52:00.000 2400/720', 'V9 one ms newer wins');
select is(pg_temp.of('10'), 'F 08:39:59.999-09:52:00.000 3601/720', 'V10 an edge 2 ms off is the stint''s');
select is(pg_temp.of('11a'), 'P 08:00:00.000-08:40:00.000 2400/0', 'V11 the stint before keeps its last second');
select is(pg_temp.of('11b'), 'F 08:40:00.000-09:52:00.000 3600/720', 'V11 the moved stint is whole');
select is(pg_temp.of('12'), 'P 08:40:00.000-09:52:00.000 3600/720', 'V12 another project''s move');
select is(pg_temp.of('13'), 'P 08:40:00.000-09:52:00.000 3600/720', 'V13 empty move');
select is(pg_temp.of('14'), 'P 08:40:00.000-09:52:00.000 3600/720', 'V14 move outside');
select is(pg_temp.of('15'), 'Q 08:40:00.000-09:52:00.000 3600/720', 'V15 lower id wins the tie');
select is(pg_temp.of('16'), 'P 08:40:00.000-09:00:00.400 1200/0; F 09:00:00.400-09:30:00.600 1080/720; P 09:30:00.600-09:52:00.000 1320/0', 'V16 fractional edges');
select is((select project_id from public.session_totals where session_id = (select sid from v where name = '1')),
          '40000000-0000-0000-0000-00000000000a'::uuid, 'session_totals still says the recorded project');

-- Goals (spec §8): the new project's closed goal rises, the old one's never falls. d2: S and Fs (shared), 1 h every day.
insert into public.project (id, user_id, name, created_at, daily_hours_goal, daily_goal_days, shared, share_alias) values
  ('41000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000d2', 'S', '2026-11-01', 1, '{1,2,3,4,5,6,7}', false, ''),
  ('41000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-0000000000d2', 'Fs', '2026-11-01', 1, '{1,2,3,4,5,6,7}', true, 'Client');
insert into public.session (user_id, project_id, started_at, ended_at, end_kind) values
  ('00000000-0000-0000-0000-0000000000d2', '41000000-0000-0000-0000-000000000001', '2026-11-25 09:00+00', '2026-11-25 10:00+00', 'stopped'),
  ('00000000-0000-0000-0000-0000000000d2', '41000000-0000-0000-0000-000000000002', '2026-11-24 09:00+00', '2026-11-24 10:00+00', 'stopped');
create function pg_temp.res(pid text, d date) returns text language sql as $$
  select (actual, met)::text from public.goal_result where project_id = pid::uuid and period = 'day' and period_start = d and goal_kind = 'hours' $$;
select public.close_periods('2026-11-26 12:00+00');
select is(pg_temp.res('41000000-0000-0000-0000-000000000001', '2026-11-25'), '(1.00,t)', 'S met on the 25th');
select is(pg_temp.res('41000000-0000-0000-0000-000000000002', '2026-11-25'), '(0.00,f)', 'Fs missed on the 25th');
-- The 25th's hour goes to Fs; the 24th's hour of Fs goes to S. Both after their days closed.
insert into public.time_move (user_id, from_project, to_project, started_at, ended_at, created_at) values
  ('00000000-0000-0000-0000-0000000000d2', '41000000-0000-0000-0000-000000000001', '41000000-0000-0000-0000-000000000002',
   '2026-11-25 09:00+00', '2026-11-25 10:00+00', '2026-11-26 12:30+00'),
  ('00000000-0000-0000-0000-0000000000d2', '41000000-0000-0000-0000-000000000002', '41000000-0000-0000-0000-000000000001',
   '2026-11-24 09:00+00', '2026-11-24 10:00+00', '2026-11-26 12:30+00');
select public.close_periods('2026-11-26 13:00+00');
select is(pg_temp.res('41000000-0000-0000-0000-000000000002', '2026-11-25'), '(1.00,t)', 'the new project''s closed day rises');
select is(pg_temp.res('41000000-0000-0000-0000-000000000001', '2026-11-25'), '(1.00,t)', 'the old project''s closed day never falls');
select is((select count(*)::int from public.point_event p join public.goal_result g on g.id = p.ref_id
            where g.project_id = '41000000-0000-0000-0000-000000000002' and g.period_start = '2026-11-25'), 1,
          'rising to met pays the goal once (B15 accepted: moving it around can pay again)');

-- Share page (R7, B9): moved time counts for the project it moved to; a closed day this week stays as its result says.
insert into public.share_link (user_id, friend_label) values ('00000000-0000-0000-0000-0000000000d2', 'Sam');
create function pg_temp.page() returns jsonb language sql as $$
  select public.share_data_at((select token from public.share_link where user_id = '00000000-0000-0000-0000-0000000000d2'), '2026-11-26 13:00+00') $$;
select is(jsonb_path_query_first(pg_temp.page(), '$.projects[0].days[*] ? (@.date == "2026-11-25")') ->> 'status', 'met',
          'time moved onto a shared project counts on the page');
select is(jsonb_path_query_first(pg_temp.page(), '$.projects[0].days[*] ? (@.date == "2026-11-24")') ->> 'status', 'met',
          'a closed day moved away from stays met, as its result (B9: keep it met)');
select is((pg_temp.page() ->> 'updated_at')::timestamptz, '2026-11-25 10:00+00'::timestamptz, 'updated_at is the last part on a shared project (R7)');

-- Rows: append-only, the client's created_at, owner only (R13).
set local role authenticated;
set local request.jwt.claims to '{"sub":"00000000-0000-0000-0000-0000000000d1","role":"authenticated"}';
insert into public.time_move (id, from_project, to_project, started_at, ended_at, created_at) values
  ('50000000-0000-0000-0000-0000000000c1', '40000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-00000000000b',
   '2026-11-20 08:00+00', '2026-11-20 09:00+00', '2026-11-20 09:30:00.123+00');
select is((select created_at from public.time_move where id = '50000000-0000-0000-0000-0000000000c1'),
          '2026-11-20 09:30:00.123+00'::timestamptz, 'created_at is the client''s');
update public.time_move set to_project = '40000000-0000-0000-0000-00000000000c';
delete from public.time_move;
select is((select to_project from public.time_move where id = '50000000-0000-0000-0000-0000000000c1'),
          '40000000-0000-0000-0000-00000000000b'::uuid, 'a move is never edited or deleted by a client');
select lives_ok($$ insert into public.time_move (id, from_project, to_project, started_at, ended_at, created_at) values
  ('50000000-0000-0000-0000-0000000000c1', '40000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-00000000000c',
   '2026-11-20 08:00+00', '2026-11-20 09:00+00', now()) on conflict (id) do nothing $$, 'a move sent again is ignored');
select is((select count(distinct user_id)::int from public.credited_totals), 1, 'credited_totals shows only your own');
reset role;
set local role authenticated;
set local request.jwt.claims to '{"sub":"00000000-0000-0000-0000-0000000000d3","role":"authenticated"}';
select is((select count(*)::int from public.time_move), 0, 'another user sees no moves');
select throws_ok($$ insert into public.time_move (from_project, to_project, started_at, ended_at, created_at) values
  ('40000000-0000-0000-0000-00000000000a', '40000000-0000-0000-0000-00000000000a', now(), now(), now()) $$,
  '23503', null, 'cannot move another user''s project');
reset role;
select * from finish();
rollback;
```

- [ ] **Step 2: Write the migration `supabase/migrations/20261203000014_time_move.sql`**

```sql
-- Change the project of recorded time (docs/superpowers/specs/2026-12-01-change-project-design.md §3, §5, §7).
-- A move is laid over recorded stints when time is counted. Recorded rows never change; session_totals stays as it is
-- (older phones merge with its one row per stint).

create table public.time_move (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  from_project uuid not null,  -- always the recorded project (rule 2); from = to moves back (rule 3)
  to_project uuid not null,
  started_at timestamptz not null,
  ended_at timestamptz not null,
  created_at timestamptz not null default now(),  -- the client's, whole ms: rule 1 compares it
  updated_at timestamptz not null default now(),
  server_updated_at timestamptz not null default now(),
  -- No check constraints (R13): one failing row fails the batch upsert, and push runs before pull, so all sync would stop.
  -- A project deleted on the server takes its moves with it; no app path deletes projects.
  foreign key (from_project, user_id) references public.project (id, user_id) on delete cascade,
  foreign key (to_project, user_id) references public.project (id, user_id) on delete cascade
);
create index on public.time_move (user_id, server_updated_at);
create index on public.time_move (user_id, from_project, started_at);
create trigger stamp_server_updated_at before insert or update on public.time_move
  for each row execute function public.stamp_server_updated_at();

-- Never edited (rule 6): select and insert only, like session_event. Clients push with ignoreDuplicates.
alter table public.time_move enable row level security;
create policy owner_select on public.time_move for select to authenticated using (user_id = (select auth.uid()));
create policy owner_insert on public.time_move for insert to authenticated with check (user_id = (select auth.uid()));
grant select, insert on public.time_move to authenticated;
grant all on public.time_move to service_role;
alter publication supabase_realtime add table public.time_move;

-- Port of Core.Credit.parts (Shared/Sources/Core/Moves.swift). Keep the two in lockstep: the vectors in
-- supabase/tests/08_time_move_test.sql and Shared/Tests/CoreTests/MovesTests.swift are the same.
-- Whole-ms edges; a move edge within 2 ms of a stint edge is that edge; per stretch the newest created_at (ms) wins, then the
-- lower id; neighbours of one project are one part; a split part is F(end) - F(start) of the stint's running totals; one project
-- over the whole stint keeps compute_session_totals of the stint; all-zero parts of a split are left out.
-- Security invoker: through credited_totals a user sees their own moves; definer callers pass the session's user.
create function public.credited_parts(p_user uuid, p_project uuid, p_start timestamptz, p_end timestamptz, p_events jsonb)
returns table (project_id uuid, part_start timestamptz, part_end timestamptz,
               focused_sec int, offtask_sec int, break_sec int, idle_sec int, sleep_sec int)
language sql stable set search_path = public, pg_temp as $$
  with b as (
    select round(extract(epoch from p_start) * 1000)::bigint as s, round(extract(epoch from p_end) * 1000)::bigint as e
  ),
  m as (
    select tm.id, tm.to_project, round(extract(epoch from tm.created_at) * 1000)::bigint as c,
           case when abs(x.a - b.s) <= 2 then b.s when abs(x.a - b.e) <= 2 then b.e else least(greatest(x.a, b.s), b.e) end as a,
           case when abs(x.z - b.s) <= 2 then b.s when abs(x.z - b.e) <= 2 then b.e else least(greatest(x.z, b.s), b.e) end as z
      from b, time_move tm
      cross join lateral (select round(extract(epoch from tm.started_at) * 1000)::bigint as a,
                                 round(extract(epoch from tm.ended_at) * 1000)::bigint as z) x
     where tm.user_id = p_user and tm.from_project = p_project
       and tm.started_at <= p_end and tm.ended_at >= p_start
  ),
  live as (select * from m where z > a),
  cut as (select s as x from b where e > s union select e from b where e > s
          union select a from live union select z from live),
  iv as (select x as a, lead(x) over (order by x) as z from cut),
  won as (
    select iv.a, iv.z,
           coalesce((select l.to_project from live l where l.a <= iv.a and l.z >= iv.z order by l.c desc, l.id limit 1), p_project) as p
      from iv where iv.z is not null
  ),
  edged as (select won.*, case when p is distinct from lag(p) over (order by a) then 1 else 0 end as fresh from won),
  grouped as (select edged.*, sum(fresh) over (order by a) as g from edged),
  seg as (select p, min(a) as a, max(z) as z from grouped group by g, p),
  n as (select count(*) as k from seg)
  select seg.p, p_start, p_end, t.focused_sec, t.offtask_sec, t.break_sec, t.idle_sec, t.sleep_sec
    from seg, n, compute_session_totals(p_start, p_end, p_events) t
   where n.k = 1
  union all
  select seg.p, timestamptz 'epoch' + seg.a * interval '1 millisecond', timestamptz 'epoch' + seg.z * interval '1 millisecond',
         f1.focused_sec - f0.focused_sec, f1.offtask_sec - f0.offtask_sec, f1.break_sec - f0.break_sec,
         f1.idle_sec - f0.idle_sec, f1.sleep_sec - f0.sleep_sec
    from seg, n, b,
         lateral compute_session_totals(timestamptz 'epoch' + b.s * interval '1 millisecond',
                                        timestamptz 'epoch' + seg.z * interval '1 millisecond', p_events) f1,
         lateral compute_session_totals(timestamptz 'epoch' + b.s * interval '1 millisecond',
                                        timestamptz 'epoch' + seg.a * interval '1 millisecond', p_events) f0
   where n.k > 1
     and (f1.focused_sec - f0.focused_sec) + (f1.offtask_sec - f0.offtask_sec) + (f1.break_sec - f0.break_sec)
       + (f1.idle_sec - f0.idle_sec) + (f1.sleep_sec - f0.sleep_sec) > 0
$$;

-- Finished stints as parts, each with the project it counts for. started_at is the stint's: a part counts in the period its
-- stint started in (R5). For goals, the share page and friends; the phone counts locally (spec §6).
create view public.credited_totals with (security_invoker = true) as
select s.id as session_id, s.user_id, c.project_id, s.project_id as recorded_project, s.started_at, s.ended_at,
       c.part_start, c.part_end, c.focused_sec, c.offtask_sec, c.break_sec, c.idle_sec, c.sleep_sec
from public.session s
cross join lateral public.credited_parts(s.user_id, s.project_id, s.started_at, s.ended_at,
  coalesce((select jsonb_agg(jsonb_build_object('type', ev.type, 'at', ev.at))
              from public.session_event ev where ev.session_id = s.id), '[]'::jsonb)) c
where s.ended_at is not null;
grant select on public.credited_totals to authenticated, service_role;
```

Then append `close_periods`: copy `create function public.close_periods …` from `20261125000003_close_periods.sql` lines 25-89 verbatim as `create or replace function public.close_periods(p_now timestamptz default now())`, and replace each of the two sums (lines 56-58 and 75-77) with:

```sql
          select coalesce(sum(ct.focused_sec), 0) into secs
            from credited_totals ct  -- user_id first: the credited project can't use session (project_id, started_at)
           where ct.user_id = p.user_id and ct.project_id = p.id and ct.started_at >= t0 and ct.started_at < t1;
```

Then `share_data_at`: copy lines 13-120 of `20261126000009_share_data.sql` verbatim (`create or replace function public.share_data_at…`), add `gr_actual numeric; gr_met boolean;` to its `declare`, and change three places:

1. Lines 55-56 (week sum):
```sql
      select coalesce(sum(focused_sec), 0) into secs from credited_totals
       where user_id = uid and project_id = p.id and started_at >= w0 and started_at < w1;
```
2. Lines 79-83 (a day's hours, B9 "keep it met": a closed day this week reads its result once there is one, so moving time away never shows friends a missed day whose result and points stay met):
```sql
          select coalesce(sum(focused_sec), 0) into secs from credited_totals
           where user_id = uid and project_id = p.id and started_at >= d0 and started_at < d1;
          gr_actual := null; gr_met := null;
          if d < today then
            select actual, met into gr_actual, gr_met from goal_result
             where project_id = p.id and period = 'day' and period_start = d and goal_kind = 'hours';
          end if;
          days := days || jsonb_build_object('date', d, 'kind', 'hours', 'target', p.daily_hours_goal,
            'actual', coalesce(gr_actual, round(floor(secs / 36.0) / 100, 2)),
            'status', case when gr_met then 'met' when gr_met is not null then 'missed'
                           else goal_status(p.daily_hours_goal * 3600, secs, day_elapsed, d < today) end);
```
3. Lines 117-118 (`updated_at`, R7):
```sql
    'updated_at', (select date_trunc('minute', max(ct.part_end)) from credited_totals ct join project pr on pr.id = ct.project_id
                    where ct.user_id = uid and pr.shared and pr.archived_at is null),
```
Keep the `revoke`/`grant` lines of 0009 as they are (`create or replace` keeps them); do not repeat them.

- [ ] **Step 3: Gate L, by the controller.** The local stack is shared and implementers may not migrate it (rule 10). The controller reads the migration, then runs `supabase migration up` (additive; never `supabase db reset`). A fix found after this goes into `20261203000015_time_move_fix.sql` (`create or replace`), never into an edited 14: the local stack can't take 14 twice, and hosted must get exactly what local ran.
- [ ] **Step 4: Run** `supabase test db`. Expect all files PASS (00 to 08, including the unchanged 02 and 06, which now read `credited_totals`). Before gate L, 03 and 08 fail: that is the RED.
- [ ] **Step 5: Commit** `git add supabase/migrations/20261203000014_time_move.sql supabase/tests/08_time_move_test.sql supabase/tests/03_realtime_test.sql && git commit -m "feat(db): time_move, credited_totals, goals and share page read moves"`.

---

### Task 3: Model and ledger (FLAG: `Added.swift`)

**Files:** Modify `Shared/Sources/StintData/Models.swift`, `Shared/Sources/StintData/Ledger.swift:99-103`, `Shared/Sources/StintData/Added.swift:121-126,189-208`; create `Shared/Sources/StintData/Moves.swift`, `Shared/Tests/StintDataTests/MovesTests.swift`.

**Interfaces:**
- Consumes: T1's `Move`, `Recorded`, `Part`, `Credit.*`; `Ledger.whole`, `Ledger.addedRows`, `Taken`, `Ledger.mac`, `Stint.tie`.
- Produces: `TimeMove` (@Model, Syncable: `id, createdAt, updatedAt, syncedAt, fromProject, toProject, startedAt, endedAt`, `init(fromProject:toProject:startedAt:endedAt:createdAt:)`, `var move: Move`), in `StintSchema.models` (last). `SessionRecord.totals`. `MoveResult { moved, nothing, gone }`. `Ledger.moves(_:since:) -> [Move]`, `Ledger.parts(_:since:moves:) -> [Part]`, `Ledger.stamp(_:from:range:device:now:) -> Date`, `Ledger.move(_:shown:range:to:fresh:device:now:) throws -> MoveResult`, `Ledger.credited(_ taken: [Taken], moves:) -> [Taken]`, `Ledger.creditedProjects(_ r: SessionRecord, moves:) -> [UUID]`. `Ledger.summaries` now credited. `Ledger.addTime` writes moves back (R2). `Ledger.chainStart` sees moves (B12).

- [ ] **Step 1: Write the failing tests** (`Shared/Tests/StintDataTests/MovesTests.swift`; copy `ctx()` from `AddedTests.swift`):

```swift
import Foundation
import Testing
import SwiftData
import Core
@testable import StintData

@MainActor @Suite struct LedgerMovesTests {
    static var keep: [ModelContainer] = []
    let t0 = ISO8601DateFormatter().date(from: "2026-11-30T09:00:00Z")!
    let P = UUID(), F = UUID(), Q = UUID()
    func at(_ m: Double) -> Date { t0 + m * 60 }
    func ctx() throws -> ModelContext {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(c); return c.mainContext
    }
    func stint(_ c: ModelContext, _ p: UUID, _ a: Double, _ b: Double, device: String = Ledger.mac) throws -> SessionRecord {
        let r = SessionRecord(projectID: p, firstTaskID: nil, plannedMin: 0, startedAt: at(a), allowData: Data("[]".utf8))
        r.device = device; r.endedAt = at(b); r.endKind = "stopped"
        r.setTotals(sessionTotals(start: at(a), end: at(b), events: [])); c.insert(r); try c.save(); return r
    }
    func rows(_ c: ModelContext) -> [Part] { Credit.rows(Ledger.parts(c, since: at(-600))) }
    func move(_ c: ModelContext, _ row: Part, _ a: Double, _ b: Double, to p: UUID, device: String = Ledger.mac, now: Double = 600) throws -> MoveResult {
        try Ledger.whole(c) { try Ledger.move($0, shown: row, range: DateInterval(start: at(a), end: at(b)), to: p, fresh: rows(c), device: device, now: at(now)) }
    }

    @Test func summariesAreCredited() throws {
        let c = try ctx(); _ = try stint(c, P, 0, 60)
        #expect(try move(c, rows(c)[0], 0, 60, to: F) == .moved)
        #expect(Ledger.summaries(c, since: at(-60)).map(\.projectID) == [F])
        #expect(try move(c, rows(c)[0], 20, 40, to: Q) == .moved) // from stays P (rule 2)
        #expect(try c.fetch(FetchDescriptor<TimeMove>()).allSatisfy { $0.fromProject == P })
        #expect(rows(c).map(\.projectID) == [F, Q, F] && rows(c).map(\.totals.focusedSec) == [1200, 1200, 1200])
        #expect(Ledger.breakUsedSec(c, in: DateInterval(start: at(-60), end: at(600))) == 0)
    }

    @Test func pressCases() throws { // R14 4.34, 4.35
        let c = try ctx(); _ = try stint(c, P, 0, 60)
        let row = rows(c)[0]
        #expect(try move(c, row, 0, 60, to: P) == .nothing) // the shown project
        #expect(try move(c, row, 0, 60, to: F) == .moved)
        #expect(try move(c, row, 0, 60, to: Q) == .gone) // drawn before the first move: it isn't there as shown
        #expect(try c.fetchCount(FetchDescriptor<TimeMove>()) == 1)
    }

    @Test func stampsBeatWhatTheyFollow() { // R3: a fast clock elsewhere can't make this device's tap do nothing
        let fast = Move(fromProject: P, toProject: F, start: at(0), end: at(60), createdAt: at(10))
        let s = Ledger.stamp([fast], from: P, range: DateInterval(start: at(0), end: at(60)), device: Ledger.phone, now: at(5))
        #expect(Credit.ms(s) > Credit.ms(at(10)) && Credit.ms(s) % 2 == 1)
        #expect(Credit.ms(Ledger.stamp([], from: P, range: DateInterval(start: at(0), end: at(60)), device: Ledger.mac, now: at(5))) % 2 == 0)
        #expect(Ledger.stamp([fast], from: Q, range: DateInterval(start: at(0), end: at(60)), device: Ledger.mac, now: at(5)) < at(10)) // other project: unrelated
    }

    @Test func addedAgainStaysWhereItWasAdded() throws { // R2, B2
        let c = try ctx()
        let r = try Ledger.addTime(c, projectID: P, in: DateInterval(start: at(0), end: at(60)), taken: [], device: Ledger.mac, now: at(70))[0]
        #expect(try move(c, rows(c)[0], 0, 60, to: F, now: 80) == .moved)
        try Ledger.removeAdded(c, r, device: Ledger.mac, now: at(90))
        try Ledger.addTime(c, projectID: P, in: DateInterval(start: at(0), end: at(60)), taken: [], device: Ledger.mac, now: at(100))
        #expect(rows(c).map(\.projectID) == [P])
        #expect(try c.fetch(FetchDescriptor<TimeMove>()).contains { $0.fromProject == P && $0.toProject == P })
    }

    @Test func movedTimeStillCountsAsRecorded() throws { // spec §8 Add time
        let c = try ctx(); _ = try stint(c, P, 0, 60)
        _ = try move(c, rows(c)[0], 0, 60, to: F)
        let taken = Ledger.recordedOnMac(c, sure: false, now: at(120), calendar: PeriodCalendar(timeZone: .gmt)).map(\.span)
        #expect(try Ledger.addTime(c, projectID: P, in: DateInterval(start: at(0), end: at(60)), taken: taken, device: Ledger.mac, now: at(120)).isEmpty)
    }

    @Test func wordsNameTheCreditedProject() throws { // R12
        let c = try ctx(); _ = try stint(c, P, 0, 60)
        _ = try move(c, rows(c)[0], 30, 60, to: F)
        let said = Ledger.credited([Taken(projectID: P, span: DateInterval(start: at(0), end: at(60)))], moves: Ledger.moves(c))
        #expect(said.map(\.projectID) == [P, F] && said.first?.span.start == at(0) && said.last?.span.end == at(60))
    }

    @Test func leadCountsOnlyAddedTimeCreditedToTheRunningProject() throws { // B12, user: "From 09:52"
        let c = try ctx()
        try Ledger.addTime(c, projectID: P, in: DateInterval(start: at(0), end: at(60)), taken: [], device: Ledger.mac, now: at(70))
        #expect(Ledger.chainStart(c, projectID: P, startedAt: at(60)) == at(0))
        _ = try move(c, rows(c)[0], 0, 60, to: F)
        #expect(Ledger.chainStart(c, projectID: P, startedAt: at(60)) == at(60) && Ledger.leadSec(c, projectID: P, startedAt: at(60)) == 0)
        #expect(Ledger.chainStart(c, projectID: F, startedAt: at(60)) == at(0)) // moved onto F: it leads into a stint of F
    }

    @Test func anOldStoreOpensWithMoves() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "old-\(UUID()).store")
        do {
            let old = StintSchema.models.filter { ObjectIdentifier($0) != ObjectIdentifier(TimeMove.self) }
            let c = try ModelContainer(for: Schema(old), configurations: ModelConfiguration(url: url))
            c.mainContext.insert(Project(name: "Northwind")); try c.mainContext.save()
        }
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(url: url))
        #expect(try c.mainContext.fetchCount(FetchDescriptor<Project>()) == 1)
        c.mainContext.insert(TimeMove(fromProject: P, toProject: F, startedAt: at(0), endedAt: at(1), createdAt: at(2)))
        try c.mainContext.save()
    }

    @Test func theMergeNeverSeesMoves() throws { // spec §8 Merge
        // Read MergeFuzzTests.swift and reuse its World/Fuzz generator: for each case build the same records in two stores,
        // insert 0-5 random TimeMoves (any from/to among the case's projects, random ranges and stamps) into one, run
        // Ledger.settleClosed and PhoneLedger.settle on both with the same inputs, then expect every SessionRecord
        // (id, device, projectID, startedAt, endedAt, totals, eventsData) equal between the two. 200 cases.
    }
}
```

The last test's body is written from MergeFuzzTests' generator (read it first; don't import its private types, copy what is needed). It must fail if `settleClosed` is changed to read `Ledger.summaries` (check by mutation on a scratch copy).

- [ ] **Step 2: Run, expect FAIL.** `cd Shared && swift test --disable-sandbox --filter LedgerMovesTests`

- [ ] **Step 3: Model.** In `Models.swift` add before `StintSchema`:

```swift
/// Recorded time given to another project (spec 2026-12-01 change project §3). Never edited or deleted: a later one is laid over it.
/// Plain ids, not relationships: a move must not need its projects to be local, nor cascade.
@Model public final class TimeMove: Syncable {
    @Attribute(.unique) public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var syncedAt: Date? = nil
    public var fromProject: UUID
    public var toProject: UUID
    public var startedAt: Date
    public var endedAt: Date
    public init(fromProject: UUID, toProject: UUID, startedAt: Date, endedAt: Date, createdAt: Date) {
        id = UUID(); self.createdAt = createdAt; updatedAt = createdAt
        self.fromProject = fromProject; self.toProject = toProject; self.startedAt = startedAt; self.endedAt = endedAt
    }
    public var move: Move { Move(id: id, fromProject: fromProject, toProject: toProject, start: startedAt, end: endedAt, createdAt: createdAt) }
}
```
and append `TimeMove.self` to `StintSchema.models` (the phone's wipe goes through this list).

- [ ] **Step 4: `Shared/Sources/StintData/Moves.swift`**

```swift
import Foundation
import SwiftData
import Core

/// What pressing a project or Move comes to. `gone`: the row isn't there as it was shown (a pull or another move came first).
public enum MoveResult: Equatable, Sendable { case moved, nothing, gone }

public extension SessionRecord {
    var totals: SessionTotals { SessionTotals(focusedSec: focusedSec, offtaskSec: offtaskSec, breakSec: breakSec, idleSec: idleSec, sleepSec: sleepSec) }
}

// MARK: change the project of recorded time (spec 2026-12-01)

public extension Ledger {
    /// Moves that end after `since`.
    static func moves(_ ctx: ModelContext, since: Date = .distantPast) -> [Move] {
        ((try? ctx.fetch(FetchDescriptor<TimeMove>(predicate: #Predicate { $0.endedAt > since }))) ?? []).map(\.move)
    }

    /// Credited parts of the finished rows in the store that started at or after `since`: on the Mac every device's, on the phone its
    /// own and added time. Events are decoded only for rows a move splits: the menu bar asks every second.
    /// ponytail: two fetches per call; cache per minute if the menu bar label shows up in a profile.
    static func parts(_ ctx: ModelContext, since: Date, moves: [Move]? = nil) -> [Part] {
        let rows = (try? ctx.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.endedAt != nil && $0.startedAt >= since }))) ?? []
        let moves = moves ?? Self.moves(ctx, since: since)
        return rows.compactMap { r in r.endedAt.flatMap { $0 > r.startedAt ? (r, $0) : nil } }.flatMap { r, end in
            let split = Credit.segments(project: r.projectID, start: r.startedAt, end: end, moves: moves).count > 1
            return Credit.parts(Recorded(id: r.id, projectID: r.projectID, start: r.startedAt, end: end, events: split ? r.events : [], totals: r.totals), moves: moves)
        }
    }

    /// A move's `createdAt` (R3): not before `now`, and 1 ms after the newest move it lies over, so moves made one after another
    /// always win whatever the clocks; whole ms, even for the Mac and odd for the phone, like `Ledger.set`.
    static func stamp(_ known: [Move], from: UUID, range: DateInterval, device: String, now: Date) -> Date {
        let a = Credit.ms(range.start), b = Credit.ms(range.end)
        let newest = known.filter { $0.fromProject == from && Credit.ms($0.start) < b && Credit.ms($0.end) > a }.map { Credit.ms($0.createdAt) }.max()
        var m = max(Credit.ms(now), newest.map { $0 + 1 } ?? 0)
        if m & 1 != (device == mac ? 0 : 1) { m += 1 }
        return Credit.date(m)
    }

    /// Moves `range` of a shown row to `project`. `fresh`: the rows as they are now, looked up again at the press (R14 4.34).
    /// Run it in `whole`, so one that can't be saved changes nothing.
    static func move(_ ctx: ModelContext, shown: Part, range: DateInterval, to project: UUID, fresh: [Part], device: String, now: Date) throws -> MoveResult {
        func near(_ a: Date, _ b: Date) -> Bool { abs(a.timeIntervalSince(b)) <= Stint.tie }
        guard fresh.contains(where: { $0.sessionID == shown.sessionID && $0.projectID == shown.projectID && near($0.start, shown.start) && near($0.end, shown.end) })
        else { return .gone }
        guard project != shown.projectID || range.start > shown.start || range.end < shown.end else { return .nothing } // R14 4.35
        let a = max(range.start, shown.start), b = min(range.end, shown.end)
        let known = moves(ctx)
        guard b > a, Credit.segments(project: shown.recordedProject, start: a, end: b, moves: known).contains(where: { $0.project != project }) else { return .nothing }
        let span = DateInterval(start: Credit.date(Credit.ms(a)), end: Credit.date(Credit.ms(b)))
        ctx.insert(TimeMove(fromProject: shown.recordedProject, toProject: project, startedAt: span.start, endedAt: span.end,
                            createdAt: stamp(known, from: shown.recordedProject, range: span, device: device, now: now)))
        try ctx.save()
        return .moved
    }

    /// The same spans cut where moves give them to another project, for words only (R12). Never for what is free or trimmed.
    static func credited(_ taken: [Taken], moves: [Move]) -> [Taken] {
        taken.flatMap { t -> [Taken] in
            let segs = Credit.segments(project: t.projectID, start: t.span.start, end: t.span.end, moves: moves)
            guard t.seen == nil, segs.count > 1 || segs.first.map({ $0.project != t.projectID }) == true else { return [t] }
            return segs.enumerated().map { i, s in
                Taken(projectID: s.project, span: DateInterval(start: i == 0 ? t.span.start : Credit.date(s.start),
                                                               end: i == segs.count - 1 ? t.span.end : Credit.date(s.end)))
            }
        }
    }

    /// The projects a row's time counts for, in order (the Added list's words, R12).
    static func creditedProjects(_ r: SessionRecord, moves: [Move]) -> [UUID] {
        let segs = Credit.segments(project: r.projectID, start: r.startedAt, end: r.endedAt ?? r.startedAt, moves: moves).map(\.project)
        return segs.isEmpty ? [r.projectID] : segs
    }
}
```

- [ ] **Step 5: `Ledger.summaries`** (`Ledger.swift:99-103`) becomes `parts(ctx, since: since).map(\.summary)` with the doc comment "Credited (spec 2026-12-01 change project §5): never use it for the merge or points." `closeStretch` keeps its own fetch (it must not see moves).

- [ ] **Step 6: `Added.swift` (FLAG).** In `addTime` (121-126), after the pieces are inserted and before `ctx.save()`:

```swift
        // A move laid over this time before (moved, removed and added again; or the stint it moved was cut away) would catch it:
        // a move back in the same save keeps it on the project it was added to (R2).
        var known = moves(ctx)
        for r in rows {
            let span = DateInterval(start: r.startedAt, end: r.endedAt!)
            guard Credit.segments(project: projectID, start: span.start, end: span.end, moves: known).contains(where: { $0.project != projectID }) else { continue }
            let m = TimeMove(fromProject: projectID, toProject: projectID, startedAt: Credit.date(Credit.ms(span.start)), endedAt: Credit.date(Credit.ms(span.end)),
                             createdAt: stamp(known, from: projectID, range: span, device: device, now: now))
            ctx.insert(m); known.append(m.move)
        }
```

In `chainStart` (189-196), B12 (user: "From 09:52"): the chain holds only added rows whose time all counts for the running project, whichever project they were added to:

```swift
    static func chainStart(_ ctx: ModelContext, projectID: UUID, startedAt: Date) -> Date {
        let moves = moves(ctx)
        let rows = addedRows(ctx).filter { creditedProjects($0, moves: moves) == [projectID] }
        var start = startedAt
        while let r = rows.first(where: { abs($0.endedAt!.timeIntervalSince(start)) <= Stint.tie && $0.startedAt < start }) { start = r.startedAt }
        return start
    }
```
Update the doc comment: "credited to it (spec 2026-12-01, B12)". `adjoining` and `leadSec` call it, so they follow; Ruling P (floored ends) still holds because the chain is still whole rows.

- [ ] **Step 7: Run, expect PASS;** then `cd Shared && swift test --disable-sandbox` (all; AddedTests, AddedSyncFuzzTests, MergeFuzzTests must stay green). Mutation on a scratch copy: drop the move back, drop the `+ 1` in `stamp`, drop the parity, make `chainStart` ignore moves, make `move` skip the fresh check.
- [ ] **Step 8: Commit** the four source files and the test.

---

### Task 4: Sync

**Files:** Modify `Shared/Sources/StintData/Sync/Rows.swift`, `Mapping.swift`, `SyncEngine.swift`, `RunningSession.swift`; create `Shared/Tests/StintDataTests/MoveSyncTests.swift`; modify `Shared/Tests/StintDataTests/SyncIntegrationTests.swift`.

**Interfaces:**
- Consumes: `TimeMove`, `Ledger.move`, `Ledger.moves`, `Credit.parts`, `Recorded`.
- Produces: `TimeMoveRow` (`id, userID, fromProject, toProject, startedAt, endedAt, createdAt, updatedAt, serverUpdatedAt?`); `Mapping.row(_: TimeMove, userID:) -> TimeMoveRow`; `Mapping.insert(_: TimeMoveRow, in:) -> TimeMove`; push and pull of `time_move`; paged `SyncEngine.events(of:)`; `SessionFeed.fetched: [UUID: Date]`, `SessionFeed.wantsEvents(_:) -> Bool`, `SessionFeed.keep(_:of:at:)`, `SessionFeed.recorded(_:) -> Recorded?`.

- [ ] **Step 1: Failing tests.**

`MoveSyncTests.swift` (no server): two in-memory stores, a Mac and a phone, holding the same recorded rows (insert identical `SessionRecord`s with fixed ids in both). A seeded loop of 300 cases, 20 steps each: a device makes a move on a random row and range with its own `now` (the phone's clock `-600...+600` s off the Mac's), or one direction of sync runs: every dirty `TimeMove` of the sender goes through `SyncCoding.encoder` → `SyncCoding.decoder` as a `TimeMoveRow` and `Mapping.insert` on the receiver if its id is unknown, and is marked synced on the sender. After the case, sync both ways and expect `Credit.rows(Ledger.parts(_, since:))` equal on both (project, ms edges, totals). Also expect, after every move a device makes, that its own rows show the moved range on the chosen project (R3: a tap is never undone by a clock elsewhere).

`SyncIntegrationTests.swift` (local stack, after gate L):

```swift
    @Test func movesSyncBothWays() async throws {
        let (client, uid) = try await signedInClient()
        let mac = try ctx(), phone = try ctx(), dm = defaults(), dp = defaults()
        let p = Project(name: "P"), f = Project(name: "F"); mac.insert(p); mac.insert(f)
        let s = SessionRecord(projectID: p.id, firstTaskID: nil, plannedMin: 0, startedAt: .now.addingTimeInterval(-7200), allowData: Data("[]".utf8))
        s.endedAt = .now.addingTimeInterval(-3600); s.endKind = "stopped"; s.setTotals(sessionTotals(start: s.startedAt, end: s.endedAt!, events: [])); mac.insert(s)
        try mac.save()
        let row = Credit.rows(Ledger.parts(mac, since: .distantPast))[0]
        #expect(try Ledger.whole(mac) { try Ledger.move($0, shown: row, range: DateInterval(start: row.start, end: row.end), to: f.id, fresh: [row], device: Ledger.mac, now: .now) } == .moved)
        try await SyncEngine(client: client, context: mac, defaults: dm).push(userID: uid)
        try await SyncEngine(client: client, context: mac, defaults: dm).push(userID: uid) // again: ignored, no error
        try await SyncEngine(client: client, context: phone, defaults: dp, pushesProfile: false, device: Ledger.phone).pull()
        #expect(try phone.fetch(FetchDescriptor<TimeMove>()).map(\.toProject) == [f.id])
        // R9: a store with no moves reads them from the start, whatever its cursor says
        dp.set(Date.now.timeIntervalSince1970 + 3600, forKey: "sync.watermark.time_move")
        try phone.delete(model: TimeMove.self); try phone.save()
        try await SyncEngine(client: client, context: phone, defaults: dp, pushesProfile: false, device: Ledger.phone).pull()
        #expect(try phone.fetchCount(FetchDescriptor<TimeMove>()) == 1)
    }
```

```swift
    /// Core and the server give the same parts for the same rows (spec §8 Server). Random stints, events and moves with
    /// whole-ms times; Core reads them back from the server, so both sides hold the same numbers.
    @Test func coreAndServerAgree() async throws {
        // One user. 40 cases, each on its own day (now - 40 days + i), one Mac stint of P with 0-8 random events and 0-4 random
        // moves (from P mostly, to P/F/Q, edges anywhere incl. 0-3 ms off the stint's, created_at ties on purpose), all inserted
        // in one store and pushed once. Then: rows = select session_id, project_id, part_start, part_end, focused_sec, offtask_sec,
        // break_sec, idle_sec, sleep_sec from credited_totals where session_id in the cases; Core = Credit.parts(Recorded from the
        // pulled SessionRow and engine.events(of:)) with the pulled moves. Expect equal per session: project, Credit.ms of both
        // edges, all five buckets. Print the seed; on a mismatch print the case.
    }

    @Test func eventsArePaged() async throws { // R1: past one page, the newest events used to be dropped
        // A Mac stint with 7 events, pushed; SyncEngine.pageSize = 3 (restore after); engine.events(of: [id]) returns all 7, ordered by at.
    }
```
Write the two bodies in full from these descriptions. The parity test is the plan's live Core-vs-SQL check (the fixed vectors are the other half): show it can fail by flipping Core's tie order on a scratch copy of `Shared` (rule 11), never by touching the database.

Feed tests (in `MoveSyncTests.swift`): an old feed JSON without `fetched` decodes; `wantsEvents` is true for a row never read, true for one read 5 min after it ended, false for one read 11 min after; `keep` replaces the read stints' events, keeps others listed, drops stints no longer listed; `recorded` has `events == nil` unless fetched, and `[]` for a fetched stint with no events.

- [ ] **Step 2: Run, expect FAIL** (types missing).

- [ ] **Step 3: Rows.** After `SessionRow`:

```swift
/// A move of recorded time (migration 14). Never updated: pushed with ignoreDuplicates. `created_at` is the client's (rule 1).
public struct TimeMoveRow: Codable, Sendable, Equatable {
    public var id: UUID, userID: UUID, fromProject: UUID, toProject: UUID
    public var startedAt: Date, endedAt: Date, createdAt: Date, updatedAt: Date
    public var serverUpdatedAt: Date? = nil
    enum CodingKeys: String, CodingKey {
        case id, userID = "user_id", fromProject = "from_project", toProject = "to_project", startedAt = "started_at", endedAt = "ended_at"
        case createdAt = "created_at", updatedAt = "updated_at", serverUpdatedAt = "server_updated_at"
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(userID, forKey: .userID)
        try c.encode(fromProject, forKey: .fromProject); try c.encode(toProject, forKey: .toProject)
        try c.encode(startedAt, forKey: .startedAt); try c.encode(endedAt, forKey: .endedAt)
        try c.encode(createdAt, forKey: .createdAt); try c.encode(updatedAt, forKey: .updatedAt)
    }
}
```

- [ ] **Step 4: Mapping.** `row(_ m: TimeMove, userID:)` fills every field. `insert(_ r: TimeMoveRow, in ctx:) -> TimeMove`: `TimeMove(fromProject:toProject:startedAt:endedAt:createdAt: r.createdAt)`, then `id = r.id`, `updatedAt = r.updatedAt`, `syncedAt = r.updatedAt`, insert. No project lookup: a move whose project isn't local yet is kept (don't copy the nil-returning inserts of AllowRule/Task, whose cursor moves past them).

- [ ] **Step 5: SyncEngine.**
  - `editableTables` (line 22): add `"time_move"` (realtime binds it).
  - `push` (31-53): after the session block (line 44), `try await pushEditable("time_move", TimeMove.self, ignoreDuplicates: true) { m in (Mapping.row(m, userID: userID), m.updatedAt) }`. Either device pushes every dirty move.
  - `pull` (128-225): at the top, beside the other flags: `if (try? context.fetchCount(FetchDescriptor<TimeMove>())) == 0 { defaults.removeObject(forKey: "sync.watermark.time_move") } // R9: a store without moves (new, reset, or downgraded and back) reads them all`. After the session block (line 199), before point events:
```swift
        let tms: [TimeMoveRow] = try await fetchAll("time_move", column: "server_updated_at")
        var moves = try byID(TimeMove.self, \.id)
        for r in tms where moves[r.id] == nil { moves[r.id] = Mapping.insert(r, in: context) } // never edited: insert only
        advance("time_move", tms.compactMap(\.serverUpdatedAt))
```
  No catch around it (R6): a server without the table must fail the pull loudly.
  - `events(of:)` (311-320): page each chunk of 50 with `pages { self.client.from("session_event").select().in("session_id", values: ids).order("at", ascending: true) }`; drop the ponytail comment.

- [ ] **Step 6: SessionFeed** (`RunningSession.swift:61-78`):

```swift
    /// When each listed stint's events were read: only those stints' events are known here (R1).
    public var fetched: [UUID: Date] = [:]
    enum CodingKeys: String, CodingKey { case rows, events, running, fetched }
    public init(from d: Decoder) throws { // a feed saved by an older build has no `fetched`
        let c = try d.container(keyedBy: CodingKeys.self)
        rows = try c.decode([SessionTotalsRow].self, forKey: .rows); events = try c.decode([SessionEventRow].self, forKey: .events)
        running = try c.decodeIfPresent(RunningSession.self, forKey: .running); fetched = try c.decodeIfPresent([UUID: Date].self, forKey: .fetched) ?? [:]
    }

    /// Read (again): never read, or read before it had been over for 10 minutes. A Mac pushes a row, then its events, so a read
    /// in between misses the last ones; a cache without an age would keep that (R1).
    public func wantsEvents(_ r: SessionTotalsRow) -> Bool {
        guard let end = r.endedAt else { return false }
        return fetched[r.sessionID].map { $0 < end.addingTimeInterval(600) } ?? true
    }

    /// Keeps what was just read for `ids`, and what was read before for stints still listed.
    public mutating func keep(_ read: [SessionEventRow], of ids: [UUID], at now: Date) {
        let listed = Set(rows.map(\.sessionID)), got = Set(ids)
        events = events.filter { listed.contains($0.sessionID) && !got.contains($0.sessionID) } + read
        fetched = fetched.filter { listed.contains($0.key) }
        for id in ids { fetched[id] = now }
    }

    /// A finished row as the parts see it; events only if read.
    public func recorded(_ r: SessionTotalsRow) -> Recorded? {
        guard let end = r.endedAt else { return nil }
        return Recorded(id: r.sessionID, projectID: r.projectID, start: r.startedAt, end: end,
                        events: fetched[r.sessionID] == nil ? nil : SessionEvent.list(events.filter { $0.sessionID == r.sessionID }),
                        totals: SessionTotals(focusedSec: r.focusedSec, breakSec: r.breakSec))
    }
```
(`init()` stays; keep the synthesized `encode`.)

- [ ] **Step 7: Run** `swift test --filter MoveSyncTests`, then the integration tests with the local env, then the whole package. Expect PASS.
- [ ] **Step 8: Commit** the four sources and two tests.

---

### Task 5: Mac data (FLAG: `AppState.swift`, `SyncCoordinator.swift`) — parallel with Task 6

**Files:** Modify `Mac/App/AppState.swift` (`taken` 349-351; new section after `whole` 368-370), `Mac/App/SyncCoordinator.swift:273-283`; test `MacTests/AppStateTests.swift`, `MacTests/SyncCoordinatorTests.swift` (`resetSyncStateMakesEverythingDirty`, line 58).

**Interfaces:**
- Consumes: `Ledger.parts`, `Ledger.move`, `Ledger.moves`, `Ledger.credited`, `Credit.rows`, `Credit.totals`, `MoveResult`.
- Produces (for T7/T8): `AppState.stintRows(day: Date) -> [Part]`, `AppState.movable(_ row: Part, _ range: DateInterval) -> SessionTotals?`, `AppState.moveTime(_ row: Part, _ range: DateInterval, to: UUID) -> MoveResult?` (nil: couldn't save), `AppState.addedProjects(_ r: SessionRecord) -> [UUID]`.

`focusedToday`, `todayStats`, Week and the Switcher's figure need no change: they read `Ledger.summaries` (credited since T3). `closeStretch`, `settle`, `recorded`, `refreshPhone`, `dayLine`, `liveState` stay recorded.

- [ ] **Step 1: Failing tests** in `AppStateTests.swift`: (a) a finished Mac stint today, `moveTime` of the whole row to F: `focusedToday(F)` is its focused time and `focusedToday(P)` 0, `changes` went up; (b) a part move: `stintRows(day:)` shows three rows, the middle on F; `movable` of the middle is its focused figure; (c) `moveTime` with a row drawn before a pull changed it returns `.gone` and writes nothing; (d) an added row moved to F: `taken(now:)` names F; `addedProjects` is `[F]`; (e) a phone stint mirrored into the Mac's store is in `stintRows` and can be moved (either device moves any stint). In `SyncCoordinatorTests.resetSyncStateMakesEverythingDirty`, add a synced `TimeMove` and expect it dirty afterwards.

- [ ] **Step 2: Run, expect FAIL.** `xcodebuild test -scheme StintMac -only-testing:StintMacTests/AppStateTests PRODUCT_BUNDLE_IDENTIFIER=dev.stint.mac.alt8 -derivedDataPath <scratch>/dd-t5 -quiet` (names from `xcodebuild -list`).

- [ ] **Step 3: Implement.**

```swift
    // MARK: change the project of recorded time (spec 2026-12-01)

    /// The day's rows for Stints: finished stints and added time that started that day, as parts (R5, R14).
    func stintRows(day: Date) -> [Part] {
        _ = changes
        let d = calendar.dayInterval(containing: day)
        return Credit.rows(Ledger.parts(ctx, since: d.start).filter { $0.stintStart < d.end })
    }

    /// Focused time `range` of a row would move.
    func movable(_ row: Part, _ range: DateInterval) -> SessionTotals? {
        let id = row.sessionID
        guard let r = try? ctx.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })).first, let end = r.endedAt else { return nil }
        return Credit.totals(Recorded(id: r.id, projectID: r.projectID, start: r.startedAt, end: end, events: r.events, totals: r.totals), from: range.start, to: range.end)
    }

    /// nil if it couldn't be saved; then nothing has changed.
    func moveTime(_ row: Part, _ range: DateInterval, to project: UUID) -> MoveResult? {
        checkpoint()
        let fresh = stintRows(day: row.stintStart)
        guard let r = whole({ try Ledger.move($0, shown: row, range: range, to: project, fresh: fresh, device: Ledger.mac, now: .now) }) else { return nil }
        if r == .moved { refreshLead(); changes += 1; pushLive(); onSessionClosed?() } // the lead may change (B12); syncs soon
        return r
    }

    func addedProjects(_ r: SessionRecord) -> [UUID] { Ledger.creditedProjects(r, moves: Ledger.moves(ctx)) }
```
`taken(now:)`: wrap its result in `Ledger.credited(…, moves: Ledger.moves(ctx))` (R12; words only, `addTime` keeps `recorded(now:)`). `SyncCoordinator.resetSyncState`: add `try clear(TimeMove.self)` beside the others.

- [ ] **Step 4: Run the Mac suite once** (same flags). Expect PASS.
- [ ] **Step 5: Commit** `AppState.swift`, `SyncCoordinator.swift`, both test files.

---

### Task 6: Phone data (FLAG: `PhoneSync.swift`) — parallel with Task 5

**Files:** Modify `iOS/PhoneSync.swift` (refresh 255-288, take 292-298, apply 327-331, rebuild 334-371, unsyncedCount 97-103, taken 588-590, new section near `edit` 612-627); test `iOSTests/PhoneSyncTests.swift`.

**Interfaces:**
- Consumes: T4's `SessionFeed.wantsEvents/keep/recorded`, paged `events(of:)`; T3's `Ledger.parts/move/moves/credited/creditedProjects`; T1's `Credit`.
- Produces (for T7/T8): `PhoneSync.stintRows(day: Date) -> [Part]`, `movable(_:_:) -> SessionTotals?`, `moveTime(_:_:to:) -> MoveResult?`, `addedProjects(_:) -> [UUID]`, `var stintsDay: Date?` (the day the Stints sheet shows; setting it fetches that day's events), `nonisolated static func eventsWanted(_ rows: [SessionTotalsRow], feed: SessionFeed, moves: [Move], dayStart: Date, stintsDay: DateInterval?) -> [UUID]`. `take(_:running:events:read:now:)` gains `read: [UUID]? = nil` (nil: today's ended rows, as before).

- [ ] **Step 1: Failing tests** (`PhoneSyncTests.swift`, using `take`/`apply(week:)` as the existing feed tests do): (a) a Mac feed row of P, moved whole to F by a local `TimeMove`, without events: the snapshot's week line for F has it, P doesn't (R1: whole moves from totals); (b) the same row with a part move and no events: the snapshot counts it all for P, `stintRows` shows one row on P with `exact == false`, `movable` is nil; after `take` with its events read, three rows; (c) `eventsWanted`: today's ended row, a split row from last week, a row on `stintsDay`, and not one already read more than 10 minutes after it ended; (d) `unsyncedCount` counts a dirty `TimeMove`; (e) `moveTime` of own phone stint returns `.moved` and the snapshot follows; (f) `taken(now:)` names the credited project; (g) `addedProjects`.

- [ ] **Step 2: Run, expect FAIL.** `xcrun simctl create StintMoves "iPhone 17"` once; `xcodebuild test -scheme StintPhone -destination 'platform=iOS Simulator,name=StintMoves' -only-testing:StintPhoneTests/PhoneSyncTests -derivedDataPath <scratch>/dd-t6 -quiet`.

- [ ] **Step 3: Implement.**
  - `refresh` (line 273): replace the events line with
```swift
                let wanted = Self.eventsWanted(rows, feed: feed, moves: Ledger.moves(ctx), dayStart: cal.dayInterval(containing: .now).start,
                                               stintsDay: stintsDay.map { cal.dayInterval(containing: $0) })
                let events = try await engine.events(of: wanted)
```
  and pass `read: wanted` to `take`.
  - `take`/`apply(week:)`: set `feed.rows` and `feed.running`, then `feed.keep(events, of: read ?? rows.filter { $0.endedAt != nil && $0.startedAt >= cal.dayInterval(containing: now).start }.map(\.sessionID), at: now)` instead of `feed.events = events`.
  - `eventsWanted`:
```swift
    /// Which Mac stints' events to read (R1): today's (the day line), the day Stints shows, and any a move splits. Each once,
    /// unless it was read before it had been over for 10 minutes.
    nonisolated static func eventsWanted(_ rows: [SessionTotalsRow], feed: SessionFeed, moves: [Move], dayStart: Date, stintsDay: DateInterval?) -> [UUID] {
        rows.filter { r in
            guard let end = r.endedAt, feed.wantsEvents(r) else { return false }
            return r.startedAt >= dayStart || stintsDay?.contains(r.startedAt) == true
                || Credit.segments(project: r.projectID, start: r.startedAt, end: end, moves: moves).count > 1
        }.map(\.sessionID)
    }
```
  - `rebuild` (340-342): `gone`, `run` and `closedStretches` stay recorded (R15, spec §5). Replace the `sessions` line with
```swift
        let moves = Ledger.moves(ctx)
        var sessions = (rows.compactMap(feed.recorded).flatMap { Credit.parts($0, moves: moves) }
                        + Ledger.parts(ctx, since: .distantPast, moves: moves)).map(\.summary)
```
  (`Ledger.parts` on the phone's store is its own finished stints plus added time, as `finished` was.)
  - New section:
```swift
// MARK: change the project of recorded time (spec 2026-12-01)

extension PhoneSync {
    /// The day Stints shows; its Mac stints' events are read on the next refresh (R1).
    var stintsDay: Date? { get { shownDay } set { let was = shownDay; shownDay = newValue; if newValue != nil, newValue != was { syncSoon() } } }

    /// The day's rows: the Mac's from the feed, this phone's and added time from the store. Reads `snapshot`, so a view
    /// that calls it is drawn again after every refresh.
    func stintRows(day: Date) -> [Part] {
        _ = snapshot
        let d = cal.dayInterval(containing: day), ids = localIDs, moves = Ledger.moves(ctx)
        let fed = feed.rows.filter { !ids.contains($0.sessionID) && d.contains($0.startedAt) }.compactMap(feed.recorded)
        return Credit.rows(fed.flatMap { Credit.parts($0, moves: moves) } + Ledger.parts(ctx, since: d.start, moves: moves).filter { $0.stintStart < d.end })
    }

    func movable(_ row: Part, _ range: DateInterval) -> SessionTotals? {
        let id = row.sessionID
        let r = feed.rows.first { $0.sessionID == id }.flatMap(feed.recorded)
            ?? (try? ctx.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })).first).flatMap { s in
                s.endedAt.map { Recorded(id: s.id, projectID: s.projectID, start: s.startedAt, end: $0, events: s.events, totals: s.totals) } }
        return r.flatMap { Credit.totals($0, from: range.start, to: range.end) }
    }

    /// nil if it couldn't be saved; then nothing has changed.
    func moveTime(_ row: Part, _ range: DateInterval, to project: UUID) -> MoveResult? {
        let fresh = stintRows(day: row.stintStart)
        guard let r = whole({ try Ledger.move($0, shown: row, range: range, to: project, fresh: fresh, device: Ledger.phone, now: .now) }) else { return nil }
        if r == .moved { rebuild(now: .now); Task { if optimistic == nil { await show() }; await refresh() } }
        return r
    }

    func addedProjects(_ r: SessionRecord) -> [UUID] { Ledger.creditedProjects(r, moves: Ledger.moves(ctx)) }
}
```
  with `@ObservationIgnored private var shownDay: Date?` among the stored properties (`optimistic` is `private`: make it `fileprivate` or move the section into the class body, whichever compiles with the least change).
  - `unsyncedCount`: add `+ ((try? ctx.fetch(FetchDescriptor<TimeMove>())) ?? []).filter(\.isDirty).count` (sign-out must warn, research 4.30).
  - `taken(now:)`: wrap in `Ledger.credited(…, moves: Ledger.moves(ctx))` (R12).
  - `rebuild` re-sets `running`, which re-runs `setLead` (line 21), so a move that changes the lead (B12) reaches the dial and Live Activity.

- [ ] **Step 4: Run the iPhone suite once** on `StintMoves`. Expect PASS.
- [ ] **Step 5: Commit** `iOS/PhoneSync.swift`, `iOSTests/PhoneSyncTests.swift`.

---

### Task 7: The Stints screen (FLAG: `AddTime.swift`, visibility only)

**Files:** Create `SharedUI/Stints.swift`, `MacTests/StintsTests.swift`; modify `SharedUI/AddTime.swift` (visibility of `cantSave` line 6, `speak` 10, `drawnAgain` 14, `onTheLine` 20, `FormButtons` 160-175, `title` 347-349).

**Interfaces:**
- Consumes: `Part`, `SessionTotals`, `MoveResult`, `AddTimeForm.days(now:)`, `AddTimeForm.picked(_:in:)`, `Row`, `Heading`, `BlockStyle`, `WordStyle`, `Chevron.choice/opens`, `spentText`, `clockText`, `Theme`.
- Produces (for T8): `StintsRow(open:)`; `StintsForm(projects: [Project], rows: (Date) -> [Part], movable: (Part, DateInterval) -> SessionTotals?, move: (Part, DateInterval, UUID) -> MoveResult?, name: (UUID) -> String, close: () -> Void, dayShown: (Date?) -> Void = { _ in }, now: () -> Date = { .now }, say: (String) -> Void = speak)`; pure `StintsMenu.projects(_ all: [Project], row: Part) -> [Project]`, `MoveCheck.make(row:from:to:totals:) -> MoveCheck`.

- [ ] **Step 1: Failing tests** (`MacTests/StintsTests.swift`, pure, like `AddTimeTests`):
  - `StintsMenu.projects`: active projects by name, plus the row's recorded and shown project when archived (R8), each once.
  - `MoveCheck`: To before From → "To must be after From"; a range inside the break → "No focused time in this range."; `totals` nil → the R1 reason; From 08:40 on a row from 08:40:37 snaps to 08:40:37, To 09:52 on a row to 09:52:37 snaps to 09:52:37 (R14 4.26); a minute in the middle stays; `sec` is the focused figure.
  - Rendering (as `AddTimeTests` renders forms): a day with two rows shows start, project with chevrons, focused length (`1h 00m`, R14 4.24); choosing the shown project calls `move` with `.nothing` and announces nothing; a `.gone` result redraws and says "This stint has changed."; `nil` shows "Couldn’t save. Try again." under that row; Move part shows "Move 42m" for a 42-minute focused range.

- [ ] **Step 2: Run, expect FAIL** (alt8, own DerivedData; `xcodegen generate` first for the new files).

- [ ] **Step 3: `AddTime.swift` visibility:** `cantSave`, `speak`, `drawnAgain`, `onTheLine` become internal; `FormButtons` becomes internal with `var verb = "Add"` used as `"\(verb) \(spentText(sec))"`; `title(_:)` becomes `static func title(_ d: Date, in days: [Date]) -> String`, its one caller updated. No behaviour change: `AddTimeTests` must pass unchanged.

- [ ] **Step 4: `SharedUI/Stints.swift`**

```swift
import SwiftUI
import Core
import StintData

/// R1: the phone hasn't read this Mac stint's events. CONTROLLER: confirm the copy.
let notHere = "This stint’s details haven’t reached your iPhone yet."
let stintChanged = "This stint has changed."

/// What a row's project menu lists (R8): active projects, and this row's recorded and shown ones even if archived, so moving back works.
enum StintsMenu {
    static func projects(_ all: [Project], row: Part) -> [Project] {
        all.filter { $0.archivedAt == nil || $0.id == row.recordedProject || $0.id == row.projectID }.sorted { $0.name < $1.name }
    }
}

/// What Move part would move (spec §2). Edges a picked minute under a minute from the row's are the row's (R14 4.26).
struct MoveCheck: Equatable {
    var range: DateInterval?
    var sec: Int?
    var problem: String?
    static func make(row: Part, from: Date, to: Date, totals: (DateInterval) -> SessionTotals?) -> MoveCheck {
        func edge(_ d: Date) -> Date { abs(d.timeIntervalSince(row.start)) < 60 ? row.start : abs(d.timeIntervalSince(row.end)) < 60 ? row.end : min(max(d, row.start), row.end) }
        let a = edge(from), b = edge(to)
        guard b > a else { return .init(problem: "To must be after From") }
        guard let t = totals(DateInterval(start: a, end: b)) else { return .init(problem: notHere) }
        guard t.focusedSec > 0 else { return .init(problem: "No focused time in this range.") }
        return .init(range: DateInterval(start: a, end: b), sec: t.focusedSec)
    }
}

/// Opens Stints, just above Add time at the end of the Day list.
struct StintsRow: View {
    let open: () -> Void
    #if os(macOS)
    private let touch: CGFloat = 32
    #else
    private let touch: CGFloat = 44
    #endif
    var body: some View {
        Button(action: open) {
            Row(opens: true, bold: false) { Text("Stints").fontWeight(.semibold) }
                .overlay(alignment: .trailing) { Chevron.opens().accessibilityHidden(true) }
                .frame(minHeight: touch, alignment: .top).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One row per finished stint and added time of a day; each project is a menu (spec §2).
struct StintsForm: View {
    let projects: [Project]
    let rows: (Date) -> [Part]
    let movable: (Part, DateInterval) -> SessionTotals?
    let move: (Part, DateInterval, UUID) -> MoveResult?
    let name: (UUID) -> String
    let close: () -> Void
    var dayShown: (Date?) -> Void = { _ in }
    var now: () -> Date = { .now }
    var say: (String) -> Void = speak
    @State private var chosenDay: Date?
    @State private var part: Part?
    @State private var stuck: Part?
    @State private var drawn = 0

    private var days: [Date] { AddTimeForm.days(now: now()) }
    private var day: Date { AddTimeForm.day(chosenDay ?? days[0], in: days) }

    var body: some View {
        let _ = drawn
        Group {
            if let part { MovePartForm(row: part, projects: StintsMenu.projects(projects, row: part), movable: movable, move: move, name: name,
                                       done: { self.part = nil; drawn += 1 }, say: say) }
            else { list }
        }
        .padding(16)
        .drawnAgain($drawn)
        .onChange(of: day, initial: true) { _, d in dayShown(d) }
        .onDisappear { dayShown(nil) }
    }

    private var list: some View {
        let shown = rows(day)
        return VStack(alignment: .leading, spacing: 0) {
            Heading("Stints")
            Row("Day") {
                Picker("Day", selection: Binding(get: { day }, set: { chosenDay = $0; stuck = nil })) {
                    ForEach(days, id: \.self) { Text(AddTimeForm.title($0, in: days)).tag($0) }
                }.labelsHidden().onTheLine(menu: true)
            }
            if shown.isEmpty { Row(opens: true) { Text("Nothing recorded on this day.") } } // CONTROLLER: confirm copy
            ForEach(shown, id: \.start) { r in
                Row(clockText(r.start)) {
                    Menu {
                        ForEach(StintsMenu.projects(projects, row: r)) { p in
                            Button { choose(r, p.id) } label: { if p.id == r.projectID { Label(p.name, systemImage: "checkmark") } else { Text(p.name) } }
                        }
                        Divider()
                        Button("Move part") { part = r }
                    } label: { HStack(alignment: .firstTextBaseline, spacing: 6) { Text(name(r.projectID)); Chevron.choice() } }
                    .menuStyle(.button).buttonStyle(.plain).onTheLine(menu: true)
                    if stuck == r { Text(cantSave).font(.stint(15)).foregroundStyle(Theme.error) }
                } value: { Text(spentText(r.totals.focusedSec)) }
            }
            HStack { Button("Close", action: close).buttonStyle(BlockStyle()).keyboardShortcut(.cancelAction) }.padding(.vertical, 12)
        }
    }

    /// Straight away, no confirmation (spec §2). The row is looked up again in `move` (R14 4.34).
    private func choose(_ r: Part, _ p: UUID) {
        stuck = nil
        switch move(r, DateInterval(start: r.start, end: r.end), p) {
        case nil: stuck = r; say(cantSave)
        case .gone: say(stintChanged)
        case .moved, .nothing: break
        }
        drawn += 1
    }
}

/// Moves a range of one row (spec §2).
struct MovePartForm: View {
    let row: Part
    let projects: [Project]
    let movable: (Part, DateInterval) -> SessionTotals?
    let move: (Part, DateInterval, UUID) -> MoveResult?
    let name: (UUID) -> String
    let done: () -> Void
    var say: (String) -> Void = speak
    @State private var from: Date?
    @State private var to: Date?
    @State private var target: UUID?
    @State private var error: String?

    var body: some View {
        let range = row.start...row.end
        let check = MoveCheck.make(row: row, from: from ?? row.start, to: to ?? row.end) { movable(row, $0) }
        let project = target ?? projects.first { $0.id != row.projectID }?.id
        VStack(alignment: .leading, spacing: 0) {
            Heading("Move part")
            Row("Stint") { Text("\(clockText(row.start)) to \(clockText(row.end))") }
            Row("From") { picker("From", $from, row.start, range) }
            Row("To") { picker("To", $to, row.end, range) }
            Row("Project", opens: true, bold: false) {
                Picker("Project", selection: Binding(get: { project }, set: { target = $0 })) {
                    ForEach(projects) { Text($0.name).tag(Optional($0.id)) }
                }.labelsHidden().onTheLine(menu: true)
            }
            Row("Moves") { Text(check.problem ?? spentText(check.sec ?? 0)) }
            FormButtons(sec: check.problem == nil ? check.sec : nil, error: error,
                        add: { if let r = check.range, let p = project { press(r, p) } }, close: done, verb: "Move")
        }
    }

    private func picker(_ label: String, _ v: Binding<Date?>, _ start: Date, _ range: ClosedRange<Date>) -> some View {
        DatePicker(label, selection: Binding(get: { v.wrappedValue ?? start }, set: { v.wrappedValue = AddTimeForm.picked($0, in: range); error = nil }),
                   in: range, displayedComponents: .hourAndMinute).labelsHidden().onTheLine()
    }

    private func press(_ r: DateInterval, _ p: UUID) {
        switch move(row, r, p) {
        case nil: error = cantSave; say(cantSave)
        case .gone: say(stintChanged); done()
        case .moved, .nothing: done()
        }
    }
}
```
Deviations to make it compile (e.g. `FormButtons`' argument order, `Menu` styling per platform, `ForEach` id) are fine; list them. The ids of rows: use `\.start` only if unique per day; otherwise `"\(sessionID)\(start)"`.

- [ ] **Step 5: Run** `StintsTests` then the Mac suite once (alt8, own DerivedData). Render the list and Move part like Task 6 of Add time did, and look at them.
- [ ] **Step 6: Commit** `SharedUI/Stints.swift`, `SharedUI/AddTime.swift`, `MacTests/StintsTests.swift`.

---

### Task 8: Wire in, words, docs (FLAG: `AddTime.swift`)

**Files:** Modify `SharedUI/AddTime.swift` (`TimeForm` 121-129, `AddTimeForm` 232-292), `Mac/UI/MenuBarView.swift` (`MacTimeForm` 111-130, `MacTaskList` 225-248), `Mac/UI/MainWindow.swift:63`, `iOS/UI/BoardView.swift` (95, 335-373), `DESIGN.md:71`; tests `MacTests/StintsTests.swift`, `iOSTests/PhoneSyncTests.swift` (or the phone's existing screen test file).

**Interfaces:**
- Consumes: T5 and T6 producers; T7 views.
- Produces: the Stints row on both devices; `TimeForm.stints`; Add time's Added list names the credited projects (R12).

- [ ] **Step 1: Failing tests:** the Mac Day list renders "Stints" above "Add time" and opening it shows `StintsForm`; the phone's board list has the row and `TimeSheet(.stints)` shows the form; an added row moved half to F reads "Stint and Freelance, 08:40 to 09:52" in Add time's Added list (R12: names in order, each once, joined by " and ").
- [ ] **Step 2: Implement.**
  - `TimeForm`: `case add, earlier(UUID), stints` (`stands` is already true for it).
  - `AddTimeForm`: `var projectsOf: (SessionRecord) -> [UUID] = { [$0.projectID] }`; `lines()` uses `projectsOf($0).map(name).joined(separator: " and ")`. Mac passes `projectsOf: app.addedProjects`, phone `sync.addedProjects`.
  - Mac: `MacTaskList` gets `let stints: () -> Void` and shows `StintsRow(open: stints).disabled(projects.isEmpty)` just before `AddTimeRow`; `MenuBarView` and `MainWindow.DayScreen` pass `{ form = .stints }`. `MacTimeForm`: `case .stints: StintsForm(projects: allProjects, rows: app.stintRows, movable: app.movable, move: app.moveTime, name: name, close: close)` with `@Query private var allProjects: [Project]` (archived ones too, for R8).
  - Phone: `BoardView` line 95: `StintsRow { openForm(.stints) }.disabled(projects.isEmpty).plainRow()` before the Add time row. `TimeSheet`: `case .stints: StintsForm(projects: projects, rows: sync.stintRows, movable: sync.movable, move: sync.moveTime, name: projectName(in: projects), close: close, dayShown: { sync.stintsDay = $0 })` (its `projects` query already holds archived ones).
  - `DESIGN.md` Structure line: "Day ends with Stints and Add time; the dial's start time opens Started earlier." (README is the user's file: not touched.)
- [ ] **Step 3: Run** both suites once (Mac alt8 own DerivedData; iPhone on `StintMoves`). Render both screens; look at chevrons and columns against DESIGN.md.
- [ ] **Step 4: Commit** the files above.

---

## Controller steps (not for implementers)

- [ ] Before T7: confirm or change the two proposed strings (R1 reason, "This stint has changed.", and "Nothing recorded on this day.").
- [ ] Spec §9 Limits, add: the iPhone shows a Mac stint split by a move on its recorded project until it has read that stint's details (R1); a late stint of the moved project inside a moved range moves too (R10); a goal can fail to rise for days before its project existed, for archived projects, or by under 0.005 h (R11, existing); moving the same hour between projects can pay goal points more than once (B15, user accepted); a reinstalled Mac lists only the stints it has pulled (4.31); a closed result stays as it was when the move synced after the day closed (research Part 3). Spec §5: the dial's lead counts only added time credited to the running project (B12). Commit the spec edit separately.
- [ ] Gate L (local apply, Task 2 Step 3).
- [ ] Final review of the whole change (read-only, `git archive HEAD`), then the final fix round.

## Ship and install order

1. Check the other sessions and `git status`; if local main holds their unfinished commits, ship from a scratch clone (memory: clean-clone install). Full suites on what ships: `swift test` (Shared, with the integration env), `supabase test db`, Mac (alt8), iPhone (`StintMoves`). Push to `origin main` (standing rule).
2. **Gate H: apply migration 14 (and 15 if one exists) to hosted Supabase. Needs the user's own yes, asked separately. Apply before any new app is installed (R6): a new app's pull fails on every sync against a server without `time_move`.** `supabase migration list --linked` first (only 14/15 pending), then `supabase db push --linked`, then `supabase migration list --linked` again to see them applied. Old apps keep working: `session_totals` is unchanged and they don't know the table.
3. iPhone first (add time Ruling II), with nothing running or unsynced: Release build (hosted URL in the built Info.plist, team 63Q7M3DVRK), `xcrun devicectl device install app` with the phone awake on the same Wi-Fi.
4. Then the Mac: no open stint, back up the store and the old app to `~/Library/Application Support/Stint-backups/<date>-change-project`, quit, Release build from the working tree (it carries the user's uncommitted `Switcher.swift`, which is never committed), swap, launch, check it syncs.
5. Check on the devices: move part of a stint on the Mac; after a sync the phone shows the same rows and Week; move it back on the phone; the Mac follows.
6. Delete the `StintMoves` simulator. Local stack test accounts stay (nothing deleted without the user's yes).
