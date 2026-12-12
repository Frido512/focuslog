# FocusLog — MVP (layer 1: Mac)

Menu-bar timer with check-ins, a todo list, optional Focus mode and a global hotkey.

## Install
Download `FocusLog.zip` from the **latest** release (built automatically by GitHub Actions on every push to `main`),
unzip, move `FocusLog.app` to /Applications. First launch: System Settings → Privacy & Security → "Open Anyway".

Building locally instead: `xcode-select --install` once, then `./build.sh`.

## Focus mode (optional)
In the Shortcuts app create two shortcuts:
- **FocusLog On**: action "Set Focus" → your focus (e.g. Do Not Disturb) → Turn On
- **FocusLog Off**: action "Set Focus" → Turn Off

Then enable "Focus mode" in the panel. It turns on at start/resume and off at pause/end.

## Use
- Click the menu-bar icon (◯) to open the panel. Set minutes, add tasks, then Start.
- When the timer ends: the panel opens. Type what you did, tick tasks, press Enter.
- **⌃⌥T** from any app opens the panel with the new-task field focused.
- **Subtasks**: click "+" next to any task, type, press Enter (Esc cancels). Subtasks can have subtasks.
  Checking a task also checks its subtasks; "Clear done" removes done tasks with their subtasks.
- Open tasks at Start = the plan (only tasks without subtasks count, since a parent is just a container);
  the panel shows planned done / planned and unplanned extras.
- **Target** (optional): total working time for the session. Counts only while the interval timer runs
  (pause and check-in stop it). "+15 min" extends it. Reaching it opens the panel; the session ends only on End.
- **Activity report**: during each interval the app notes the frontmost app every 5 s, and for Safari, Chrome,
  Arc, Brave and Edge the domain of the active tab. The check-in shows the top 6 of each; the report is deleted
  when you press Enter. It is kept in memory only and never written to disk. The first time a browser is in front,
  macOS asks whether FocusLog may control it: allow it, or websites stay empty. Firefox can't be read.

- **Session review**: after End, the panel shows a summary until you dismiss it or start again: time span,
  worked time (and target), breaks, plan vs actual, planned tasks still open, unplanned tasks done, check-in notes.
- **History**: "History" in the panel opens a window with past sessions (today, this week or all), grouped by
  week with each week's total worked time, plus the period's total at the top. Each session shows its time span,
  worked and break time, plan vs actual, the plan, and every check-in note. Only ended sessions count toward totals.
- **Break timer**: set "Break N min" (0 = no timer). Pause starts a countdown, shown in the panel and menu bar;
  when it runs out the panel opens. Resuming stays manual; until then it counts the overtime (+mm:ss).

## Data
`~/Library/Application Support/FocusLog/`
- `todos.json` — the list
- `events.jsonl` — one line per event: start, pause, resume, checkin_due, checkin, break_over, target_reached, target_extend, todo_add/done/undone, end (with worked seconds; no app or website data)
