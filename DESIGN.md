# Design: Sweep Hand
**Date:** 2026-11-30 · **Status:** built
**Archetype:** Sage ("precise instrument") · **Register:** quiet structure, expressive only at the strip and the running bar
**Grounding:** the numerals of a station clock + the signal yellow of a surveyor's instrument
**DNA:** Swiss / International · **Composition:** Editorial Spread (dealer: stint, 2026-11-30, reroll 5)
**Pins:** light only; native gestures, sheets and menus stay

## Rules
1. **Yellow means tracking.** It appears on the strip while tracking, the running bar on the timeline, and the keyboard selection in the Switcher. Nowhere else inside the app. Share pictures and the icon are the brand moments and may use it as ground.
2. **Nothing is large.** The dial is gone (spec 2026-12-15): everything is 13 to 26 pt; the strip's figure is the biggest thing on a screen.
3. **Lines, no boxes.** No cards, shadows, gradients or rounded corners. A 2 pt ink line opens a group; a 1 pt line separates rows.
4. **Two columns everywhere.** A 92 pt label column (section, group, hour) and a content column. Rows, forms and the add field share it.
5. **One word per thing.** Task. Group (never project: storage keeps that name, the screens don't). Not planned, Done. Stint (one unbroken stretch). Week.
6. **One time format.** Finished: `1h 42m`, `37m`. Running: `37:10`, `1:02:10`. Clock: the system's format.
7. **Groups are named, not coloured.** Name plus icon in ink. A task needs no group; without one it reads "No group".

## Strip states
| State | Ground | Figure |
|---|---|---|
| Tracking | yellow | ink, counts up |
| Not tracking | white, ink line below | ink, today's focused time |
| Break | grey | ink, break length |
| Off task | ink | yellow, off-task time |
| Mac unreachable | grey | last figure, "Last seen 13:02"; Track on iPhone, Stop |

State is always also written in words. The off-task dial survives only in the Mac's nudge.

## Colour (light only)
ink `#1B1A12` · paper `#FFFFFF` · signal `#F5CB00` · grey `#E7E5DA` · line `#D5D2BD` · soft text `#5A5843` (never on signal) · error/destructive `#B3261E`

## Type
Archivo (OFL, bundled). Dial: 62% width, 700. Everything else: 100% width, 400/600/700, tabular figures.
Steps: 13, 15, 17, 21, 26, and the dial. Scales with Dynamic Type; the dial scales to its width only.

## Space and controls
4, 8, 12, 16, 24. Side margin 16. Touch target 44 (Mac 32). Primary control: ink fill. Others: 2 pt ink outline. Corner radius 0, except system sheets.

## If it can be pressed, it shows it
No box needed: an underline or a chevron is enough.

| What it does | How it looks |
|---|---|
| Does something (Add, Remove, Sign out, Choose, Count it, Show, Open Stint) | underlined word, in its own colour |
| Offers a choice (group menu, Yes/No, Turn on/off) | up and down chevrons after the value |
| Opens a screen or pane (Account, group rows) | right chevron |
| Shows or hides rows (Done 3) | down chevron, up when open |
| Block buttons, native pickers, toggles, sheets, context and swipe menus, text fields | as the system or the block draws them |

Exceptions: the Settings window's chosen pane shows in bold, no underline; task rows and timeline bars stay plain.
Speak is the main way in: a wide ink key with a mic under the timeline (and in the Mac's menu bar panel).
A cue never goes where a value already has one. Cues are decoration: VoiceOver reads the control, not them. Chevrons are ink, or
the colour of the text they follow; on the dial the dial's figure colour; never yellow. Disabled stays at 0.4.
Share pictures, widgets and the Live Activity have no cues: nothing there is a button.

## Motion
State changes 120 ms ease-out. Nothing loops except the voice level. Reduce Motion: no transitions.

## Structure
One screen on both devices (spec 2026-12-15 §3): header (day, total, gear), the strip, the day's timeline, Not planned, Speak.
The week's totals by group sit above the day: pull down (Mac: Week in the header opens its own window). Time is changed on the
timeline itself: tap a bar, drag its edges (Mac, like Calendar: drag a bar or block to move it, drag its top or bottom edge to
resize, no selecting first), press (Mac: drag) on empty past time to add a block; the running bar's top edge is Started earlier. Planned blocks are white with a 2 pt
ink outline, breaks grey and labelled; drag them, or a Not planned row by its six-dot grip, onto the day, and back to Not planned;
press on empty future time to plan a new task. Speak opens the conversation: over the lower half on the phone, a right-hand thread
column on the Mac. Settings is one page: Groups, Workday, Reminders (phone), Account; on the Mac its own window.
A planned block's start nudges you ("Invoice December, planned for now": Start), and a running block's end checks in ("Invoice
December's time is up. Write the outline is next, at 10:00.": Done, 15 more, Talk): a notification on the phone, a panel by the
menu bar on the Mac (with Not now), and on the strip, where the three take Stop's place once the time is up.

## Cut from the interface (stored data untouched)
Points, treats and the break penalty; all goals; friends' share links; the dial; the Week, Stints and Wind down screens; Add time's
form; the tab bar; the separate Dictate screen; Next, Later and the Plan my day picking screen; the small Today widget.

## Never
Dark mode, coloured rails, pills or chips, uppercase labels, em dashes or middle-dot joins in copy, a second accent.
