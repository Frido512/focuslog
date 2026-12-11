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
- Open tasks at Start = the plan; the panel shows planned done / planned and unplanned extras.

## Data
`~/Library/Application Support/FocusLog/`
- `todos.json` — the list
- `events.jsonl` — one line per event: start, pause, resume, checkin_due, checkin, todo_add/done/undone, end
