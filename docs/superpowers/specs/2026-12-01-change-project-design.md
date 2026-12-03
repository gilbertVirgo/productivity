# Change the project of recorded time
**Date:** 2026-12-01 · **Status:** approved, not built · **Builds on:** add time after the fact (must land first)

> "I want to be able to posthumously change the project assigned to a task. So for example, I might want to change stint to freelance or personal."

## 1. Decisions
Chosen by the user:
1. **A:** a list of stints, each with a project menu.
2. **B:** move part of a stint to another project.
3. Either device can move any stint, whichever recorded it.

Proposed in the draft, approved with it:

4. Finished time only. A running stint is changed by switching, as today.
5. Today and the 6 days before it, the same reach as Add time.
6. Moving changes whose time it was, never how much or when.
7. A move can be undone by moving it back.
8. Focus points don't change. A goal already earned on the old project stays earned, because a closed result is never lowered. The new project's goal can rise.
9. The task's own project doesn't change. It already has Change project in its menu.

## 2. Screens
Same on Mac and iPhone, following DESIGN.md.

**Stints.** Opened by a Stints row in the Day list, beside Add time, on both devices. One row per finished stint and added time: start, project, length. The day can be changed.

| | | |
|---|---|---|
| 08:40 | Stint ⌃⌄ | 1h 12m |
| 09:52 | Freelance ⌃⌄ | 48m |

The menu lists the projects, then Move part. Choosing a project moves the stint straight away, without a confirmation. A stint already split shows one row per part.

**Move part.**

| | |
|---|---|
| Stint | 08:40 to 09:52 |
| From, To | time pickers, limited to the stint |
| Project | menu |
| Moves | 42m |

Buttons: Move 42m, Cancel. Moves shows focused time: pauses and breaks inside the range aren't counted. Move is replaced by a reason when nothing would move: "To must be after From", "No focused time in this range."

## 3. How it is stored
**Recorded stints are never changed.** A move is a row of its own, laid over them when time is counted.

New table `time_move`: `id, user_id, from_project, to_project, started_at, ended_at, created_at, updated_at`, plus `server_updated_at` like the other editable tables.

A move means: time in this range that was *recorded* for `from_project` counts for `to_project`.

Two other ways were rejected:
- **Editing the stint's row.** Only the recording device may write it. With two writers, one device's edit could overwrite the other's trim.
- **Splitting the stint's row.** The merge gives overlapping time to the stint that started later. The second half of a split would look like a newer stint, and could take time from an iPhone stint that hadn't synced yet.

## 4. Rules
1. Where moves overlap, the newest `created_at` wins, then the lower id. Compared in whole milliseconds on every device and on the server.
2. `from_project` is always the recorded project, not the one shown. Moving Stint to Freelance to Personal stores two moves, both from Stint.
3. Moving back is a move to the recorded project.
4. If the merge later trims a stint, the move covers what is left. If it gives the time to a stint on another project, the move no longer applies to it.
5. A device moves what it shows. Each row shown is one stint's part, so one change makes one move.
6. A move is never edited, only followed by another one, so two devices can't conflict over one row.
7. A break, pause or off-task stretch moves with the time around it but is never focused time.

## 5. Where it applies
One pure function in Core: recorded stints plus moves gives parts, each with a project, range and totals. On the server a new view, `credited_totals`, does the same for goals, the share page and friends (section 7).

Everything that shows a project's time uses the parts: day line, Day totals, Week, menu bar, Switcher, widgets, goals and the share picture.

These keep using the recorded stints, and must not see moves: the two-device merge, takeover, midnight splits, occupied time for Add time, and focus points.

The dial's lead into a running stint, which the Live Activity shows too, counts only added time credited to the running project: added time moved away no longer leads into it, and added time moved onto it does.

Rounding: each part is measured in whole seconds from the stint's own floored start, so the parts of a stint always add up to the stint.

## 6. Sync
Both devices push and pull `time_move` like other editable rows. Offline, a move applies locally and syncs later. A move pulled before its stint does nothing until the stint arrives. A failed save shows "Couldn't save. Try again." and changes nothing.

## 7. Migration
One migration: the table, its row security and realtime, the new view, and the functions that close goals and build the share page reading it. Applying it to hosted Supabase needs the user's yes, separately from the build. It goes first: an app that pushes moves to a server without the table would fail to sync.

The view is read by older apps as well, so its existing columns and one-row-per-stint shape must still work for them. The iPhone uses its rows to tell Mac stints apart and to merge with them. The parts therefore get a new view (`credited_totals`) for goals, share page and friends, and `session_totals` stays as it is.

## 8. Tests
- Core: whole, start, middle and end of a stint; breaks inside, across and outside; chained moves; back to the original; overlapping moves from both devices; fractional edges; parts add up to the stint.
- Merge: for random stints and moves, the merge gives the same result with and without moves.
- Both devices: random moves made offline in any sync order end with the same parts.
- Server: the new view equals Core's parts for the same random cases.
- Goals: the new project's closed goal can rise, and the old one's never falls.
- Add time: moved time still counts as recorded.

## 9. Limits
- Older apps show the original project until updated.
- A stint's old project keeps goal points already earned from it.
- Moving one stint doesn't teach Stint to pick the right project next time.
- The iPhone shows a Mac stint that a move split on its recorded project until it has read that stint's details.
- A late stint of the moved project that lands inside a moved range is moved too.
- A goal can fail to rise after a move: for days before its project existed, for archived projects, or by under 0.005 h (an existing limit that moves make likelier).
- Moving the same hour between projects can pay goal points more than once.
- A part's seconds can differ by 1 s from the stint's stored total, about one edge in 2,000; the server agrees. The Mac splits its own stints from exact starts, so its parts can also differ by 1 s from the iPhone's and the server's.
- A reinstalled Mac lists only the stints it has pulled.
- A closed day keeps its result when a move syncs after the day closed.
