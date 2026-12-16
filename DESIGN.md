# Design: Sweep Hand
**Date:** 2026-11-30 · **Status:** built
**Archetype:** Sage ("precise instrument") · **Register:** quiet structure, expressive only at the dial
**Grounding:** the numerals of a station clock + the signal yellow of a surveyor's instrument
**DNA:** Swiss / International · **Composition:** Editorial Spread (dealer: stint, 2026-11-30, reroll 5)
**Pins:** light only; native gestures, sheets and menus stay

## Rules
1. **Yellow means tracking.** It appears on the dial, the running stint on the day line, and the keyboard selection in the Switcher. Nowhere else inside the app. Share pictures and the icon are the brand moments and may use it as ground.
2. **The dial is the only large thing on a screen.** One dial at most. Everything else is 13 to 26 pt.
3. **Lines, no boxes.** No cards, shadows, gradients or rounded corners. A 2 pt ink line opens a group; a 1 pt line separates rows.
4. **Two columns everywhere.** A 92 pt label column (section, group, hour) and a content column. Rows, forms and the add field share it.
5. **One word per thing.** Task. Group (never project: storage keeps that name, the screens don't). Now, Next, Later, Done. Stint (one unbroken stretch). Week.
6. **One time format.** Finished: `1h 42m`, `37m`. Running: `37:10`, `1:02:10`. Clock: the system's format.
7. **Groups are named, not coloured.** Name plus icon in ink. A task needs no group; without one it reads "No group".

## Dial states
| State | Ground | Figure |
|---|---|---|
| Tracking | yellow | ink, counts up |
| Not tracking | white, ink line below | ink, today's focused time |
| Break | grey | ink, break length |
| Off task | ink | yellow, off-task time |
| Mac unreachable | grey | last figure, "Last seen 13:02"; Track on iPhone, Stop |

State is always also written in words. Figures past an hour shrink to fit one line.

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
| Does something (Add, Remove, Sign out, Choose, "since 09:52", Open Stint) | underlined word, in its own colour |
| Offers a choice (group menu, Yes/No, Turn on/off) | up and down chevrons after the value |
| Opens a screen or pane (Settings, Friends, Account, group rows, the day line, Stints, Add time) | right chevron |
| Shows or hides rows (Done 3) | down chevron, up when open |
| Block buttons, native pickers, toggles, sheets, context and swipe menus, text fields | as the system or the block draws them |

Exceptions: the Day and Week switches (and the Mac's sections) show the current one in bold, no underline; task rows stay plain.
Speak is the phone's main way in: an ink key with a mic in the middle of the tab bar, on Day and Week. Typing is the field above it.
A cue never goes where a value already has one. Cues are decoration: VoiceOver reads the control, not them. Chevrons are ink, or
the colour of the text they follow; on the dial the dial's figure colour; never yellow. Disabled stays at 0.4.
Share pictures, widgets and the Live Activity have no cues: nothing there is a button.

## Motion
State changes 120 ms ease-out. Nothing loops except the voice level. Reduce Motion: no transitions.

## Structure
Day and Week on both devices; Settings holds Groups, Friends and Account (Friends: Mac). Day ends with Stints and Add time; the dial's start time opens Started earlier.
Stints picks its day with "Day", as Add time does, and leaves with "Close": a choice saves at once, so there is nothing to cancel.

## Cut from the interface (stored data untouched)
Points, treats and the break penalty; daily hour goals; task-count goals; the separate Dictate screen; the small Today widget.

## Never
Dark mode, coloured rails, pills or chips, uppercase labels, em dashes or middle-dot joins in copy, a second accent.
