# Stage 3: planning on the timeline. Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Tasks are planned as blocks on the day's timeline, by dragging or by talking: the Speak key opens a conversation (speech in on the device, the system voice out) whose answers change the timeline as they arrive. The evening reminder opens it to wind down.

**Architecture:** A plan is pure data in Core (`Plan`, minutes from local midnight: the day's hours, breaks, blocks) and a change list (`PlanChange`) applied to it by a pure function. StintData reads a plan from the store (`task.planned_at`/`estimate_min`, the synced `DayPlanRecord`), applies a reply's changes (new tasks, done, spoken past time, then the pure plan) and writes it back; Cancel restores a snapshot. A new edge function `plan-day` asks Claude (as `parse-tasks` does) for `{say, changes}` and validates them. One SwiftUI `TalkModel` runs the hands-free turns on both apps.

**Tech Stack:** Swift 6, SwiftUI, SwiftData, Speech, AVFoundation (AVSpeechSynthesizer); Supabase Postgres + pgTAP; Deno edge function, Anthropic SDK with zod structured output.

**Spec:** docs/superpowers/specs/2026-12-15-task-first-timeline-design.md §4 (decisions 7-9, 21-23, 26-46, 49, 54, 56, 58).

## Global Constraints
- DESIGN.md: lines not boxes, radius 0, yellow only for tracking, no em dashes or middle dots in copy, no uppercase labels, 92 pt label column. Planned blocks: white with a 2 pt ink outline; breaks grey, labelled.
- One new migration; no check constraints (R13); local Supabase only; never deploy.
- Nothing is saved that dragging couldn't save: planned blocks are `planned_at` + `estimate_min`, breaks and today's hours are `day_plan`.
- One Speak key, one conversation. Adding tasks and spoken past time go through it (the old Speak, Plan my day picking screen, parse-tasks calls in the apps go).
- Commit on main, own hunks only (never README.md, never project.yml's hostname line).

---

### Task 1: Migration and pgTAP
**Files:** Create `supabase/migrations/20261216000018_planning.sql`, `supabase/tests/09_planning_test.sql`; Modify `supabase/tests/03_realtime_test.sql`, `supabase/config.jsonc` (plan-day verify_jwt).
- [ ] Tests first: `task.planned_at` exists and is nullable; `day_plan` has `user_id, day, starts_at, ends_at, breaks (default '[]'), updated_at, server_updated_at`, primary key `(user_id, day)`; RLS: B sees none of A's rows, can't insert for A; a stale update (older `updated_at`) is skipped; `server_updated_at` is stamped; a task with source `timeline` inserts (check dropped, R13); 03 lists `day_plan` in the publication.
- [ ] Migration: `alter table task add column planned_at timestamptz`, `drop constraint task_source_check`; `create table day_plan (...)` with `owner_all` policy, `reject_stale` and `stamp_server_updated_at` triggers, index `(user_id, server_updated_at)`, grants as migration 10, realtime publication.
- [ ] `supabase test db` green. Commit `feat(db): planned tasks and day plans`.

### Task 2: Core plan and change list (TDD)
**Files:** Replace `Shared/Sources/Core/DayPlan.swift` with `Plan.swift`; tests `Shared/Tests/CoreTests/PlanTests.swift` (DayPlanTests goes).
**Produces:**
```swift
public struct PlanBreak: Codable, Equatable, Sendable { name: String; start: Int; minutes: Int }      // minutes from midnight
public struct PlanBlock: Equatable, Sendable { task: String; start: Int; minutes: Int; end: Int }     // task: uuid string or a reply's ref
public struct Plan: Equatable, Sendable {
  start: Int; end: Int; breaks: [PlanBreak]; blocks: [PlanBlock]
  static func firstStart(now: Int, dayStart: Int) -> Int       // decision 43: dayStart, or the next 5 minutes from now
  func free(minutes: Int, from: Int) -> Int                    // first gap that fits, back to back (decision 36)
  func applying(_ c: [PlanChange], from: Int, length: (String) -> Int) -> Plan
  var overrun: [PlanBlock]                                     // blocks ending after `end` (decision 33)
}
public enum PlanChange: Equatable, Sendable, Decodable { addTask(ref,title,groupID,newGroup), place(task,start?,minutes?), setLength(task,minutes),
  remove(task), done(task), addBreak(name,start,minutes), removeBreak(name), setDay(start,end), addPast(task,from,to), offerStart(task), offerPicture }
public struct PlanReply: Decodable { say: String; changes: [PlanChange] }  // unknown change types are skipped
public enum Planned { static func missed(_ b: [(id: UUID, start: Date, minutes: Int)], running: UUID?, now: Date) -> [UUID] }  // decision 21
public enum Talk { static func opener(_ mode, unfinished: [String], morning: Bool) -> String }
```
- [ ] Tests: place with and without a start (back to back, skipping a break), set length, remove, a break added, moved (same name) and removed, set day, overrun, first start before 09:00 and mid-morning, missed (ended, running kept, future kept), reply decoding skips an unknown type, openers.
- [ ] Commit `feat(core): plans and change lists`.

### Task 3: StintData: sync and apply
**Files:** `Models.swift` (`TaskItem.plannedAt`, `@Model DayPlanRecord { day: String (unique), startsAt, endsAt: Date?, breaksData: Data }`), `Sync/Rows.swift` (`TaskRow.plannedAt`, `DayPlanRow`), `Sync/Mapping.swift`, `Sync/SyncEngine.swift` (push upsert on `user_id,day`, pull by `server_updated_at`, realtime table), create `Planning.swift` and `Sync/PlanDay.swift` (`PlanRequest`, `SyncEngine.planDay`); `TimelineEdits.swift` (`addBlock(task:)` for spoken past). Delete `DayPlanning.swift`, `VoiceSave.swift`, `Sync/ParseTasks.swift`, `Core/VoiceTasks.swift`, `Core/ParseGate.swift` and their tests.
**Produces:**
```swift
Planning.plan(ctx, day: Date, now: Date, workday: (Int, Int), cal: Calendar) -> Plan
Planning.apply(_ reply: PlanReply, ctx, plan: Plan, day:, now:, workday:, cal:, recorded: [DateInterval], device:) throws -> Planning.Applied  // created task ids, past edits, offers
Planning.Opening.take(ctx, day:) ; opening.restore(ctx, created: [UUID], edits: [TimelineEdit], device:, now:)
Planning.clearMissed(ctx, running: UUID?, now:) -> Bool
Planning.request(ctx, turns:, mode:, plan:, now:, usual: [UUID: Int], todayMin: [UUID: Int]) -> PlanRequest
```
- [ ] Tests: a task's planned_at and a day plan map both ways; apply places a new task by ref, groups it, marks done, adds past time only where free; Cancel restores the opening plan exactly (tasks, estimates, breaks, created tasks deleted, past time removed); missed blocks cleared.
- [ ] `swift test --disable-sandbox` green. Commit `feat(data): sync plans; apply a conversation's changes`.

### Task 4: plan-day edge function
**Files:** Create `supabase/functions/plan-day/{index.ts,plan.ts,claude.ts,plan_test.ts,deno.json}`; move parse-tasks' wire-time helpers to `_shared/wire.ts`.
- [ ] Tests with a stubbed Claude: 405, 401, 400 (no messages), 413, 503 without a key, 502 on failure; changes cleaned: unknown task ids dropped, refs only from add_task in the same reply, HH:mm converted to minutes, bad minutes dropped (1-720), past ranges kept only today or yesterday and before now, unknown types dropped; the request's state reaches the caller.
- [ ] `deno test` green (plan-day and parse-tasks). Smoke test with `supabase functions serve` if a key is configured. Commit `feat(fn): plan-day`.

### Task 5: Planned blocks on the timeline
**Files:** `SharedUI/DayTimeline.swift`, `iOS/PhoneSync.swift`, `Mac/App/AppState.swift`.
- [ ] Blocks white with a 2 pt outline; breaks grey and labelled; a block under the running bar draws in the right half; dashed outline at the running task's planned end, strip "17:04 of 27m"; drag blocks (draggable) onto the day and to Not planned; selected block's handles change its length; long press (Mac: drag) on future time makes a planned task and opens the details panel (Name, Group, Time, Start, Delete, Done); missed blocks cleared each minute; break blocks start and end a break on the device that tracks; iPhone folds earlier time ("Earlier today, 1h 23m"). Not planned rows get the six-dot grip.
- [ ] Both schemes build. Commit `feat: planned blocks on the timeline`.

### Task 6: The conversation
**Files:** Create `SharedUI/Talk.swift` (TalkModel + TalkView); Modify `iOS/UI/RootView.swift`, `iOS/Pings.swift`, `Mac/UI/MainWindow.swift`, `Mac/UI/MenuBarView.swift`, `Mac/App/AppState.swift`; delete `iOS/UI/PlanDayView.swift`, `Mac/UI/SpeakForm.swift`, `SharedUI/DictateModel.swift`, the old Speak tests.
- [ ] Speak opens the panel over the lower half (iPhone) or a right-hand thread column (Mac; the menu bar's Speak opens the window with it). Hands-free: speak, listen, a 1.2 s pause ends the turn, tap interrupts, Mute, Type. Changes apply as they arrive; Cancel restores; Done keeps. Morning reminder: plan; evening: wind down (offers the picture on iPhone). 503: "Planning by talking isn't available. Drag tasks onto the day instead."
- [ ] Mac and iPhone test targets green, both schemes build. Commit `feat: plan the day by talking`.

### Task 7: Docs and push
- [ ] DESIGN.md (rule 5 words, Structure), push.
