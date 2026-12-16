# Stage 4: nudges and check-ins. Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A planned block's start nudges you ("Invoice December, planned for now", Start), and the end of a running block checks in ("Invoice December's time is up. Write the outline is next, at 10:00.": Done, 15 more, Talk), as an iPhone notification, a Mac panel by the menu bar, and on the strip in the app.

**Architecture:** One pure Core function turns the planned blocks, the running task and now into the alerts due later (`CheckIn.alerts`); another answers a check-in on a `Plan` (`CheckIn.answer`). StintData reads the blocks from the store and writes the answer back (`Planning.alerts`, `Planning.answer`). The iPhone schedules the alerts as local notifications every time it publishes (local edit, sync, running change); the Mac polls every 15 s for an alert whose time has come and shows it in a floating panel (the existing `NudgePanelController`). Talk opens the stage 3 conversation with the check-in's opening line.

**Tech Stack:** Swift 6, SwiftUI, SwiftData, UserNotifications, AppKit NSPanel.

**Spec:** docs/superpowers/specs/2026-12-15-task-first-timeline-design.md §5, §6 (check-ins, nudge scheduling), decisions 8, 9, 31, 37, 41.

## Global Constraints
- DESIGN.md copy: no em dashes or middle dots, no uppercase labels, yellow only for tracking, lines not boxes, radius 0.
- Ignored, nothing changes. One nudge per block; none for blocks in the past; rescheduled when `planned_at` changes or syncs.
- 15 more stretches only this block; later blocks stay (decision 8). Talk moves nothing until you say (decision 37).
- No migration, no server change. Commit on main, own hunks only (never README.md, never project.yml's hostname line).

---

### Task 1: Core alerts and answers (TDD)
**Files:** Create `Shared/Sources/Core/CheckIn.swift`, `Shared/Tests/CoreTests/CheckInTests.swift`.
**Produces:**
```swift
public struct PlanAlert: Equatable, Sendable {
    public enum Kind: String, Sendable { case nudge, checkIn = "checkin" }
    public var kind: Kind, task: UUID, at: Date, title: String, body: String
    public var id: String { "plan.\(kind.rawValue).\(task.uuidString)" }   // one per block
}
public enum CheckIn {
    public enum Answer: Sendable { case done, more }
    public static let more = 15
    /// Nudges at each block's start still ahead (not the running task's), and the running block's check-in at its end, by time.
    public static func alerts(_ blocks: [(task: UUID, title: String, start: Date, minutes: Int)], running: UUID?, now: Date,
                              clock: (Date) -> String) -> [PlanAlert]
    /// Done: the block goes, and the next block (by start, after this one's) is to start. More: only this block grows 15 minutes.
    public static func answer(_ a: Answer, task: String, plan: Plan) -> (plan: Plan, next: PlanBlock?)
    /// Talk's opening line: "How much longer? 20 minutes means Write the outline starts at 10:20, or we can shorten it."
    public static func opener(next: (title: String, start: Date)?, now: Date, clock: (Date) -> String) -> String
}
```
- [ ] Tests: a future block gives one nudge at its start, title "<Task>, planned for now", body "10:00 to 10:30"; a block in the past or starting now gives none; the running block gives no nudge but a check-in at its end, title "<Task>’s time is up", body "<Next> is next, at 10:00." (empty with no next); a running block already over gives none; ids are one per block; changing a block's start moves its alert (rescheduled). Done on a plan of a, b, c (a running) gives next b and a plan without a; More gives a 45 → 45+15 with b and c unchanged; opener with and without next.
- [ ] `swift test --disable-sandbox --filter CheckInTests` red, implement, green. Commit `feat(core): nudges and check-ins`.

### Task 2: StintData: read and answer
**Files:** Modify `Shared/Sources/StintData/Planning.swift`; test `Shared/Tests/StintDataTests/PlanningTests.swift`.
**Produces:**
```swift
Planning.alerts(_ ctx: ModelContext, running: UUID?, now: Date) -> [PlanAlert]      // every open planned task, any day
Planning.answer(_ a: CheckIn.Answer, task: UUID, _ ctx: ModelContext, now: Date, workday: (start: Int, end: Int)) -> TaskItem?  // next to start
Planning.opener(_ ctx: ModelContext, task: UUID, now: Date, workday:) -> String
```
- [ ] Tests: Done marks the task done and returns the next planned task; 15 more sets its estimate +15 and leaves the next block's planned_at; alerts skip done and deleted tasks.
- [ ] Green. Commit `feat(data): answer check-ins`.

### Task 3: iPhone
**Files:** `iOS/Pings.swift` (categories `plan.nudge` with Start, `plan.checkin` with Done, 15 more minutes, Talk it through; `plan(_ alerts:)` serialised: asks permission once if never asked, replaces pending `plan.` requests; response hook), `iOS/PhoneSync.swift` (`onPlanAlerts` called from `publish()`, `answerPlan(action:task:)`), `iOS/StintPhoneApp.swift` (wiring), `iOS/UI/RootView.swift` (Talk route opens the conversation with the opener; strip shows Done, 15 more, Talk once the running block's time is up), `SharedUI/Talk.swift` (`opener:` override), `SharedUI/DayTimeline.swift` (`checkInDue(task:now:)` helper).
- [ ] Builds; simulator: a block 1 to 2 minutes ahead nudges, Start starts it; its end checks in; strip shows the three.
- [ ] Commit `feat(ios): nudges and check-ins`.

### Task 4: Mac
**Files:** `Mac/App/AppState.swift` (`planAlert`, `watchPlan()` 15 s timer, `checkPlan(at:)`, `answer(_:task:)`, `talkOpener`), `Mac/UI/NudgePanel.swift` (`PlanAlertView`), `Mac/UI/MenuBarView.swift` (strip's three), `Mac/UI/MainWindow.swift` (opener), `Mac/StintApp.swift` (`watchPlan()`); test `MacTests/AppStateTests.swift` (`checkPlan` shows a nudge once its time passes; Done answers and starts the next).
- [ ] Mac tests green (alt bundle id). Commit `feat(mac): nudges and check-ins`.

### Task 5: Permission words, docs, push
- [ ] `project.yml` speech and microphone strings say planning the day by talking (own hunk only); `xcodegen generate`.
- [ ] DESIGN.md Structure: nudges and check-ins line. All suites green, both schemes build, push.
