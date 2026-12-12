import SwiftUI

struct ContentView: View {
    @ObservedObject var s: Store
    enum Field { case note, add, sub }
    @FocusState private var field: Field?

    var body: some View {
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
                         ? "Worked \(fmtHM(s.worked)) / \(fmtHM(s.target))" + (s.targetReached ? " · target reached" : "")
                         : "Worked \(fmtHM(s.worked))")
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
                ReviewView(r: r) { s.review = nil }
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

            // Check-in: activity report of the last interval, then your note
            if s.phase == .checkIn {
                Text("What did you do in the last \(s.minutes) min?").font(.headline)
                if !s.recentApps.isEmpty { UsageList(title: "Apps", items: s.recentApps) }
                if !s.recentSites.isEmpty { UsageList(title: "Websites", items: s.recentSites) }
                TextField("Short note — Enter to continue", text: $s.note)
                    .focused($field, equals: .note)
                    .onSubmit { s.submitCheckIn() }
            }

            Divider()

            // Plan vs actual for the running session
            if s.phase != .idle {
                Text("Plan: \(s.plannedDone)/\(s.planned.count) done" + (s.unplannedDone > 0 ? " · +\(s.unplannedDone) unplanned" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }

            // Todo tree: click to check/uncheck, "+" adds a subtask right below
            ForEach(s.rows) { r in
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

            TextField("New task — Enter to add (⌃⌥T from anywhere)", text: $s.newTodo)
                .focused($field, equals: .add)
                .onSubmit { s.addTodo() }

            HStack {
                Button("Clear done") { s.clearDone() }
                Button("History") { s.onShowHistory?() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .font(.caption)
        }
        .padding()
        .frame(width: 340)
        // Hotkey → focus the add field; check-in → focus the note field
        .onReceive(s.$focusRequest.dropFirst()) { _ in field = .add }
        .onReceive(s.$phase) { if $0 == .checkIn { field = .note } }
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
