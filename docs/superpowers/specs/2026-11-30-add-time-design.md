# Add time after the fact
**Date:** 2026-11-30 · **Status:** approved, not built · **Builds on:** track from phone (must land first)

> "I want to add posthumous time for some tasks in cases where I forgot to hit 'start'."

## 1. Decisions
Chosen by the user:
1. Two ways in: **Started earlier** (while tracking) and **Add time** (any time).
2. Started earlier has a time picker only, no shortcut buttons.

Proposed in the draft, approved with it:
3. Time goes to a project. Stint records no time per task, and this doesn't change that.
4. Added time only fills gaps. It never takes recorded time.
5. Added time counts as focused in full. No off-task or idle checks apply.
6. Today and the 6 days before it, one day at a time, never in the future.
7. Added time can be removed later. To change it, remove it and add it again.

## 2. Screens
Same on Mac and iPhone. DESIGN.md applies: 92 pt label column, lines, native pickers.

**Started earlier.** The dial's "since 09:52" becomes a button while a stint is being tracked and not on break, whichever device records it. It opens:

| | |
|---|---|
| Started | time picker, 09:52 |
| Earliest | 08:40, when Acme ended |
| Adds | 42m |

Buttons: Add 42m, Cancel. The picker's range is the earliest time to the stint's start. Nothing to add while it still shows the original start. If the gap is under a minute, the sheet says "Nothing to add: Acme ended at 09:52."; with no stint before it that day, "Nothing to add: the day began at 00:00."

**Add time.** A row at the end of the Day list, on both devices.

| | |
|---|---|
| Project | menu, starts on the tracked project, else the first |
| Day | Today, Yesterday, then dates back to 6 days ago |
| From, To | time pickers, prefilled with the latest gap on that day between two stints, or between the last stint and now. To's 00:00 is the midnight that ends the day |
| Adds | 1h 15m |

If the range touches recorded time, the figure is what is left and a line says so: "Acme was recorded 11:30 to 11:45. Adds 1h 00m." Add is replaced by a reason when nothing would be added: "To must be after From", "That time is still to come", "All of this time is already recorded.", and, where the only free time left is in gaps under a minute, "No free time here lasts a minute." On iPhone, if the range reaches past the moment a Mac that is not responding was last seen running a stint, nothing is added, even where earlier parts are free: "Acme is still running on your Mac. Stop it first."
With no stint that day, From and To start empty.

Below the form, under the heading Added: that day's added time, each row with its project, times and Remove. No confirmation.

**Elsewhere.** Added time is ink on the day line like any finished stint, and counts in the day, week, goals, widgets and friends' page. When it ends exactly where the running stint of the same project starts, the dial, the Live Activity and "since" count it as one stint.

## 3. How it is stored
A finished `session` row with **`device = "added"`**, no events, `end_kind = "stopped"`. No migration: `session.device` is free text.

This takes it out of the two-device merge. Merge, takeover and midnight code all select `mac` or `ios` rows, so an added row can't end a running stint, read as a Stop marker, read as a midnight close, or win as the newest start. Moving a running stint's own start would do several of those, which is why Started earlier writes a separate row.

- **Owner:** none. Both devices push and pull added rows, last `updated_at` wins.
- **Removed:** `ended_at = started_at`. Remote deletes aren't pulled, so it syncs as an update, like a deleted task. Zero-length added rows are hidden everywhere.
- **Points:** none written.

## 4. Merge rules
One pure function in Core: free time = the asked range minus what is occupied, as a list of pieces.

Occupied: every `mac` and `ios` stint from start to end, breaks and idle included, and every other added row. A running stint occupies from its start to now. If its Mac is not responding, that still holds when adding (changed 2026-12-01): nothing can be added after its start until it is stopped, because when the Mac wakes its stint covers the sleep too. Trimming counts it only to when it was last seen, since trimmed time can't come back.

1. **On entry,** one row per piece. Pieces under 1 minute are dropped.
2. **After every pull,** after the device merge, added rows are run through the same function again. The other device may have recorded something that hadn't synced at entry. The first piece stays in the row, later ones get ids derived from the row and the piece's start, so both devices produce the same rows. Nothing left means zero-length.
3. **Two added rows overlap** (added on both devices before syncing): the one created first keeps the time, then the lower id.

Trimming only ever removes time, and the result is the same on both devices.

## 5. Code touched
- `Core`: free-time function, gap prefill.
- `Ledger`: add, remove, trim; the day's occupied time.
- `SyncEngine`: push added rows from either device. Pull inserts and updates them on both, only when newer. Today the phone never inserts pulled sessions and the Mac inserts only `ios` ones.
- `PhoneSync.refresh`: read session totals **before** the pull, but still after `finishPending` and `push`. The totals don't carry `device`, so the phone tells added rows apart by having them in its store. In the current order, a row added between the two reads would look like a Mac stint and could cut a phone one.
- `PhoneSync`: leave added ids out of `feed.others` wherever it is used, cached feed included, and out of the feed rows in `rebuild`, where an added row in both places would count twice. Add the store's added rows to the snapshot, day line and unsynced count.
- `AppState`: trim in `settle`; running figures include an adjoining added row. Mac totals already read every row.
- UI: "since" button and its sheet, Add time sheet, Day list row, on both.

## 6. Errors
A failed save keeps the sheet open with "Couldn't save. Try again." Offline is not an error: the row is saved locally and syncs later. A range that stopped being free while the sheet was open is recomputed when Add is pressed; if the amount changed, the sheet shows the new amount and doesn't save until Add is pressed again.

## 7. Tests
- Core: gap whole, partly and fully occupied; two pieces; pieces under a minute; running and stale stints; day edges and the two clock-change days.
- Ledger: remove, trim to pieces, trim to nothing, same result from both devices, added against added.
- Settle: an added row inside, before and after a running stint on the other device changes nothing about that stint. Same for zero-length rows and rows ending at midnight.
- Sync integration: added on one device, seen on the other; removed on the other; phone with totals and pull interleaved.
- `close_periods`: added time raises an open week, and a closed one with migration 13.

## 8. Limits
- Both apps need this version. An older phone app would treat an added row as a Mac stint.
- Paused or idle time inside a recorded stint can't be added back: it counts as recorded.
- Recorded time on the wrong project can't be moved. That is a separate change.
- A closed week's goal rises only with migration 13. Removing added time never lowers a closed result.
- iOS shows the Live Activity's new figure when the app next updates it.
- A Mac doesn't know stints another Mac recorded, so it can offer that time as free. An iPhone on the account trims it at its next sync; without one it counts twice.
- Time added on an offline Mac over an iPhone stint counts twice until the two sync. After more than 8 days apart it stays.
