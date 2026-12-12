import SwiftUI

struct ContentView: View {
    @ObservedObject var s: Store
    @ObservedObject var notion: NotionSync
    enum Field { case note, add, sub }
    @FocusState private var field: Field?
    @State private var listHeight: CGFloat = 0      // measured height of the task list
    @State private var contentHeight: CGFloat = 0   // measured height of everything above the bottom row

    /// Tallest the scrolling part may get: the screen minus title bar, bottom row and a margin.
    private var maxContentHeight: CGFloat { (NSScreen.main?.visibleFrame.height ?? 800) - 110 }

    var body: some View {
        VStack(spacing: 0) {
            // Everything but the bottom row scrolls once the panel would outgrow the screen,
            // so the bottom row (with Quit) always stays reachable
            ScrollView {
                content
                    .padding()
                    .background(GeometryReader { g in Color.clear.preference(key: PanelHeightKey.self, value: g.size.height) })
            }
            .frame(height: min(contentHeight, maxContentHeight))
            .onPreferenceChange(PanelHeightKey.self) { contentHeight = $0 }
            Divider()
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
                case .idle:    Button("Start") { s.start() }
                case .running: Button("Pause") { s.pause() };  Button("End") { s.end() }
                case .paused:  Button("Resume") { s.resume() }; Button("End") { s.end() }
                case .checkIn: Button("Continue") { s.submitCheckIn() }; Button("End") { s.end() }
                }
                Spacer()
                Toggle("Focus mode", isOn: $s.useFocus)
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

            // Task list: headings + task tree, scrolls once taller than 300 pt
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(s.listEntries) { entry in
                        switch entry {
                        case .heading(let title, _):
                            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                        case .task(let r):
                            taskRow(r)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
            }
            .frame(height: min(listHeight, 300))
            .onPreferenceChange(HeightKey.self) { listHeight = $0 }

            TextField("New task — Enter to add (⌃⌥T from anywhere)", text: $s.newTodo)
                .focused($field, equals: .add)
                .onSubmit { s.addTodo() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Bottom row, outside the scroll area so it is always visible.
    private var footer: some View {
        HStack {
            Button("Clear done") { s.clearDone() }
            Button("History") { s.onShowHistory?() }
            Button("Settings") { s.onShowSettings?() }
            if notion.configured && s.phase == .idle {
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
    @ViewBuilder private func taskRow(_ r: TodoRow) -> some View {
        HStack {
            Button { s.toggle(r.todo.id) } label: {
                Label(r.todo.title, systemImage: r.todo.done ? "checkmark.square.fill" : "square")
                    .strikethrough(r.todo.done)
            }
            .buttonStyle(.plain)
            Spacer()
            Button { s.newSubtask = ""; s.addingUnder = r.todo.id } label: { Image(systemName: "plus") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Add subtask")
        }
        .padding(.leading, CGFloat(r.depth) * 18)

        if s.addingUnder == r.todo.id {
            TextField("Subtask — Enter to add, Esc to cancel", text: $s.newSubtask)
                .focused($field, equals: .sub)
                .onSubmit { s.addSubtask() }
                .onExitCommand { s.cancelSubtask() }
                .onAppear { DispatchQueue.main.async { field = .sub } }
                .padding(.leading, CGFloat(r.depth + 1) * 18)
        }
    }
}

/// Carries the task list's content height up, so the scroll area is only as tall as needed.
private struct HeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Same for the whole panel content above the bottom row.
private struct PanelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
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
