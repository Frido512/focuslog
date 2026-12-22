import SwiftUI

/// A past session rebuilt from events.jsonl: start → check-in notes → end.
struct Session: Identifiable, Sendable {
    /// A check-in: note, interval time and tasks checked in that interval (the latter two missing in older logs).
    struct Note: Identifiable, Sendable {
        let id = UUID()
        let at: Date
        let text: String
        var worked: TimeInterval? = nil
        var tasks: [String] = []
    }

    let id = UUID()
    let start: Date
    let plan: String          // planned task titles, " | "-separated
    var end: Date?
    var summary: String?      // "worked 1:12, breaks 0:10, planned 2/5 done, +1 unplanned"
    var worked: TimeInterval? // nil while running or when no end was recorded
    var reviewTime: TimeInterval = 0   // review time counted as work, added after End
    var totalWorked: TimeInterval? { worked.map { $0 + reviewTime } }
    var notes: [Note] = []

    /// Reads the event log; skips unreadable lines. Newest session first.
    static func load(from url: URL) -> [Session] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601   // must match Store.log()
        var out: [Session] = []
        let events = text.split(separator: "\n").compactMap { try? dec.decode(Event.self, from: Data($0.utf8)) }
        for (n, e) in events.enumerated() {
            switch e.kind {
            case "start":
                out.append(Session(start: e.at, plan: e.text))
            case "checkin":
                let tasks = e.tasks ?? []
                if let i = out.indices.last, !e.text.isEmpty || !tasks.isEmpty {
                    out[i].notes.append(Note(at: e.at, text: e.text, worked: e.worked, tasks: tasks))
                }
            case "review":
                if let i = out.indices.last, out[i].end != nil { out[i].reviewTime += e.worked ?? 0 }
            case "end":
                if let i = out.indices.last, out[i].end == nil {
                    out[i].end = e.until ?? olderEnd(events, n); out[i].summary = e.text
                    out[i].worked = e.worked ?? parseWorked(e.text)
                }
            default:
                break
            }
        }
        return out.reversed()
    }

    /// Reads the log off the main thread, after any writes still queued.
    static func loadInBackground(from url: URL) async -> [Session] {
        await withCheckedContinuation { c in diskQueue.async { c.resume(returning: load(from: url)) } }
    }

    /// Logs before "until" existed: End right after a long pause or unanswered check-in (End logs "resume" or
    /// "checkin" just before "end") means work stopped when that pause or check-in began.
    private static func olderEnd(_ events: [Event], _ n: Int) -> Date {
        let end = events[n]
        var k = n - 1
        if k >= 0, ["resume", "checkin"].contains(events[k].kind), end.at.timeIntervalSince(events[k].at) < 2 { k -= 1 }
        while k >= 0, ["break_over", "target_reached"].contains(events[k].kind) { k -= 1 }   // alerts, no activity
        guard k >= 0, ["pause", "checkin_due"].contains(events[k].kind),
              end.at.timeIntervalSince(events[k].at) > awayAfter else { return end.at }
        return events[k].at
    }

    /// Older logs only have "worked H:MM, …" in the text.
    static func parseWorked(_ text: String) -> TimeInterval? {
        guard text.hasPrefix("worked "), let hm = text.dropFirst(7).split(separator: ",").first else { return nil }
        let p = hm.split(separator: ":").compactMap { Double($0) }
        return p.count == 2 ? p[0] * 3600 + p[1] * 60 : nil
    }
}

/// Sessions of one calendar week, with their summed worked time.
struct WeekGroup: Identifiable {
    let start: Date
    let sessions: [Session]
    var id: Date { start }
    var worked: TimeInterval { sessions.compactMap(\.totalWorked).reduce(0, +) }
}

struct HistoryView: View {
    enum Period: String, CaseIterable { case today = "Today", week = "This week", all = "All" }

    enum Tab: String, CaseIterable { case sessions = "Sessions", done = "Done" }

    let url: URL
    @ObservedObject var store: Store
    @State private var tab = Tab.sessions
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

    /// Shown sessions grouped by week, newest week first (order inside a week is kept).
    private var weeks: [WeekGroup] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: shown) { cal.dateInterval(of: .weekOfYear, for: $0.start)?.start ?? $0.start }
        return groups.map { WeekGroup(start: $0.key, sessions: $0.value) }.sorted { $0.start > $1.start }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("View", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 200).padding(.top, 12)
            if tab == .done { DoneList(s: store) } else { sessionsView }
        }
        .frame(minWidth: 420, minHeight: 360)
        .task { sessions = await Session.loadInBackground(from: url) }
    }

    private var sessionsView: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Period", selection: $period) {
                    ForEach(Period.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 260)
                Spacer()
                Text("\(fmtHM(shown.compactMap(\.totalWorked).reduce(0, +))) worked")   // total for the period
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Button("Reload") { Task { sessions = await Session.loadInBackground(from: url) } }
            }
            .padding()
            Divider()
            if shown.isEmpty {
                Text("No sessions in this period.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(weeks) { w in
                        Section {
                            ForEach(w.sessions) { SessionRow(s: $0) }
                        } header: {
                            Text("Week of \(w.start.formatted(.dateTime.day().month())) · \(fmtHM(w.worked)) worked · \(w.sessions.count) session\(w.sessions.count == 1 ? "" : "s")")
                        }
                    }
                }
            }
        }
    }
}

/// Finished tasks grouped by the week they were done, newest first. Unchecking one puts it back in the panel.
struct DoneList: View {
    @ObservedObject var s: Store

    var body: some View {
        let cal = Calendar.current
        let groups = Dictionary(grouping: s.doneList) { t in
            t.doneAt.flatMap { cal.dateInterval(of: .weekOfYear, for: $0)?.start } ?? .distantPast
        }
        let weeks = groups.keys.sorted(by: >)
        VStack(spacing: 0) {
            Divider().padding(.top, 12)
            if weeks.isEmpty {
                Text("No finished tasks yet.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(weeks, id: \.self) { week in
                        Section {
                            ForEach(groups[week] ?? []) { t in
                                HStack(alignment: .firstTextBaseline) {
                                    Button { s.toggle(t.id) } label: { Image(systemName: "checkmark.square.fill") }
                                        .buttonStyle(.plain).help("Uncheck: back to the task list")
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(t.title)
                                        if let sec = t.section { Text(sec).font(.caption).foregroundStyle(.secondary) }
                                    }
                                    Spacer()
                                    if let d = t.doneAt {
                                        Text(d.formatted(.dateTime.weekday().day().month().hour().minute()))
                                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } header: {
                            Text(week == .distantPast ? "Earlier"
                                 : "Week of \(week.formatted(.dateTime.day().month())) · \(groups[week]?.count ?? 0) done")
                        }
                    }
                }
            }
        }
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
            if let summary = s.summary {
                Text(summary + (s.reviewTime > 0 ? ", review +\(fmtMS(s.reviewTime))" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !s.plan.isEmpty { Text("Plan: " + s.plan).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            ForEach(s.notes) { NoteRow(n: $0) }
        }
        .padding(.vertical, 4)
    }
}

/// "09:45  note text / 14m · ✓ task" — used in history and in the session review.
struct NoteRow: View {
    let n: Session.Note

    private var details: String {
        ((n.worked.map { [fmtMin($0)] } ?? []) + n.tasks.map { "✓ " + $0 }).joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(n.at.formatted(date: .omitted, time: .shortened))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                if !n.text.isEmpty { Text(n.text) }
                if !details.isEmpty { Text(details).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}
