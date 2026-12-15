# Task first, on a timeline
**Date:** 2026-12-15 · **Status:** approved, not built · **Mockups:** https://claude.ai/artifact/7N8bbNh9d4VGQYqeuVFeu6

> "I started a task on my desktop and assumed it would keep going on my phone, but it stopped after 10 minutes. Now I can't track the time I did because I accidentally started the task a few more times."
> "I always prefer visual elements to date/time inputs."
> "I want to be primarily task-driven now rather than project-driven. Projects should be optional, and I want to call them groups."

What happened that morning (Mac store, 2026-12-15): added time 10:10 to 10:20; a Mac stint 10:20:53 to 11:27:59 with 0 s focused and 4026 s idle, because the Mac saw no input from its start (5 minute idle check, backdated to the stint's start); then iPhone stints of 14 s, 44 s, 5 s and 3 m 29 s. The Stints list showed none of the Mac stint, so there was nothing to fix.

## 1. Decisions
Chosen by the user:
1. Stints become a vertical timeline: bars on a day, stretched or shrunk by dragging, like a calendar.
2. Visual controls over date and time pickers, here and, later, everywhere.
3. From the timeline: rename a task, delete, stretch or shrink. Stretching into a neighbour shrinks it, or deletes it once covered. Deleting can be undone.
4. Renaming a bar renames its task. A bar with no task gets a new task.
5. Shrink, delete and the rest are stored by extending moves (laid over recorded time, never editing it).
6. The timeline is the Day screen, replacing the horizontal day line.
7. Tasks are planned on the timeline (option B), not listed beside it.
8. Running over leaves later planned blocks where they are.
9. A planned block's start time nudges you.
10. Task first. Projects become optional and are called groups. A task can join a group; its time counts toward that group.
11. A task's time always counts toward its current group, past weeks included.
12. Groups keep their allow lists. A task with no group is never off task.
13. Goals and sharing stay per group. Ungrouped time counts toward no goal and isn't shared.
14. Week shows each group plus one "No group" row.
15. Start without a task: it runs as "Untitled", named later.
16. Switching task ends the stint and starts the next at the same moment: one bar per task.
17. Old stints with no task keep the group they were recorded under. No tasks are invented.

Proposed with the design, approved with it:

18. Four stages, each shipped and installed on its own: task first (§2), timeline (§3), planning (§4), nudges (§5).
19. Dragging snaps to 5 minutes and to the edges of nearby bars and the now line.
20. Stretches under a minute stay hidden behind "Show".
21. A planned block whose time passes unstarted goes back to Not planned. Planned tasks don't carry over to tomorrow.
22. Plan my day opens the Day screen with Not planned showing; its separate picking screen goes.
23. A spoken task with a time ("invoice at 2") lands on the timeline; without one, in Not planned.
24. Week, Settings and the share pictures keep their layout; "project" becomes "group" in their words.
25. Later, not in these stages: visual controls in place of the remaining pickers (Settings ping times), and the Mac noticing iPhone use so a Mac stint isn't marked idle.

## 2. Stage 1: task first, groups optional
### 2.1 Words
"Project" becomes "group" in every word the user sees: Settings › Groups, the group menu, "No group", share pages. Storage keeps its names (`project` table, `Project` model, `project_id` columns) to avoid a rename migration; new code and comments say group where they mean the user's word. DESIGN.md rule 5 and 7 change to "group".

### 2.2 What a stint is
- A stint always has a task (`first_task_id`, now meaning "its task"). New stints write `project_id` null.
- Start with no task creates a task titled "" with no group, shown as "Untitled". Naming it later (dial, timeline) sets the title.
- Switching task ends the running stint and starts the next one at the same instant on the same device. Breaks, idle and sleep stay inside a stint as now.
- **A stint's group** (one rule everywhere, Swift and SQL): if it has a task, the task's current group (none if the task has none); if it has no task (old stints only), its recorded `project_id`.

### 2.3 Tasks
- `task.project_id` becomes nullable. Changing a task's group moves all its time (decision 11).
- Tasks may be shared across days: one task can have stints on many days and planned on one.

### 2.4 Moves, extended
A move still covers a range and is never edited; the newest (`created_at` ms, then lower id) wins per stretch, as in Credit today. New moves are not scoped to a recorded project; they apply to every finished recorded stretch in their range.

| kind | means | made by |
|---|---|---|
| `project` | the existing kind: recorded project → another (from/to project). Kept so old moves still count. | no new UI |
| `task` | the stretch counts as `task_id`'s time (its group follows) | stretching into a neighbour, drawing over a bar |
| `focus` | idle, sleep and off-task in the stretch count as focused; task unchanged | Count it, stretching over own idle |
| `remove` | the stretch counts for nothing | shrink, delete |
| `cancel` | the move named in `cancels` no longer counts | Undo |

Undo saves a `cancel` naming the gesture's moves, so the stretch counts exactly as before them, older moves included. One gesture can save several moves (a stretch that crosses two neighbours); Undo cancels them all. Added time keeps its own rows: a gesture that grew into empty time also removes the added rows it made, as Add time's Remove does.

### 2.5 Totals, goals, sharing
- `credited_parts` / `credited_totals` (SQL) and `Credit.parts` (Swift) apply all four kinds and report each part's task and group. The shared vectors (MoveVectorsTests, 08_time_move_test.sql) gain cases for each kind and for group-follows-task.
- `session_totals` consumers that group by project switch to the stint's group (§2.2).
- Goals per group. Closed goal results are never recomputed (as today): a task joining a group lifts the current week only.
- Share pages show groups; ungrouped time is never shared.

### 2.6 Mac
- Off-task checks use the current task's group's allow list; no group, no checks. Off Mac stays a group flag.
- The switcher, menu bar panel and suggestions list tasks (today's planned, then recent), with their group's icon. Chord + one key picks a task.

### 2.7 Migration (hosted, needs the user's yes)
One migration: `task.project_id` and `session.project_id` nullable; `time_move` gains `kind` (default `project`), `task_id`, `cancels`, nullable `from_project`/`to_project`; updated `credited_parts`, views and `share_data`; pgTAP for each. No check constraints (R13 of change project). Both apps install together; an older app reading a null project is the known risk, so install both the same day.

## 3. Stage 2: the timeline
Day screen, iPhone and Mac (mockups: boards A/B and 1 to 5).
- Dial on top. Below, the day downward: past bars in ink, named by task; the running stint in yellow; a 2 pt now line with its time in the label column. 92 pt hour column, lines not boxes, as DESIGN.md.
- Idle or asleep inside a finished stint: a dashed box, "Idle on your Mac, 1h 7m", with **Count it**.
- Stretches under a minute hidden; "3 starts under a minute aren't shown. Show".
- Tap a bar: it selects (2 pt outline, square handles top and bottom). The area above the timeline shows Task (a text field), Time ("10:10 to 11:27", length), Delete, Undo, Done.
- Drag a handle: the bar resizes, snapping (decision 19); a neighbour it reaches shrinks, or is marked "will be deleted. Undo brings it back." On release it saves (moves, or added time for empty stretches). No confirm.
- Long press (Mac: click and drag) on empty past time draws a block; name it and choose a group; saved as added time.
- The running bar's top edge is Started earlier.
- The day switches by swiping (Mac: arrows); the Day menu stays for VoiceOver.
- Gone: the horizontal day line, the Stints screen, Add time's From/To and Day pickers, Move part.

## 4. Stage 3: planning on the timeline
- `task.planned_at` (timestamptz, null = not planned), synced. A block's length is `estimate_min`, 30 if none.
- Future blocks: white with a 2 pt ink outline. Drag to move, drag edges to change the estimate, drag back to Not planned to unplan.
- **Not planned** under the timeline: every open task, each with a six-dot grip (44 pt target, read "Drag onto the day").
- Long press (Mac: click and drag) on empty future time makes a new planned task; name it there.
- Tap a block to start it. The dial reads "17:04 of 27m planned"; a dashed outline shows the planned end.
- Running over: later blocks stay; where the running bar overlaps one, the block draws in the right half of the column.
- Past its end and never started: `planned_at` cleared, back to Not planned.
- iPhone folds time before the running stint into "Earlier today, 1h 23m ⌄". Mac shows the whole day.
- Next, Later and the Plan my day picking screen go; done tasks are the past bars.
- Migration: `task.planned_at`.

## 5. Stage 4: nudges
- At a block's `planned_at`: iPhone local notification, Mac menu bar banner: "Invoice December, planned for now", with **Start** (switches if something is running). Ignored, nothing changes.
- Rescheduled whenever `planned_at` changes or syncs; one nudge per block; none for blocks planned in the past.

## 6. Tests
- Core: Credit vectors for each move kind, overlaps, undo, group-follows-task, taskless old stints. Same vectors in pgTAP.
- Timeline push rules (pure): stretch into a neighbour, cover it, shrink back while dragging restores it, snapping.
- Undo: every gesture undoes to identical credited totals.
- Planning: missed block returns to Not planned; overlap layout; nudge scheduling on change and sync.
- Mac UI tests per the existing harness (alt bundle id); iPhone on simulator, then hardware.

## 7. Limits
- Changing a task's group rewrites past totals and shared pages, except closed goal results.
- Storage keeps "project" names.
- A Mac stint with no input is still marked idle; Count it fixes it after the fact (decision 25 prevents it later).
- Moves on a running stint: none, as today; only its start moves.
