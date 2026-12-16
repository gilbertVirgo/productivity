# Stage 2: the timeline, the one screen. Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Both apps become one screen: header, strip, the day's vertical timeline (edited by touch), Not planned, the Speak key; Settings is one page. Week, the dial, goals, share links, Friends, Stints, Add time's form and Wind down go.

**Architecture:** Pure rules in `Core/Timeline.swift` (push neighbours, snap, what a resize saves, shown bars, idle boxes). `StintData/TimelineEdits.swift` turns a gesture into moves (task + focus to claim, remove to give up, cancel to undo) and added time for empty stretches, returning a `TimelineEdit` that Undo takes back. One SwiftUI timeline in `SharedUI/DayTimeline.swift` draws a `TimelineSource` (AppState on the Mac, PhoneSync on the phone).

**Tech Stack:** Swift 6, SwiftUI, SwiftData, XcodeGen. No SQL change: stage 1's move kinds carry everything.

**Spec:** docs/superpowers/specs/2026-12-15-task-first-timeline-design.md §3, decisions 1-9, 19-20, 47-60.

## Global Constraints
- DESIGN.md: lines not boxes, radius 0, yellow only for tracking, no em dashes or middle dots in copy, no uppercase labels, 92 pt label column.
- Moves are never edited; Undo saves `cancel` moves and removes the added rows the gesture made.
- Future time is inert (stage 3). Wind down screen goes; the evening reminder opens the app.
- Local Supabase only. Commit on main, own hunks only.

### Task 1: Core timeline rules (TDD)
**Files:** Create `Shared/Sources/Core/Timeline.swift`, `Shared/Tests/CoreTests/TimelineTests.swift`; Modify `SessionAccounting.swift` (`idleStretches`).
- [ ] Tests: push end into a neighbour shrinks it; covering it deletes it; shrinking back restores it (push from the drag's start state); start edge alike; bounds (now) and minimum length; snap to 5 minutes, to a near edge, to now; `saves` for grow and shrink both ends; `shown` hides rows under a minute and counts them; `idle` gives idle/asleep stretches minus what focus or remove moves cover.
- [ ] Implement; `swift test --disable-sandbox --filter Timeline` green. Commit `feat(core): timeline rules`.

### Task 2: Saving gestures (TDD)
**Files:** Create `Shared/Sources/StintData/TimelineEdits.swift`, `Shared/Tests/StintDataTests/TimelineEditsTests.swift`.
- [ ] `TimelineEdit { moves, added, tasks }`; `Ledger.resize`, `claim`, `remove`, `countIt`, `addBlock`, `name`, `regroup`, `undo`.
- [ ] Tests: stretching into a neighbour gives the time to the bar's task, focused; shrink removes; delete removes; Count it counts idle as focused; growing into empty time adds rows for the task; Undo of each gives identical credited totals; a taskless bar gets a new task when named.
- [ ] Commit `feat(data): save timeline gestures`.

### Task 3: Shared UI
**Files:** Create `SharedUI/DayTimeline.swift` (TimelineSource, header, strip, timeline, details, week totals, Not planned, Speak key). Delete `SharedUI/Stints.swift`, `WeekResults.swift`; trim `AddTime.swift` to what Speak uses; `DayLineView` and `GoalBar` go.

### Task 4: iPhone
**Files:** `iOS/UI/RootView.swift` (one screen), `Sheets.swift` (Settings one page), `PhoneSync.swift` (TimelineSource), `Pings.swift` (evening opens the app); delete `WeekView.swift`, `WindDownView.swift`, `BoardView.swift` (what survives moves), `RundownPicture`. Widgets: Week widget without goals. iOS tests updated.

### Task 5: Mac
**Files:** `Mac/UI/MainWindow.swift` (one screen, Speak column), `MenuBarView.swift` (panel per sMacPanel), `StintApp.swift` (Settings scene), `ProjectsView.swift` (group pane: no goal, no Friends), `AppState.swift` (TimelineSource); delete `FriendsView.swift`, share links (`StintData/Sync/ShareLinks.swift`, SyncCoordinator's), Week. Mac tests updated (alt bundle id).

### Task 6: Verify and push
- [ ] `swift test --disable-sandbox`; xcodegen; build StintMac and StintPhone; Mac and iPhone test targets; DESIGN.md Structure; push.
