import SwiftUI

struct ContentView: View {
    @ObservedObject var s: Store
    enum Field { case note, add }
    @FocusState private var field: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Timer + interval length (locked while a session runs)
            HStack {
                Text(s.clock).font(.system(size: 30, weight: .medium, design: .monospaced))
                Spacer()
                Stepper("\(s.minutes) min", value: $s.minutes, in: 1...180).disabled(s.phase != .idle)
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

            // Check-in prompt, shown when an interval ends
            if s.phase == .checkIn {
                Text("What did you do in the last \(s.minutes) min?").font(.headline)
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

            // Todo list: click to check/uncheck
            ForEach(s.todos) { t in
                Button { s.toggle(t.id) } label: {
                    Label(t.title, systemImage: t.done ? "checkmark.square.fill" : "square").strikethrough(t.done)
                }
                .buttonStyle(.plain)
            }

            TextField("New task — Enter to add (⌃⌥T from anywhere)", text: $s.newTodo)
                .focused($field, equals: .add)
                .onSubmit { s.addTodo() }

            HStack {
                Button("Clear done") { s.clearDone() }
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
