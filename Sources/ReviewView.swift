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
    let picked: Bool                  // the plan was picked at start (open ones are now pink)
    let plannedItems: [(title: String, done: Bool)]
    let unplannedDone: [String]       // tasks finished that weren't in the plan
    let notes: [Session.Note]
    let apps: [Usage]                 // part 2: whole session, deleted with the review
    let sites: [Usage]
}

/// Shown in the panel after End until Done (or the next Start).
/// Part 1 is what history keeps; part 2 (apps, websites) exists only here.
struct ReviewView: View {
    @ObservedObject var s: Store
    let r: SessionReview

    /// Session time plus the time this review has been open, if that counts as work.
    private var worked: TimeInterval { r.worked + (s.countReview ? s.reviewElapsed : 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Session review").font(.headline)
                Spacer()
                Text(fmtMS(s.reviewElapsed)).monospacedDigit().foregroundStyle(.secondary)
                    .help("Time since the review opened")
                Button("Done") { s.finishReview() }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(r.start.formatted(date: .omitted, time: .shortened)) – \(r.end.formatted(date: .omitted, time: .shortened))"
                         + " · worked \(fmtHM(worked))" + (r.target > 0 ? " of \(fmtHM(r.target))" : "")
                         + " · breaks \(fmtHM(r.breaks))")
                    Text((r.picked ? "Picked" : "Plan") + ": \(r.plannedDone)/\(r.plannedTotal) done · \(r.plannedTotal - r.plannedDone) open")
                    if r.picked { pickedList }
                    else if !openPlanned.isEmpty { list("Still open", openPlanned) }
                    if !r.unplannedDone.isEmpty { list("Done, not planned", r.unplannedDone) }
                    if !r.notes.isEmpty {
                        Text("Check-ins").font(.caption).foregroundStyle(.secondary)
                        ForEach(r.notes) { NoteRow(n: $0) }
                    }
                    Toggle("Count review time as work", isOn: $s.countReview)
                        .help("Turns itself off after 10 min open: you were probably away")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: { Text("Saved to history") }

            if !r.apps.isEmpty || !r.sites.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        if !r.apps.isEmpty { UsageList(title: "Apps", items: r.apps) }
                        if !r.sites.isEmpty { UsageList(title: "Websites", items: r.sites) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: { Text("Deleted when you click Done") }
            }
        }
        .font(.callout)
    }

    private var openPlanned: [String] { r.plannedItems.filter { !$0.done }.map(\.title) }

    /// Picked tasks: done ones green, the rest pink (they stay pink in the list until done).
    private var pickedList: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Picked tasks").font(.caption).foregroundStyle(.secondary)
            ForEach(Array(r.plannedItems.enumerated()), id: \.offset) { _, item in
                Label(item.title, systemImage: item.done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(item.done ? Color.green : Color.missed)
            }
        }
    }

    private func list(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ForEach(Array(items.enumerated()), id: \.offset) { Text("• " + $0.element) }   // titles may repeat
        }
    }
}
