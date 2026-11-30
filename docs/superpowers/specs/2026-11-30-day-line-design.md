# Day line: design

Date: 2026-11-30. Replaces Desk mode (2026-11-26 §7.1 and the 2026-11-28 one-tap dictate). Builds on day start and wind-down (2026-11-30).

Canvas: https://claude.ai/artifact/4B9Wyz6X72Bj4kWkR94s1F, option B. A and C were not chosen.

## Removed

Desk mode: its screen, Settings button, home screen widget, `stint://desk` link (and the now unused `stint` URL scheme) and one-tap start. Break, Stop and Dictate remain on the board.

## The line

- Spans the two pings' times. Widens to the hour when work or a completed card falls outside them.
- Focused stretches in project colours, by the same rules as focused totals. Breaks, off-task, idle and sleep are gaps.
- A dot per card completed today. A marker for now.
- Done and total: the plan's cards plus anything else completed today. With no plan, Active plus completed.
- A Mac that has gone quiet stops growing the line at its last checkpoint.

## Where

- **App:** pinned above the cards, with the tracking bar under it (beside it in landscape). Tapping it opens the plan's picture when there is a plan; the "Today's plan" row is gone.
- **Lock screen widget:** rectangular, one colour. Focused time, done count, the line, time left. More than 30 minutes after the last sync it shows "As of HH:mm" instead of time left.
- **Live Activity:** the line under the timer. The current stretch grows by itself. The line is read from the App Group snapshot, because the Mac's pushes do not carry it.

## Data

No server change. Ended sessions' events are fetched for today only. `WidgetSnapshot.day` is optional, as is `LiveSessionState.dayRev`, so older payloads still decode. Background app refresh keeps the lock screen moving while Stint is closed; iOS decides how often.

## Out

Dynamic Island, Mac, server push for widgets.
