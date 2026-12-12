import SwiftUI

/// A past session rebuilt from events.jsonl: start → check-in notes → end.
struct Session: Identifiable {
    struct Note: Identifiable { let id = UUID(); let at: Date; let text: String }

    let id = UUID()
    let start: Date
    let plan: String          // planned task titles, " | "-separated
    var end: Date?
    var summary: String?      // "worked 1:12, planned 2/5 done, +1 unplanned"
    var notes: [Note] = []

    /// Reads the event log; skips unreadable lines. Newest session first.
    static func load(from url: URL) -> [Session] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601   // must match Store.log()
        var out: [Session] = []
        for line in text.split(separator: "\n") {
            guard let e = try? dec.decode(Event.self, from: Data(line.utf8)) else { continue }
            switch e.kind {
            case "start":
                out.append(Session(start: e.at, plan: e.text))
            case "checkin" where !e.text.isEmpty:
                if let i = out.indices.last { out[i].notes.append(Note(at: e.at, text: e.text)) }
            case "end":
                if let i = out.indices.last, out[i].end == nil { out[i].end = e.at; out[i].summary = e.text }
            default:
                break
            }
        }
        return out.reversed()
    }
}

struct HistoryView: View {
    enum Period: String, CaseIterable { case today = "Today", week = "This week", all = "All" }

    let url: URL
    @State private var sessions: [Session] = []
    @State private var period = Period.week

    private var shown: [Session] {
        let cal = Calendar.current
        return sessions.filter { s in
            switch period {
            case .today: return cal.isDateInToday(s.start)
            case .week:  return cal.isDate(s.start, equalTo: Date(), toGranularity: .weekOfYear)
            case .all:   return true
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Period", selection: $period) {
                    ForEach(Period.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 260)
                Spacer()
                Button("Reload") { sessions = Session.load(from: url) }
            }
            .padding()
            Divider()
            if shown.isEmpty {
                Text("No sessions in this period.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(shown) { SessionRow(s: $0) }
            }
        }
        .frame(minWidth: 420, minHeight: 360)
        .onAppear { sessions = Session.load(from: url) }
    }
}

/// One session: time span, summary, plan, then each check-in note with its time.
struct SessionRow: View {
    let s: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(s.start.formatted(date: .abbreviated, time: .shortened)
                 + (s.end.map { " – " + $0.formatted(date: .omitted, time: .shortened) } ?? " · no end recorded"))
                .font(.headline)
            if let summary = s.summary { Text(summary).font(.caption).foregroundStyle(.secondary) }
            if !s.plan.isEmpty { Text("Plan: " + s.plan).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            ForEach(s.notes) { n in
                HStack(alignment: .firstTextBaseline) {
                    Text(n.at.formatted(date: .omitted, time: .shortened))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(n.text)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
