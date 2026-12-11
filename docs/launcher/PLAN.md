# Genesis bar: the text launcher

A text way to use Genesis, for people who'd rather not talk to it: a hotkey opens a small floating bar, you type to
Genesis and get answers inline, and you run quick actions, all from the keyboard. Raycast-like, calm and native.
Mockups: `mockups.html` (and `1-empty.png` … `4-actions.png`).

## Decisions (6 Dec 2026)

- **Hotkey:** ⌥⇧Space, changeable in Settings. It replaces the old type-under-the-dots caption; ⌥Space stays for talking.
- **Clipboard history:** off by default, with a switch in Settings. When on: kept on this Mac only, skips passwords and
  anything marked private, ignores password managers, cleared after 7 days.
- **Calendar:** built inside the bar first (the Mac's own calendars through EventKit); it's also the download's
  Calendar step.

## What's in it

| Area | How |
|---|---|
| Ask Genesis | Tab (or ↵ on “Ask Genesis”) sends what you typed. The answer streams in the bar, tool steps shown as quiet lines, approvals inline, follow-ups in place. Not spoken unless you ask. |
| Apps, files, folders | Apps indexed at launch; files from Spotlight's index. No permission. |
| URLs and quicklinks | A typed address opens; quicklinks you set (“gh …”, “yt …”). |
| Calculator | Maths and unit conversions as you type; ↵ copies. |
| Clipboard history | See above. |
| System controls | Volume, mute, media, dark mode, lock, sleep the display, empty the Trash. Permissions asked on first use. |
| Reminders | List, add, complete (Genesis's reminders). |
| Calendar | Today and upcoming, join links, new events in plain words. |
| Crew, routines, follow-ups | Give a member a task, who's working, stop; run a routine; list or cancel follow-ups. |

Keyboard: ↑↓ move · ↵ run · ⌘1–9 pick · ⌘K actions · ⇥ ask Genesis · esc back, then close.

## Design

System materials; glass on the bar's frame only, never behind text. SF Symbols and real app icons. 680-point bar,
42-point rows, one accent. A footer that says what ↵ does. Motion only for state changes. Permissions asked when first
needed.

## Speed

The panel is made at launch and kept hidden, so it opens in a frame. Local results (apps, files, calculator, clipboard,
system, calendar) never wait for the engine; only Ask Genesis, reminders, crew and routines go through it. What you
pick often moves up (frecency, kept on this Mac).

## Order of work

1. The bar: hotkey, field, results, keyboard, ⌘K panel, Ask Genesis inline (streaming, steps, approvals, follow-ups).
2. Apps, files, URLs and quicklinks, calculator, system controls.
3. Calendar (EventKit).
4. Reminders, routines, crew, follow-ups.
5. Clipboard history (off by default).
6. Frecency, Settings (hotkey, sections, clipboard), the setup checklist, the friends' download.
