# Day start and wind-down: design

Date: 2026-11-30. Builds on Live Dictate (2026-11-26) and the task board (2026-11-27). Everything not named here stays as those specs say.

Canvas: https://claude.ai/artifact/3hmhz7t5pBrc8j1Q1EsB2K. The "Share as text" artboard was not chosen.

## 1. Purpose

In the morning you ramble about what you want to get done, and Stint turns it into today's plan. At the end of the day it pings you to wrap up. Both ends produce a picture you can send to a friend.

## 2. Decisions

| Topic | Decision |
|---|---|
| Platform | iPhone only. No Mac app changes. |
| Pings | Monday to Friday, local time: 9:00 to plan, 16:45 to wind down. Local notifications, no server. |
| Ping actions | Morning: "Plan my day" and "In 30 minutes". Wind-down: "Wind down" and "In 30 minutes". Tapping the notification body does the same as the first action. |
| Ping wording | Fixed. No task or client names on the lock screen. |
| Already planned or finished | The ping still fires. Opening it shows the existing plan or run-down and creates nothing. |
| Planning | Full-screen ramble, then a check screen, then the goals picture. |
| Sharing | A picture through the iOS share sheet, so you pick the friend each time. Nothing is sent automatically. Each picture has a "Project names" switch, on by default, remembered separately for each. |
| Time | Focused time per project. Stint does not track time per task. |
| Unfinished tasks | Tomorrow (default), It's done, or Drop. |

## 3. The day's plan

`DayPlan`, stored as JSON in `UserDefaults` on the phone: `day` (local `yyyy-MM-dd`), `taskIDs` (in plan order), `skipped`, `finished`. A stored plan for another day counts as no plan.

It is not synced. It only decides which cards were planned and which screens have been dealt with; the tasks themselves sync as usual. Sign-out and the account-switch wipe clear it. Reinstalling the app loses today's plan but no tasks.

`DayPlan` and the run-down logic are pure code in the shared package, so `swift test` covers them.

## 4. Morning

**Board card.** While there is no plan for today, the top of the board shows "What do you want to get done today?" with "Plan my day" and "Skip". It shows every day, including weekends. Skip sets `skipped` and hides it until tomorrow. Once there is a plan, a "Today's plan" row takes its place and reopens the goals picture.

**Ramble.** Reuses `DictateModel`, `SpeechCapture` and the existing pause-to-sort behaviour, in a planning layout with the full transcript. The mic starts when the screen opens from the ping or from "Plan my day". Typing remains available. Microphone refusal, no network, an over-long transcript and failed sorting keep Dictate's current messages and fallbacks.

**Matching existing cards.** `parse-tasks` accepts an optional `board` (`id`, `title` and `project_id` of up to 200 Active and Pending cards) and returns `task_id` on each task: a board card's id only when the speaker clearly means that card, else null. The server drops ids it was not sent and any repeat of an id already returned. A request without `board` behaves exactly as today, so the shipped apps, Desk and normal Dictate are unaffected.

**Check the plan.**
- A matched row shows the board card's own title and project with "already on your board". Saving does not rename, move or duplicate it.
- A new row can be retitled, unticked, or given a project (including a new one), as in Dictate. Estimates are not shown.
- "Left over, not mentioned" lists the Active and Pending cards that are not in the plan, each with Add.
- "Say more" goes back to the mic and keeps the transcript.
- "Start the day with N tasks" needs at least one ticked row, and a title and project on every ticked row.

**Saving.** New tasks are created as Pending with `source = "voice"`. Pending cards in the plan move to the top of Pending in plan order; Active cards stay where they are. Nothing starts tracking. The plan is then stored, a sync is requested, and the goals picture opens.

**Goals picture.** The date, "Today I'm doing N things" and the planned tasks, with project names unless switched off. Buttons: "Share picture" and "Not today".

## 5. Evening

**Wind down.** Opens from the ping or from a "Wind down" button in the Progress sheet. It asks for a refresh first. If that fails it shows what it has, with "Focused time as of HH:mm".

- **Done:** every card completed today, in completion order. When there is a plan, cards outside it say "Not planned".
- **Not finished:** planned cards that are neither done nor deleted. With no plan, Active cards. Nothing here changes a task until "Finish".
- **Tomorrow** moves the card back to Pending, where it appears under "Left over" next morning. **It's done** completes it now and adds it to the picture. **Drop** soft-deletes it.
- "Finish and share" applies the choices and opens the run-down picture. "Finish without sharing" applies them and closes. "Not yet" closes and changes nothing.

Finishing sets `finished`. Reopening that day goes straight to the run-down picture, rebuilt from current data. Winding down does not stop tracking on the Mac.

**Run-down picture.** The date, total focused time, number of tasks done, a bar split by project, then each project's time and completed tasks, largest time first. A project appears if it has at least one minute or one completed task. With names off, the project headings and per-project times go and only the total, the bar and a plain task list remain. Unfinished and dropped tasks never appear. Under a minute in total: the time and bar are left out and the task count leads.

Focused time comes from the existing `WidgetSnapshot` lines, read through `asOf(now)` so yesterday's numbers never show.

## 6. Pictures

A SwiftUI view rendered with `ImageRenderer` at 3x and shared with `ShareLink` as a PNG. It is 390 pt wide, grows with its content, and uses one fixed dark look whatever the phone's appearance. At most 12 tasks, then "and N more". Colours come from each project, lightened where needed to reach 4.5:1 on the dark ground. If rendering fails, the screen says so and the share button is disabled.

## 7. Notifications

- Ten repeating `UNCalendarNotificationTrigger`s, one per weekday per ping, with stable identifiers. They are rescheduled on each launch while signed in and removed on sign-out.
- Permission is asked for the first time a signed-in user reaches the board, after a short explanation with "Turn on" and "Not now". "Not now" is remembered.
- Settings gets a "Daily pings" section: a switch and the two times (defaults 9:00 and 16:45). If iOS has notifications blocked, it says so and links to iOS Settings.
- "In 30 minutes" schedules one extra notification. Sign-out and switching pings off remove it.
- Actions that open a screen use the foreground option. A tap while signed out leads to sign-in, and opens its screen after that. A tap after the ping's own day opens the board.
- If Desk or another sheet is open, it closes before the planning or wind-down screen opens. A half-finished ramble, Dictate or new project is never replaced: the ping's screen opens once that is closed.

## 8. Files

- Shared: `Core/DayPlan.swift` (plan, picture colours), `StintData/DayPlanning.swift` (matching, saving, wind-down, run-down), `ParsedTask` and `DraftTask` gain `taskID`, `SyncEngine.parseTasks` gains an optional board.
- Server: `parse-tasks` (`parse.ts`, `claude.ts`). No database migration.
- iOS: `Pings.swift`, `UI/PlanDayView.swift`, `UI/WindDownView.swift`, `UI/DayPictures.swift`, plus small changes to `StintPhoneApp`, `RootView`, `BoardView`, `Sheets` and `PhoneSync`.

`BoardView.swift` holds the uncommitted scroll fix. The board must not regain a screen-wide timer: the planning card refreshes through that fix's day-changed notification.

## 9. Out

Mac screens, a web link for friends, automatic sending, share history, streaks, weekend pings, per-task time, syncing the plan between devices, skipping a ping when the day is already planned or finished.

## 10. Testing

- `swift test`: a plan for another day is ignored; leftovers; matched rows are not duplicated; plan order; every wind-down choice; "Not planned"; no-plan evenings; names on and off; the 12-task cap; zero focused time.
- `deno test`: `task_id` kept only when it was sent, repeats dropped, requests without `board` unchanged.
- `xcodebuild test` for StintPhone: trigger weekdays, times and identifiers; rescheduling leaves no duplicates; action routing; stale taps; sign-out clears pings and the plan. StintMac must still build and pass.
- Simulator by hand: both pings and snooze, ramble to goals picture, wind-down to run-down picture, the share sheet, light and dark, large text.
- On the iPhone 11, by the user: real mic ramble and a real 9:00 and 16:45 ping.

## 11. Ship

Deploy `parse-tasks` to the hosted project before installing the new iPhone build. An old server ignores `board` and returns no `task_id`, so the app must treat a missing value as null. Deploying and installing each need the user's go-ahead.
