# Track from the phone, without the Mac
**Date:** 2026-11-30 · **Status:** approved and built

> "I want to be able to track my work when I work in a nearby cafe. It seems the app is currently tethered to my mac in a way that makes this impossible."

Only an iPhone goes to the cafe.

## 1. The tether (as built before this)
- The phone never writes a session. Start, switch, break, resume and stop are `session_command` rows, and only a Mac that is awake, online and signed in can act on one, within 10 s. Otherwise the phone says "Mac not reachable" and nothing is recorded. Offline, the command can't even be sent.
- A Mac left awake at home is no better. It accepts the command, then finds no input for 5 minutes and pauses (backdated), or judges the app on its own screen as off task. The cafe time counts as zero.
- If the Mac already tracks something when it sleeps, the phone shows "Your Mac isn't responding" with no buttons.
- `offMac` projects skip the idle and off-task checks but still need the Mac to act on every command.
- Pull on the Mac ignores sessions it did not create, so phone time could not reach the Mac even if it existed.

## 2. Decisions (user, 2026-11-30)
1. A phone start is recorded by the phone at once. If the Mac is in use, the Mac takes it over from the same second, with its checks. "In use" = hardware input in the last 5 min, screen unlocked.
2. Coming back to the Mac with the phone recording: the Mac asks, Continue on this Mac or Keep on iPhone.
3. Forgotten timer: a reminder after 2 unbroken hours (Still working, Stop), and the stint ends at midnight. No time is taken off automatically.

## 3. Ownership
Each session row has one owner, named by the existing `session.device` column (`mac` or `ios`). **Only the owner changes when its row starts, its events and its length.** Devices affect each other's rows by starting something newer:

**The newest start wins. Each minute counts once.**

- A running stint ends at the moment a newer one started on the other device.
- Two finished stints that overlap (both devices offline): the overlap goes to the one that started later, and the owner of the other cuts it out, keeping what lies before and after. Same start: the Mac's wins.
- Stopping or breaking a stint the other device owns and can't be asked about: write a zero-length stint (Stop; one from the Mac also ends a phone stint that the phone only ended later), or take the stint over and break. It syncs like any other row, so it works with no signal.
- If the Mac was really used for 5 minutes or more after a finished phone stint (its network was down), that later time is kept and the Mac keeps tracking. Not for `offMac` projects, where use can't be seen.
- A midnight split is not a new start.

The other device may close a superseded or past-midnight row on the server so totals don't wait for the phone to wake, but does not raise `updated_at`, so anything the owner says later still wins.

## 4. Phone
- Own stints are `SessionRecord`s in the phone's SwiftData store, saved before the screen changes. Elapsed time comes from the saved start, so termination and restart cost nothing.
- Action routing: own stint running → local. Mac stint running, fresh and not paused → command, as now; a Mac that nobody is at (same test as §2.1) rejects a switch or resume; if it is rejected or times out, the action happens locally, dated to the tap. Anything else → local.
- The last server feed (sessions and events of this week) is kept on disk, so the dial, day line, week, goals and widgets are right offline and after relaunch.
- Push, pull, then settle (§3), then publish to widgets and the Live Activity.
- Midnight: an own stint ends there, whenever the app next gets to run. All reading code treats it as ended already.
- Sign-out ends the running stint and counts unsynced stints in the warning.
- A phone row open on the server but missing locally (reinstall) is adopted by the phone.

## 5. Mac
- Pulls `ios` sessions with their events into its own store, so day line, week totals and break use include them.
- Shows a running phone stint on the dial, the menu bar and the task list. Buttons: Continue here, Stop. Switching or clicking a task takes over too.
- Never pushes a live-activity update or end over a running phone stint. A takeover updates the existing Live Activity instead of starting a second.
- Off-task and idle checks don't apply to phone stints.

## 6. Server
One migration, for goals only: when phone time arrives after a week was closed (no signal across Sunday night), `close_periods` raises the stored result if the total grew within its existing 14-day window. Sessions need no schema change. Everything else works without the migration.

## 7. Screens (DESIGN.md)
- Phone, own stint: yellow dial as now. Nothing new to learn.
- Phone, Mac unreachable or paused: the grey dial gains Track on iPhone and Stop.
- Mac, phone stint: yellow dial, note "Recording on your iPhone", Continue here and Stop.
- Mac panel: "Your iPhone is recording Northwind", Continue on this Mac, Keep on iPhone.

## 8. Limits
- Without a network the two devices can't know about each other; §3 settles it when they meet.
- iOS ends a Live Activity after 8 hours. The time is still recorded.
- Events order by each device's clock.
- Both apps need this version. An older Mac app ignores phone time until updated.
