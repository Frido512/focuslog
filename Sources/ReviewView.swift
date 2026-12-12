import SwiftUI

/// Snapshot of a session, taken when End is clicked.
struct SessionReview {
    let start: Date
    let end: Date
    let worked: TimeInterval
    let breaks: TimeInterval
    let target: TimeInterval          // 0 = no target
    let plannedDone: Int
    let plannedTotal: Int
    let openPlanned: [String]         // planned tasks still unchecked
    let unplannedDone: [String]       // tasks finished that weren't in the plan
    let notes: [Session.Note]
}

/// Summary shown in the panel after End, until dismissed or the next session starts.
struct ReviewView: View {
    let r: SessionReview
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Session review").font(.headline)
                Spacer()
                Button("Dismiss", action: dismiss).font(.caption)
            }
            Text("\(r.start.formatted(date: .omitted, time: .shortened)) – \(r.end.formatted(date: .omitted, time: .shortened))"
                 + " · worked \(fmtHM(r.worked))" + (r.target > 0 ? " of \(fmtHM(r.target))" : "")
                 + " · breaks \(fmtHM(r.breaks))")
            Text("Plan: \(r.plannedDone)/\(r.plannedTotal) done")
            if !r.openPlanned.isEmpty { list("Still open", r.openPlanned) }
            if !r.unplannedDone.isEmpty { list("Done, not planned", r.unplannedDone) }
            if !r.notes.isEmpty {
                Text("Check-ins").font(.caption).foregroundStyle(.secondary)
                ForEach(r.notes) { NoteRow(n: $0) }
            }
        }
        .font(.callout)
    }

    private func list(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ForEach(Array(items.enumerated()), id: \.offset) { Text("• " + $0.element) }   // titles may repeat
        }
    }
}
