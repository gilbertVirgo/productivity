# Task first, on a timeline
**Date:** 2026-12-15 · **Status:** approved, not built · **Updated:** 2026-12-16, planning by conversation; one screen · **Mockups:** https://claude.ai/artifact/7N8bbNh9d4VGQYqeuVFeu6

> "I started a task on my desktop and assumed it would keep going on my phone, but it stopped after 10 minutes. Now I can't track the time I did because I accidentally started the task a few more times."
> "I always prefer visual elements to date/time inputs."
> "I want to be primarily task-driven now rather than project-driven. Projects should be optional, and I want to call them groups."
> "I really want the app to be completely simplified, so that it's almost just limited to this timeline page." The default way to change it is Speak; touch is second.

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
13. ~~Goals and sharing stay per group.~~ Replaced by 52: goals and sharing go.
14. Week totals show each group plus one "No group" row (now in the timeline, decision 51).
15. Start without a task: it runs as "Untitled", named later.
16. Switching task ends the stint and starts the next at the same moment: one bar per task.
17. Old stints with no task keep the group they were recorded under. No tasks are invented.

Proposed with the design, approved with it:

18. Four stages, each shipped and installed on its own: task first (§2), timeline (§3), planning (§4), nudges (§5).
19. Dragging snaps to 5 minutes and to the edges of nearby bars and the now line.
20. Stretches under a minute stay hidden behind "Show".
21. A planned block whose time passes unstarted goes back to Not planned. Planned tasks don't carry over to tomorrow.
22. Plan my day opens the planning conversation (§4.2); its separate picking screen goes. (Replaced on 2026-12-16; was: opens Day with Not planned showing.)
23. Whatever Speak hears goes through the conversation (§4.2). (Replaced on 2026-12-16; was: a spoken task with a time lands on the timeline.)
24. The share pictures keep their layout; "project" becomes "group" in their words. (Week and Settings: replaced by 51 and 53.)
25. Later, not in these stages: visual controls in place of the remaining pickers (Settings ping times), and the Mac noticing iPhone use so a Mac stint isn't marked idle.

Added 2026-12-16, planning by conversation, chosen by the user:

26. Stint helps plan the day in a conversation, with the timeline on screen, filling in and stretching as you talk.
27. It talks both ways: you speak, it answers out loud and in words on screen. Typing works at any point.
28. iPhone and Mac.
29. Stint asks one question at a time (what first, how long, lunch); you can say anything else at any point and it follows.
30. It suggests each length from your past stints when it can, else its own guess; you confirm or give another.
31. It plans, then checks in at each block's end.
32. Lunch and breaks are break blocks: when one starts, tracking goes on break.
33. When the tasks don't fit the day, it says so and asks: drop, shorten, or work later.
34. After your ramble it offers tasks you already have.
35. It guesses each task's group from past tasks and says which; it asks only when it can't tell.
36. Blocks sit back to back unless you ask for a gap.
37. At a check-in, if the task isn't done, it asks how to make room; nothing moves until you say.
38. The workday is 09:00 to 17:00. A change in the conversation is for today only; the default is a Setting.
39. Hands-free turns: it listens again after speaking, a pause ends your turn, a tap interrupts it, Mute is one tap.
40. The Speak key opens the conversation, morning or mid-day.
41. Check-ins away from the app are a notification (iPhone) or panel (Mac) with Done, 15 more, and Talk.
42. Planning by conversation is part of stage 3; check-ins are part of stage 4.

Proposed with it:

43. Before 09:00 the plan starts at 09:00; later, at the next 5 minutes from now.
44. Stint's voice is the system's on-device voice. Your speech is heard on the device, as Speak is today; only the words go to the server.
45. The conversation is not kept after the day's plan is done; the plan is.
46. Without a connection the conversation can't run; Day says so and planning is by dragging.

Added 2026-12-16, one screen, chosen by the user:

47. The app is one screen: the day's timeline. No tab bar.
48. Speak is the main way to change the timeline; touch is second, and also happens on the timeline.
49. Adding by hand is a long press on empty time, like Apple Calendar: a phantom block appears under the finger and follows it; letting go makes it and opens a details panel (name, group; the time is shown and changed with the block's handles). Past time is added time; future time is a planned task.
50. Tapping a block opens the same details panel (plus Start for a planned block, Stop for the running one).
51. The Week screen goes. Days change by swiping or the header's chevrons; pulling down at the top of a day shows this week's totals by group.
52. Goals, share links and Friends go.
53. Settings is one short page from a gear in the header: Groups (name, menu bar name, and on Mac Off Mac and on-task apps and websites), Workday, Reminders, Account.
54. A wide Speak key runs across the bottom. Speaking opens the conversation over the lower half; the timeline stays visible above it.
55. A one-line strip replaces the dial: task, group, running time, Stop.
56. Wind down and its picture go through Speak: the evening reminder opens the conversation ("What's not finished?"), which offers the picture at the end.
57. Mac keeps the menu bar and its panel (strip, a short timeline, Speak) and a window that is the same timeline, with the conversation as a right-hand column. The switcher and suggestions stay.
58. Not planned stays, folded under the timeline ("Not planned 2 ⌄").

Proposed with it:

59. The one screen is stage 2: the tab bar, Week, the dial, goals, share links and Friends go when the timeline arrives.
60. Goal and share tables and functions stay on the server, unused; removing them is a later cleanup migration (needs the user's yes). Stage 1 no longer changes them.

## 2. Stage 1: task first, groups optional
### 2.1 Words
"Project" becomes "group" in every word the user sees: Settings › Groups, the group menu, "No group", the share pictures. Storage keeps its names (`project` table, `Project` model, `project_id` columns) to avoid a rename migration; new code and comments say group where they mean the user's word. DESIGN.md rule 5 and 7 change to "group".

### 2.2 What a stint is
- A stint always has a task (`first_task_id`, now meaning "its task"). New stints write `project_id` null.
- Start with no task creates a task titled "" with no group, shown as "Untitled". Naming it later (strip, timeline) sets the title.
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
- Goals and share pages: not changed in stage 1; they go from the apps in stage 2 (decisions 52, 59, 60).

### 2.6 Mac
- Off-task checks use the current task's group's allow list; no group, no checks. Off Mac stays a group flag.
- The switcher, menu bar panel and suggestions list tasks (today's planned, then recent), with their group's icon. Chord + one key picks a task.

### 2.7 Migration (hosted, needs the user's yes)
One migration: `task.project_id` and `session.project_id` nullable; `time_move` gains `kind` (default `project`), `task_id`, `cancels`, nullable `from_project`/`to_project`; updated `credited_parts` and views; pgTAP for each. No check constraints (R13 of change project). Both apps install together; an older app reading a null project is the known risk, so install both the same day.

## 3. Stage 2: the timeline, the one screen
The whole app, iPhone and Mac (mockups: the "One screen" page; gestures on boards 1 to 5).

**Layout, iPhone.** Top to bottom: a header line (day name with chevrons, the day's total, a gear for Settings); the strip (decision 55: yellow while tracking, grey on break, white "Not tracking" with Start); the timeline, scrolling; Not planned, folded; the Speak key across the bottom. Pulling down at the top shows "This week" (totals by group, No group, total) above the day. No tab bar.

**Layout, Mac.** Window: the same, full width, no sidebar; Speak opens the conversation as a right-hand column. Menu bar panel: the strip, a short timeline around now, the Speak key, Open Stint and Quit. Settings is its own window (groups on the left, the selected group's pane on the right).

**Timeline.**
- The day downward: past bars in ink, named by task; the running stint in yellow; a 2 pt now line with its time in the label column. 92 pt hour column, lines not boxes, as DESIGN.md.
- Idle or asleep inside a finished stint: a dashed box, "Idle on your Mac, 1h 7m", with **Count it**.
- Stretches under a minute hidden; "3 starts under a minute aren't shown. Show".
- Tap a bar: it selects (2 pt outline, square handles top and bottom) and the details panel slides up from the bottom: Name (a text field), Group, Time ("10:10 to 11:27, 1h 17m"), Delete, Undo, Done. Mac: a popover beside the bar.
- Drag a handle: the bar resizes, snapping (decision 19); a neighbour it reaches shrinks, or is marked "will be deleted. Undo brings it back." On release it saves (moves, or added time for empty stretches). No confirm.
- Long press (Mac: click and drag) on empty time: a phantom block (grey, dashed outline, its times) follows the finger in 5 minute steps; letting go makes it and opens the details panel with Name focused. Past time saves as added time; future time as a planned task (§4.1). Leaving Name empty and closing removes it.
- The running bar's top edge is Started earlier.
- The day switches by swiping (Mac: arrows); the Day menu stays for VoiceOver.
- Gone: the horizontal day line, the Stints screen, Add time's From/To and Day pickers, Move part, the tab bar, the Week screen, the big dial, goals, share links, Friends, and the separate Wind down screen (decision 56).

## 4. Stage 3: planning on the timeline
### 4.1 Planned blocks
- `task.planned_at` (timestamptz, null = not planned), synced. A block's length is `estimate_min`, 30 if none.
- Future blocks: white with a 2 pt ink outline. Drag to move, drag edges to change the estimate, drag back to Not planned to unplan.
- **Not planned** under the timeline: every open task, each with a six-dot grip (44 pt target, read "Drag onto the day").
- Long press on empty future time makes a new planned task (§3).
- Tap a block for its details; Start starts it. The strip reads "17:04 of 27m"; a dashed outline shows the planned end.
- Running over: later blocks stay; where the running bar overlaps one, the block draws in the right half of the column.
- Past its end and never started: `planned_at` cleared, back to Not planned.
- iPhone folds time before the running stint into "Earlier today, 1h 23m ⌄". Mac shows the whole day.
- Next, Later and the Plan my day picking screen go; done tasks are the past bars.
- Migration: `task.planned_at`, and `day_plan` (§4.2).

### 4.2 Planning by conversation
Mockups: the "Plan by talking" page (an iPhone prototype you step through, the Mac window, check-ins).

**Screen.** iPhone: the Speak key opens the conversation over the lower half of the one screen; the timeline stays above, scrolled to the day's start, with a dashed "Day ends" line. The panel: Cancel and Done, your last words in soft text, Stint's latest words large (21 pt semibold), then the voice level, Listening or Speaking, Mute and Type. (The "Plan by talking" prototype shows it full screen; the "One screen" page is the layout to build.) Mac: in the window, the timeline in the middle column and the conversation as a thread on the right, latest at the bottom.

**Flow.** Opened by the morning ping, Plan my day, or Speak.
1. "Morning. What do you want to get done today? Ramble, I'm listening." (Mid-day: "What's changed?")
2. After the ramble: the tasks it heard, then "You also have Book the dentist and Renew domain. Any of those today?"
3. "What do you want to start with?" The answer appears on the timeline at once, at the plan's start, with a suggested length.
4. "Invoice December took about 50 minutes last time. An hour?" The block stretches to the length agreed.
5. It carries on through the tasks, asks when lunch is ("45 minutes, like usual?" once there is a usual), and places it.
6. Too much: "Tidy receipts would run to 17:45, past 17:00. Shorten it, or work later today?" The block shows past the Day ends line, its bottom edge dashed.
7. Done: "6h 15m of work, finishing at 16:00. Start Invoice December now?" with Start and Not yet.
You can drag blocks while it talks; it sees the change and says so in a few words.

**How it works.**
- A new edge function, `plan-day`, calls Claude with the conversation so far, the day's plan as it stands (blocks, breaks, day start and end, now), open tasks, groups, and for each task title seen before its usual length (median focused minutes of its past stints).
- Claude answers with words to say and a list of changes: add task (title, group guess), place (task, start, minutes), set length, remove, add break (start, minutes), set day (start, end). The app applies each change to the timeline as it arrives, then speaks the words.
- Changes are ordinary planned blocks (`planned_at`, `estimate_min`) and `day_plan` rows: nothing is saved that dragging couldn't save. Done keeps them; Cancel puts the day back as it was when the conversation opened.
- Speech in: the on-device recogniser Speak already uses; a pause of about 1.2 s ends your turn. Speech out: the system voice; a tap stops it and listens.
- Same model as `parse-tasks` to start; switch if answers are slow or poor. No key: the function returns 503 and the app says planning by talking is unavailable.

**`day_plan`** (synced, one row per user and day): `day` (date), `starts_at`, `ends_at` (today's hours; absent = the Setting), `breaks` (jsonb list of start and minutes, each named, Lunch by default). Replaces the phone-only DayPlan. Break blocks are grey, labelled, draggable like tasks; when one starts, tracking goes on break (the existing break), and ends with it.

**Settings.** Workday, 09:00 to 17:00 by default (a row of its own, decision 53).

**Wind down** (decision 56): the evening reminder opens the conversation: "Invoice December and Tidy receipts aren't finished. Leave them for another day, or are any done?" It ends by offering the day's picture to share.

## 5. Stage 4: nudges and check-ins
- At a block's `planned_at`: iPhone local notification, Mac menu bar banner: "Invoice December, planned for now", with **Start** (switches if something is running). Ignored, nothing changes.
- Rescheduled whenever `planned_at` changes or syncs; one nudge per block; none for blocks planned in the past.
- **Check-in** at the end of a block that is running: "Invoice December's time is up. Write the outline is next, at 10:00." Done (marks it done and starts the next block), 15 more (stretches this block; later blocks stay, per decision 8), Talk (opens the conversation: "How much longer? 20 minutes means Write the outline starts at 10:20 … or we can shorten it."; nothing moves until you say). In the app, the same three on the strip.
- (2026-12-17, after use) A running task that isn't planned but has an estimate checks in the same way, that long after it started. A check-in left unanswered for 10 minutes stops the task at its end: what ran on after counts for nothing (the Mac at once; the phone, for its own stints, the next time the app runs). The check-in says so: "If you don't answer by 13:10, it stops at 13:00."
- (2026-12-17) Talking can fix recorded time: `add_past` counts its range for the task even over recorded time (it also brings back deleted time), and `remove_past {from, to}` takes recorded time off ("I forgot to stop it, I finished at 1"). plan-day is sent today's recorded bars for this.

## 6. Tests
- Core: Credit vectors for each move kind, overlaps, undo, group-follows-task, taskless old stints. Same vectors in pgTAP.
- Timeline push rules (pure): stretch into a neighbour, cover it, shrink back while dragging restores it, snapping.
- Undo: every gesture undoes to identical credited totals.
- Planning: missed block returns to Not planned; overlap layout; nudge scheduling on change and sync.
- Conversation: `plan-day` with recorded transcripts and a fixed plan state gives changes that apply cleanly (Deno tests with a stubbed Claude, like parse-tasks); the app applies a change list to a plan (pure, Core); Cancel restores the opening plan; too-much detection; day start rule (decision 43).
- Check-ins: Done starts the next block; 15 more stretches only this block.
- Mac UI tests per the existing harness (alt bundle id); iPhone on simulator, then hardware.

## 7. Limits
- Changing a task's group rewrites past totals.
- Storage keeps "project" names.
- A Mac stint with no input is still marked idle; Count it fixes it after the fact (decision 25 prevents it later).
- Moves on a running stint: none, as today; only its start moves.
- Planning by talking needs a connection and Claude; its cost has no per-user cap yet (as parse-tasks).
