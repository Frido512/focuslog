# FocusLog — MVP (layer 1: Mac)

Menu-bar timer with check-ins, a todo list, optional Focus mode and a global hotkey.

## Install
Download `FocusLog.zip` from the **latest** release (built automatically by GitHub Actions on every push to `main`),
unzip, move `FocusLog.app` to /Applications. First launch: System Settings → Privacy & Security → "Open Anyway".

Building locally instead: `xcode-select --install` once, then `./build.sh`.

### Updates
Builds from GitHub Actions know their repository and commit. At launch and every 6 hours (Settings → Updates, can be
turned off) FocusLog asks GitHub for the **latest** release; if it's a newer build, the panel shows "Update: …" with
**Install** (also in the right-click menu, not during a session). Install downloads the zip, checks it is a validly
signed FocusLog.app, quits, swaps the app in place and reopens it. Your data is untouched. If the repository is
private, paste a fine-grained GitHub token with read-only access to its contents in Settings → Updates (kept in the
Keychain). Locally built copies don't check for updates.

## Focus mode (optional)
In the Shortcuts app create two shortcuts:
- **FocusLog On**: action "Set Focus" → your focus (e.g. Do Not Disturb) → Turn On
- **FocusLog Off**: action "Set Focus" → Turn Off

Then enable "Focus mode" in the panel. It turns on at start/resume and off at pause/end.

## Use
- Click the menu-bar icon (◯) to open the panel. Set minutes, add tasks, then Start.
- **Quit**: the panel's bottom row (always visible; the rest scrolls if the panel would outgrow the screen),
  right-click the menu-bar icon → Quit FocusLog, or ⌘Q while a FocusLog window is in front.
  Quitting mid-session ends the session first, so it is saved like clicking End.
- The task list scrolls once it is taller than the panel allows.
- **⌃⌥T** from any app opens the panel with the new-task field focused; Enter adds the task and closes the panel.
  (Opened by clicking, the panel stays open so you can add several tasks.)
- **Subtasks**: click "+" next to any task, type, press Enter (Esc cancels). Subtasks can have subtasks.
  Checking a task also checks its subtasks. A finished task (done, with all its subtasks done) moves to
  History → Done, grouped by week; unchecking it there puts it back. Tasks finished during a session stay in the
  list, checked, until the session ends; outside a session they move right away.
- **Plan vs actual**: open tasks at Start are the plan (only tasks without subtasks count, since a parent is a
  container). The panel shows planned done / planned, plus unplanned extras.
- **Picking tasks** (optional: "Pick tasks at start" in the panel or Settings): Start first turns the list into a picker. Click the tasks you want to
  work on, then "Start (N)". Picked tasks are the plan and show red during the session; in the review, done ones
  are green. Picked tasks still open when the session ends show pink from then on, until done (picked again,
  they turn red). Starting with none picked plans with all open tasks, as before.
- **Target** (optional): total working time for the session. "+15 min" extends it. Reaching it opens the panel;
  the session ends only on End.
- **Break timer**: set "Break N min" (0 = no timer). Pause starts a countdown, shown in the panel and menu bar;
  when it runs out the panel opens. Resuming stays manual; until then it counts the overtime (+mm:ss).

### Check-in and session review
The time a check-in or review stays open counts as work unless you untick it; after 10 minutes open it unticks
itself (you were probably away). A session never ends on a pause or a forgotten check-in: if you click End later,
its end time is the last moment of counted work, and a pause at the very end isn't counted as a break.

Both open with two parts:
1. **Saved to history**. Check-in: time worked this interval, tasks checked in it, your note.
   Session review (after End): time span, worked time (and target), breaks, plan vs actual, open planned tasks,
   unplanned tasks done, all check-ins.
2. **Deleted when you continue / click Done**: which apps and websites you used, and for how long (the last
   interval at a check-in, the whole session in the review). The app notes the frontmost app every 5 s, and for
   Safari, Chrome, Arc, Brave and Edge the domain of the active tab. This is kept in memory only, never on disk.
   The first time a browser is in front, macOS asks whether FocusLog may control it: allow it, or websites stay
   empty. Firefox can't be read.

Continue (or Enter in the note) closes the check-in and returns you to the app you were in.
Each window shows how long it has been open. That time counts as work by default and appears in the worked time
right away; untick "Count … as work" to leave it out. Worked time otherwise counts only while the interval timer runs.

### History
"History" opens past sessions (today, this week or all), grouped by week with each week's total worked time and
the period's total. Each session shows its time span, worked and break time, plan vs actual, the plan, and every
check-in with its interval time and checked tasks. Only ended sessions count toward totals.

### Stats
"Stats" (panel or right-click menu) shows worked time like Screen Time: the week's total, the change against the
week before and the daily average, a bar per day (hover for the exact time and sessions), the days as a table, and
the last 8 weeks (click a bar to show that week). Arrows step through earlier weeks. A session counts on the day it
started; a running session counts on today with the time so far.

### Notion (optional)
1. On notion.so/profile/integrations create an internal integration and copy its secret.
2. In Notion, open each page or database → ••• → Connections → add the integration. To let FocusLog check tasks
   in Notion, give the integration the "Update content" capability (otherwise it only reads).
3. In FocusLog: Settings → paste the token (stored in the macOS Keychain) and the links, one per line.

Pages: only to-dos (checkboxes) become tasks; nested to-dos become subtasks. Every other text line (plain text,
bullets, numbered items, toggles, quotes, callouts) becomes a heading for the to-dos it belongs to: a line with
nested content heads that content, a line without heads only the to-dos after it. Nested headings show nested,
as in Notion: "Week 50" once, with "Math" and "Physics" indented below it. Notion headings (# lines) and text starting with "#" are never shown, but the content inside them
is read. Headings are never tasks, appear only while one of their tasks is in the list, and can be turned off in
Settings. To-dos already checked in Notion aren't imported, so finished groups disappear. "Whole page" (default)
reads everything; "First/Last toggle" reads only the first or last top-level toggle. Databases: each row is a task, its
title is the name and its checkbox property marks it done.

The only thing FocusLog writes to Notion: when you check a Notion task here, it checks it there too (the to-do's
box, or the row's checkbox), right away or at the next sync if that fails. It never unchecks, renames, adds or
deletes anything; Settings can turn this off. Unchecking here leaves Notion checked, so the next sync checks it
again: uncheck it in Notion as well. It syncs at launch, at each check-in, after each session and every 30 minutes (or
"Sync"), also during a session: a task checked in Notion then counts as done in that session. Tasks checked in Notion
get checked here; tasks checked here stay checked; open tasks removed from Notion disappear (done ones stay in Done); tasks already done in Notion aren't imported. Tasks you add in FocusLog stay local.

## Data
`~/Library/Application Support/FocusLog/` — kept when you replace the app with a new version.
- `todos.json` — the list
- `events.jsonl` — one line per event: start, pause, resume, checkin_due, checkin (with interval time and checked
  tasks), break_over, target_reached, target_extend, todo_add/done/undone, end (with worked seconds), review (review
  time counted as work). No app or website data.

Settings live in the app's preferences; the Notion and GitHub tokens live in the Keychain.
