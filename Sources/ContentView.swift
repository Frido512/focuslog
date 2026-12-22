import SwiftUI

struct ContentView: View {
    @ObservedObject var s: Store
    @ObservedObject var notion: NotionSync
    @ObservedObject var updater: Updater
    enum Field { case note, add, sub }
    @FocusState private var field: Field?
    // Measured heights. They start at the maximum: a scroll area of height 0 never lays out its content,
    // so it would never be measured and would stay empty. Measuring then shrinks each area to fit.
    @State private var listHeight: CGFloat = 300               // task list
    @State private var contentHeight: CGFloat = .greatestFiniteMagnitude   // everything above the bottom row

    /// Tallest the scrolling part may get: the screen minus title bar, bottom row and a margin.
    private var maxContentHeight: CGFloat { (NSScreen.main?.visibleFrame.height ?? 800) - 110 }

    var body: some View {
        VStack(spacing: 0) {
            // Everything but the bottom row scrolls once the panel would outgrow the screen,
            // so the bottom row (with Quit) always stays reachable
            ScrollView {
                content
                    .padding()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(height: min(contentHeight, maxContentHeight))
            Divider()
            if updater.available != nil { updateRow.padding(.horizontal).padding(.top, 8) }
            footer
                .padding(.horizontal)
                .padding(.vertical, 8)
        }
        .frame(width: 340)
        // Hotkey → focus the add field; check-in → focus the note field
        .onReceive(s.$focusRequest.dropFirst()) { _ in field = .add }
        .onReceive(s.$phase) { if $0 == .checkIn { field = .note } }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Interval timer + length (locked while a session runs)
            HStack {
                Text(s.clock).font(.system(size: 30, weight: .medium, design: .monospaced))
                Spacer()
                Stepper("\(s.minutes) min", value: $s.minutes, in: 1...180).disabled(s.phase != .idle)
            }

            // Target working time: set before start, shown + extendable during the session
            if s.phase == .idle {
                HStack {
                    Toggle("Target", isOn: $s.targetOn)
                    Spacer()
                    Stepper("\(fmtHM(Double(s.targetMinutes * 60))) h", value: $s.targetMinutes, in: 15...720, step: 15)
                        .disabled(!s.targetOn)
                }
                // Same setting as in Settings → Session: ask which tasks to work on when starting
                if !s.choosing { Toggle("Pick tasks at start", isOn: $s.pickAtStart) }
            } else {
                HStack {
                    Text(s.target > 0
                         ? "Worked \(fmtHM(s.shownWorked)) / \(fmtHM(s.target))" + (s.targetReached ? " · target reached" : "")
                         : "Worked \(fmtHM(s.shownWorked))")
                    Spacer()
                    if s.target > 0 { Button("+15 min") { s.extendTarget() } }
                }
                .font(.callout)
            }

            // Controls change with the session phase
            HStack {
                switch s.phase {
                case .idle where s.choosing:
                    Button("Start (\(s.chosen.count))") { s.start() }.keyboardShortcut(.defaultAction)
                    Button("Cancel") { s.cancelPick() }
                case .idle:    Button("Start") { s.beginStart() }
                case .running: Button("Pause") { s.pause() };  Button("End") { s.end() }
                case .paused:  Button("Resume") { s.resume() }; Button("End") { s.end() }
                case .checkIn: Button("Continue") { s.submitCheckIn() }; Button("End") { s.end() }
                }
                Spacer()
                if !s.choosing { Toggle("Focus mode", isOn: $s.useFocus) }   // keeps the pick row narrow
            }

            // Review of the session that just ended
            if s.phase == .idle, let r = s.review {
                Divider()
                ReviewView(s: s, r: r)
            }

            // Break timer: shown while paused; its length is set before pausing (applies to the next pause)
            if s.phase == .paused {
                Text(s.breakLength == 0 ? "Break \(s.breakClock)"
                     : s.breakOver ? "Break over \(s.breakClock)" : "Break \(s.breakClock) left")
                    .font(.callout)
                    .foregroundStyle(s.breakOver ? Color.orange : Color.secondary)
            } else if s.phase != .checkIn {
                Stepper(s.breakMinutes == 0 ? "Break: no timer" : "Break \(s.breakMinutes) min",
                        value: $s.breakMinutes, in: 0...60)
                    .font(.callout)
            }

            // Check-in: part 1 is saved to history, part 2 (apps, websites) is deleted when you continue
            if s.phase == .checkIn {
                HStack {
                    Text("What did you do in the last \(s.minutes) min?").font(.headline)
                    Spacer()
                    Text(fmtMS(s.answerElapsed)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        .help("Time since this check-in opened")
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Worked this interval: \(fmtMin(s.intervalWorked))")
                        ForEach(Array(s.doneThisInterval.enumerated()), id: \.offset) { Text("✓ " + $0.element) }
                        TextField("Short note — Enter to continue", text: $s.note)
                            .focused($field, equals: .note)
                            .onSubmit { s.submitCheckIn() }
                        Toggle("Count answering time as work", isOn: $s.countAnswer)
                        .help("Turns itself off after 10 min open: you were probably away")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: { Text("Saved to history") }
                if !s.recentApps.isEmpty || !s.recentSites.isEmpty {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 6) {
                            if !s.recentApps.isEmpty { UsageList(title: "Apps", items: s.recentApps) }
                            if !s.recentSites.isEmpty { UsageList(title: "Websites", items: s.recentSites) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } label: { Text("Deleted when you continue") }
                }
            }

            Divider()

            // Plan vs actual for the running session
            if s.phase != .idle {
                Text("Plan: \(s.plannedDone)/\(s.planned.count) done" + (s.unplannedDone > 0 ? " · +\(s.unplannedDone) unplanned" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }

            if s.choosing {
                Text("Click the tasks you want to work on (none = plan with all open tasks).")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Task list: headings + task tree, scrolls once taller than 300 pt
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(s.listEntries) { entry in
                        switch entry {
                        case .heading(let title, let level, _):
                            Text(title)
                                .font(level == 0 ? .callout.weight(.semibold) : .caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, level == 0 ? 6 : 2)
                                .padding(.leading, CGFloat(level) * 14)
                        case .task(let r, let indent):
                            taskRow(r, indent: indent)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .frame(height: min(listHeight, 300))

            TextField("New task — Enter to add (⌃⌥T from anywhere)", text: $s.newTodo)
                .focused($field, equals: .add)
                .onSubmit { s.addTodo() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Shown when a newer build is out; installing quits and reopens FocusLog, so it waits for the session to end.
    private var updateRow: some View {
        HStack {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
            Text("Update: \(updater.summary)").lineLimit(1).truncationMode(.tail)
            Spacer()
            Button(updater.busy ? "Installing…" : "Install") { Task { await updater.install() } }
                .disabled(updater.busy || s.phase != .idle)
                .help(s.phase == .idle ? "Downloads the new build, quits and reopens FocusLog" : "Available after the session")
        }
        .font(.caption)
    }

    /// Bottom row, outside the scroll area so it is always visible.
    private var footer: some View {
        HStack {
            Button("History") { s.onShowHistory?() }
            Button("Stats") { s.onShowStats?() }
            Button("Settings") { s.onShowSettings?() }
            if notion.configured {
                Button(notion.busy ? "Syncing…" : "Sync") { Task { await notion.sync(s) } }
                    .disabled(notion.busy)
                    .help(notion.status)
            }
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
        }
        .font(.caption)
    }

    /// One task: checkbox, title, "+" for a subtask, and the inline subtask field when adding.
    /// Picked for the running session and open → red; picked earlier but left open → pink (red wins).
    private func color(of t: Todo) -> Color {
        if t.done { return .primary }
        if s.chosen.contains(t.id) { return .red }
        return t.missedAt != nil ? .missed : .primary
    }

    @ViewBuilder private func taskRow(_ r: TodoRow, indent: Int) -> some View {
        HStack {
            if s.choosing {
                // Pick mode: clicking picks or unpicks; done tasks and parents can't be picked
                let picked = s.chosen.contains(r.todo.id)
                Button { s.togglePick(r.todo.id) } label: {
                    Label(r.todo.title, systemImage: picked ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(picked ? Color.red : !s.canPick(r.todo.id) ? Color.secondary
                                         : r.todo.missedAt != nil ? Color.missed : Color.primary)
                }
                .buttonStyle(.plain)
                .disabled(!s.canPick(r.todo.id))
            } else {
                Button { s.toggle(r.todo.id) } label: {
                    Label(r.todo.title, systemImage: r.todo.done ? "checkmark.square.fill" : "square")
                        .strikethrough(r.todo.done)
                        .foregroundStyle(color(of: r.todo))
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Button { s.newSubtask = ""; s.addingUnder = r.todo.id } label: { Image(systemName: "plus") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Add subtask")
        }
        .padding(.leading, CGFloat(indent) * 14 + CGFloat(r.depth) * 18)   // under its headings, then subtask depth

        if s.addingUnder == r.todo.id {
            TextField("Subtask — Enter to add, Esc to cancel", text: $s.newSubtask)
                .focused($field, equals: .sub)
                .onSubmit { s.addSubtask() }
                .onExitCommand { s.cancelSubtask() }
                .onAppear { DispatchQueue.main.async { field = .sub } }
                .padding(.leading, CGFloat(indent) * 14 + CGFloat(r.depth + 1) * 18)
        }
    }
}

/// Compact "name ……… 8m" list for the check-in report.
struct UsageList: View {
    let title: String
    let items: [Usage]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ForEach(items) { u in
                HStack { Text(u.name); Spacer(); Text(fmtMin(u.secs)).foregroundStyle(.secondary) }
            }
        }
        .font(.callout)
    }
}
