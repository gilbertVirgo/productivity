# Stage 1: task first, groups optional. Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stints track tasks, not projects; projects become optional "groups" whose time follows their tasks; moves gain the task, focus, remove and cancel kinds in Swift and SQL alike.

**Architecture:** Storage keeps `project` names. A stint records its task in `first_task_id` and, from now on, `project_id` null. One rule gives a stint's group everywhere: its task's current group, else (old stints) its recorded project. `Credit.segments/parts` (Swift) and `credited_parts` (SQL) lay all move kinds over recorded time: an attribution layer (`project`, `task`, `remove`, newest wins) and a focus layer (`focus`), with `cancel` taking named moves out first. The tracker's unit becomes a task; off-task checks use its group's allow list.

**Tech Stack:** Swift 6 / SwiftUI / SwiftData (Shared package, Mac and iOS apps), Supabase Postgres + pgTAP, XcodeGen.

**Spec:** docs/superpowers/specs/2026-12-15-task-first-timeline-design.md §2 (decisions 10-17, 52, 59, 60). Build brief: BUILD.md in the session scratchpad.

## Global Constraints
- UI copy: "project" becomes "group" in every word the user sees; storage and model names stay `project`. No em dashes or middle dots in copy.
- Goals, share pages, `share_data` and Friends are not changed (stage 2 removes them from the apps).
- One new migration file; no check constraints, no new foreign keys on `time_move` (R13: one bad row stops all sync).
- Don't build stage 2 UI; screens stage 2 deletes (Week, dial, Stints, Day line, goals, Friends, Add time form) only compile and stay correct.
- Local Supabase only. Commit on main, only own hunks; never README.md or project.yml's hostname line.

---

### Task 1: Migration and pgTAP

**Files:** Create `supabase/migrations/20261216000017_task_first.sql`; Modify `supabase/tests/08_time_move_test.sql`.

- [ ] Add vectors V17-V24 to 08 (tasks T1 in P, T2 in F, T3 no group, T4 in Q; stints with `project_id` null and a task). Printed `group/task start-end focused/break`, `-` for none:
  - V17 task move T2 09:00-09:30 over a T1 stint: `P/T1 08:40-09:00 1200/0; F/T2 09:00-09:30 1080/720; P/T1 09:30-09:52 1320/0`
  - V18 focus 09:25-09:45 over a T1 stint idle 09:30-09:40: `P/T1 08:40-09:25 1980/720; P/T1 09:25-09:45 1200/0; P/T1 09:45-09:52 420/0`
  - V19 focus over all of it: `P/T1 08:40-09:52 3600/720`
  - V20 remove 09:00-09:30: `P/T1 08:40-09:00 1200/0; P/T1 09:30-09:52 1320/0`
  - V21 task move T2 (10:00), remove (10:05), cancel naming the remove: `F/T2 08:40-09:52 3600/720`
  - V22 group follows task: recorded P, task T4 (in Q): `Q/T4 08:40-09:52 3600/720`
  - V23 task with no group T3: `-/T3 08:40-09:52 3600/720`
  - V24 a project move P to F doesn't touch a stint recorded with no project: `P/T1 08:40-09:52 3600/720`
  - plus: a task and a session with null project insert; `session_totals` lists `first_task_id`.
- [ ] Run `supabase test db`: fails (no columns).
- [ ] Migration: `task.project_id`, `session.project_id`, `time_move.from_project/to_project` drop not null; `time_move` adds `kind text not null default 'project'`, `task_id uuid`, `cancels uuid`; index `(user_id, ended_at)` and `(user_id, cancels) where cancels is not null`; `session_totals` re-created with `first_task_id` appended; drop `credited_totals` and the old `credited_parts`; new `credited_parts(p_user, p_project, p_task, p_start, p_end, p_events)` returning `(project_id, task_id, part_start, part_end, focused..sleep)`; `credited_totals` re-created with `task_id`; grants as migration 15.
- [ ] `supabase test db` passes. Commit `feat(db): tasks without groups, move kinds`.

### Task 2: Core credit with move kinds

**Files:** `Shared/Sources/Core/Moves.swift`, `Progress.swift`; tests `MoveVectorsTests.swift`, `MovesTests.swift`.

**Produces:**
```swift
public enum MoveKind: String { case project, task, focus, remove, cancel }
public struct Move { id, kind, fromProject: UUID?, toProject: UUID?, taskID: UUID?, cancels: UUID?, start, end, createdAt }
  // + init(id:fromProject:toProject:start:end:createdAt:) for project moves
public struct Recorded { id, projectID: UUID?, taskID: UUID? = nil, start, end, events, totals }
public struct Part { sessionID, recordedProject: UUID?, projectID: UUID? /* group */, taskID: UUID?, stintStart, start, end, totals, exact }
Credit.Segment { start, end: Int64, task: UUID?, project: UUID?, focus: Bool } // removed stretches left out
Credit.segments(task:project:start:end:moves:group:) -> [Segment]
Credit.isSplit(task:project:start:end:moves:) -> Bool
Credit.parts(_:moves:group:) -> [Part]; Credit.totals(_:from:to:); Credit.rows(_:)
SessionSummary.projectID: UUID?
```
- [ ] Vectors V17-V24 in `MoveVectorsTests` with `group = [T1: P, T2: F, T4: Q]`; tests: cancel of an unknown id does nothing, R1 for a removal without events.
- [ ] `swift test --disable-sandbox --filter Move` fails; implement; passes. Commit `feat(core): move kinds and group follows task`.

### Task 3: Tracker tracks a task

**Files:** `Shared/Sources/Core/Tracker.swift`, `TrackerTests.swift`.
- [ ] `TrackedProject` becomes `TrackedTask { id /* task */, allowlist: Allowlist? /* nil: no group, never off task */, offMac }`; `.started(taskID:at:)`, `StretchResult.taskID`. Test: a task with no group is never off task but still goes idle.
- [ ] Commit `feat(core): track tasks`.

### Task 4: StintData

**Files:** `Models.swift` (SessionRecord.projectID optional; TimeMove kind/taskID/cancels, optional projects), `Sync/Rows.swift`, `Sync/Mapping.swift` (tasks and sessions without a project), `Sync/SyncEngine.swift` (session_totals select gains first_task_id), `Sync/RunningSession.swift`, `Sync/SessionCommand.swift` (`switchTo(taskID:)`, payload `task_id`; a switch without it is `.legacy`), `Ledger.swift` (`openStretch(taskID:projectID:)`, `groups(ctx)`), `Moves.swift` (parts with groups; stamp over all moves; Move part needs a recorded project), `Added.swift` (Taken gains taskID; addTime with taskID writes project null and counters any move over its pieces; chainStart by task), `Settling.swift` (midnight origins by project and task; tail pieces keep their task; PhoneLedger starts with a task), `Board.swift` (current = the tracked task; tasks without a group; `Board.untitled`), `DayPlanning.swift`, `VoiceSave.swift`, `Core/VoiceTasks.swift` (no group allowed), `Core/WidgetSnapshot.swift` ("No group" line).
- [ ] Fix StintData tests; add: a tail piece keeps its task; a task row with no project maps both ways; `Board.untitled`; a switch command round-trips task_id.
- [ ] `swift test --disable-sandbox` all green. Commit `feat(data): stints belong to tasks`.

### Task 5: Mac

**Files:** `Mac/App/AppState.swift`, `SyncCoordinator.swift`, `Mac/UI/Switcher.swift` (with the user's uncommitted edits), `MenuBarView.swift`, `NudgePanel.swift`, `MainWindow.swift`, `ProjectsView.swift`, `SpeakForm.swift`, `FriendsView.swift`; MacTests.
- [ ] AppState: `task` (tracked TaskItem), `project` = its group; `switchTo(_ task:)`, `switchTo(taskID:)`, `start()` (Untitled), `tap`; off-task from the group's list, none without a group; suggestions list the suggested group's tasks (Untitled when it has none); Live Activity names task and group.
- [ ] Switcher: tasks only (previous first, then open tasks by recent use), filtered by title or group name, group icon, 1-9 picks.
- [ ] Words: group. Mac tests green with the alt bundle id. Commit `feat(mac): track tasks, groups optional`.

### Task 6: iPhone, widgets, shared UI

**Files:** `iOS/PhoneSync.swift`, `iOS/UI/*.swift`, `iOS/LiveActivities.swift`, `Widgets/*.swift`, `SharedUI/AddTime.swift`, `Stints.swift`, `DayLineBar.swift`, `ProjectIcon.swift`; iOSTests.
- [ ] Tap sends `switchTo(taskID:)` after a push; Start (no task) on the idle dial; group menus offer "No group"; Stints rows without a recorded project show their task and group as words (no menu); Started earlier adds to the running stint's task.
- [ ] Words: group. iOS tests green. Commit `feat(ios): track tasks, groups optional`.

### Task 7: DESIGN.md, full verification, push
- [ ] DESIGN.md rules 4, 5, 7 say group. All suites, both schemes build, Mac and iOS test targets. Push.
