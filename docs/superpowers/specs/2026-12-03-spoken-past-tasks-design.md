# Spoken past tasks
**Date:** 2026-12-03 · **Status:** approved 2026-12-03 (9 to 11 approved after revision), not built · **Builds on:** Add time (`2026-11-30-add-time-design.md`, must ship first) and the ramble in Plan my day / Speak (`iOS/UI/PlanDayView.swift`, `DayPlanning`)

> "Let's say it's mid-afternoon and I might want to say, hey, I forgot to enter a task between 1:30 and 2:10 p.m. when I picked up a gazebo. And then that should plot itself on the timeline. It should be its own task."

## 1. Decisions
Chosen by the user:
1. A range that touches recorded time **fills gaps only**, as Add time does. The task is saved either way.
2. The project is chosen **like any dictated row**: Claude picks it, suggests a new one, or the row says "Choose project".
3. A vague time ("around 2") gets a **guessed range**, shown as a guess and editable.
4. Spoken times can be **today or yesterday**.

Proposed with the design, approved with it:
5. Time still goes to a project (Stint records no time per task). The added rows carry the new task's id in `first_task_id`.
6. The task is saved done, `doneAt` = end of the range.
7. A range never crosses midnight. Say two ranges instead.
8. If the time can't be saved, the task stays saved.

Found while planning (the redesign cut the Dictate screen):
9. The ramble is on iPhone only (Plan my day and Speak). The time reaches the Mac's day line through Add time's sync.
10. A past row that matches a card already on the board marks that card done and gives it the time, instead of making a new task.
11. Past rows are done, so they never join today's plan.

## 2. What `parse-tasks` returns
The request gains `now`: the device's local date and time, `"YYYY-MM-DD HH:mm"`. Each task gains three optional fields:

| Field | Meaning |
|---|---|
| `past_from` | local `"YYYY-MM-DD HH:mm"`, or null |
| `past_to` | same, or null |
| `past_guessed` | true when the speaker gave no clear range |

Prompt rules: set past fields only for work the speaker says is already done ("I forgot to enter", "I did", "I picked up"). Times are read against `now`: "1:30" in the afternoon means 13:30 today; "yesterday 4 to 5" means yesterday. "At 1:30 for 40 minutes" gives from and from + 40. "Around 2" or "after lunch" gives a 30 minute guess with `past_guessed` true. Never a range in the future of `now`. When past fields are set, `estimate_min` is null.

`clean()` drops all three fields together unless: both parse, `past_to` > `past_from`, both on the same date, that date is `now`'s date or the day before, and the range is at most 12 hours. A request without `now` never gets past fields (older apps unchanged).

Needs a hosted deploy of `parse-tasks`; ask the user before deploying.

## 3. The row
In the ramble, a past row reads like any heard row, with its range after the project. On the check screen it is a row like the others (checkbox, title, project menu, or "already on your board" for a matched card), and under the project it shows:

- the range, "13:30 to 14:10", with "Yesterday" before it when it is yesterday; soft text when guessed;
- what it adds, worked out by Add time's own free-time function against the day's occupied time: "Adds 40m", or "Acme was recorded 13:45 to 14:00. Adds 25m", or a reason instead of an amount: "All of this time is already recorded", "That time is still to come", "Acme is still running on your Mac. Stop it first." (the same strings as Add time).

A range reaching past now counts only up to now. While listening the row is read-only. In Review, the range is an underlined control that opens Day (Today, Yesterday), From and To pickers built from Add time's form parts. Editing a guessed range makes it no longer a guess. Unchecking works as for any row.

## 4. Saving
The save button ("Add N tasks" / "Start the day with N tasks") counts past rows too and saves normal rows as today. Each checked past row with a project:

1. inserts a `voice` task, done, `doneAt` = range end (a matched card is marked done the same way instead);
2. calls Add time's `addTime` for that project over the range, with the occupied time Add time uses, and sets `first_task_id` on each added row to the task's id. Nothing free: no rows, task saved anyway.

With only past rows, Speak closes after saving and Plan my day saves them and stays on the ramble's question unplanned, so the morning question still comes; "Those tasks are already done" is not shown for them.

Before saving, the amounts are worked out again. If any past row's amount changed since shown, the screen shows the new amounts and saves nothing until "Add N tasks" is pressed again (Add time's rule). Sync, trimming after pulls, removing and totals are Add time's, unchanged. Removing the added time later (Add time's Added list) leaves the task done.

The task row is pushed before the session rows that point at it (`session.first_task_id` has a foreign key to `task`). If push order can't guarantee that, the added rows are saved without `first_task_id`.

## 5. Code touched
- `supabase/functions/parse-tasks`: `now` in the request, past fields in `claude.ts` schema and prompt, `clean()` checks.
- `Core/VoiceTasks`: `ParsedTask` and `DraftTask` gain `past: DateInterval?` and `pastGuessed`; `drafts` resolves the wire strings in the device's calendar.
- Parse client (`SyncEngine.parseTasks`): sends `now`.
- `StintData/DayPlanning.save`: past rows become done tasks (or mark the matched card done) and stay out of the plan's ids.
- `Ledger.addTime`: an optional task id for the rows it inserts. `PhoneSync.addTime` passes it. No second add path.
- `iOS/UI/PlanDayView`: range and amount per past row, range editor, recompute before save, past-only saves.

## 6. Errors
Tasks are saved first, then the time. If the time can't be saved, the tasks stay saved and the screen says "Couldn't add the time. Use Add time." A failed task save shows today's message. Offline is not an error. A failed parse keeps the rows already shown, as now.

## 7. Tests
- Deno `clean()`: valid range kept; end before start, across midnight, two days back, over 12 h, malformed, no `now`: past fields dropped, task kept.
- Core: wire strings to dates in the device's calendar, today and yesterday, clock-change day.
- StintData: save makes a done task plus added rows linked to it; partly occupied range; fully occupied (task only); range past now cut at now; two past rows in one save that overlap each other.
- DayPlanning: past rows not in the plan's ids; matched card marked done and given the time.
- PlanDayView logic (iOS tests): past row amount and reason; edited row loses its guess; amount change before save needs a second press; past-only save.
- Existing Shared, iPhone and Mac suites stay green.
- Device: say the gazebo sentence in Speak on the iPhone; the stint shows on both devices' day lines and the task in Done.

## 8. Limits
- Both apps and the deployed `parse-tasks` need this version. An older app ignores the past fields and saves an ordinary task.
- Claude can misread a time. The row shows the range before anything is saved.
- Add time's limits (spec 2026-11-30 §8) apply.
