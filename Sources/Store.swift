import AppKit

enum Phase { case idle, running, paused, checkIn }

struct Todo: Codable, Identifiable {
    var id = UUID()
    var title: String
    var done = false
    var doneAt: Date? = nil
    var parentID: UUID? = nil   // set for subtasks; missing in older files → top-level
}

/// A todo as shown in the list: tree order, with its nesting depth.
struct TodoRow: Identifiable { let todo: Todo; let depth: Int; var id: UUID { todo.id } }

/// One line in events.jsonl — the raw log every later layer (stats, sync) builds on.
/// `worked` (seconds) is set on "end" events; older logs don't have it.
struct Event: Codable { let at: Date; let kind: String; let text: String; var worked: TimeInterval? = nil }

/// One row of the check-in activity report.
struct Usage: Identifiable { let name: String; let secs: TimeInterval; var id: String { name } }

func fmtHM(_ s: TimeInterval) -> String { let m = Int(s) / 60; return String(format: "%d:%02d", m / 60, m % 60) }
func fmtMin(_ s: TimeInterval) -> String { s < 60 ? "<1m" : "\(Int(s / 60))m" }

@MainActor
final class Store: ObservableObject {
    // Persistent settings
    @Published var todos: [Todo] = [] { didSet { saveTodos() } }
    @Published var minutes = UserDefaults.standard.object(forKey: "minutes") as? Int ?? 15 {
        didSet { UserDefaults.standard.set(minutes, forKey: "minutes") }
    }
    @Published var useFocus = UserDefaults.standard.bool(forKey: "useFocus") {
        didSet { UserDefaults.standard.set(useFocus, forKey: "useFocus") }
    }
    @Published var targetOn = UserDefaults.standard.bool(forKey: "targetOn") {
        didSet { UserDefaults.standard.set(targetOn, forKey: "targetOn") }
    }
    @Published var targetMinutes = UserDefaults.standard.object(forKey: "targetMinutes") as? Int ?? 120 {
        didSet { UserDefaults.standard.set(targetMinutes, forKey: "targetMinutes") }
    }
    @Published var breakMinutes = UserDefaults.standard.object(forKey: "breakMinutes") as? Int ?? 5 {   // 0 = no timer
        didSet { UserDefaults.standard.set(breakMinutes, forKey: "breakMinutes") }
    }

    // Session state
    @Published private(set) var phase = Phase.idle
    @Published private(set) var remaining: TimeInterval = 0      // current interval
    @Published private(set) var worked: TimeInterval = 0         // active time: only while running
    @Published private(set) var target: TimeInterval = 0         // 0 = no target this session
    @Published private(set) var planned = Set<UUID>()            // open leaf tasks at start = the plan
    @Published private(set) var recentApps: [Usage] = []         // last interval; cleared after the report
    @Published private(set) var recentSites: [Usage] = []
    @Published private(set) var breakElapsed: TimeInterval = 0   // current pause
    @Published private(set) var breakLength: TimeInterval = 0    // fixed when the pause starts; 0 = no timer
    @Published var note = ""
    @Published var newTodo = ""
    @Published var addingUnder: UUID?                            // task showing the inline subtask field
    @Published var newSubtask = ""
    @Published var focusRequest = 0                             // bumped by the hotkey
    var onAlert: (() -> Void)?                                   // AppDelegate shows the panel
    @Published var review: SessionReview?                        // shown after End until dismissed
    var onShowHistory: (() -> Void)?                             // AppDelegate opens the history window

    private let sampler = UsageSampler()
    private var sessionStart: Date?
    private var endsAt: Date?
    private var ticker: Timer?
    private var lastTick = Date()
    private var sinceSample: TimeInterval = 0
    private var targetAlerted = false
    private var pausedAt: Date?
    private var breakAlerted = false
    private var breakTotal: TimeInterval = 0
    private var sessionNotes: [Session.Note] = []                 // for the end-of-session review
    private let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FocusLog")
    private var todosURL: URL { dir.appendingPathComponent("todos.json") }
    var eventsURL: URL { dir.appendingPathComponent("events.jsonl") }

    init() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601   // must match saveTodos()
        if let d = try? Data(contentsOf: todosURL), let t = try? dec.decode([Todo].self, from: d) { todos = t }
    }

    // MARK: Derived values
    /// Tasks in tree order (each parent followed by its subtasks). A subtask whose parent is gone shows top-level.
    var rows: [TodoRow] {
        let ids = Set(todos.map(\.id))
        func parent(of t: Todo) -> UUID? { t.parentID.flatMap { ids.contains($0) ? $0 : nil } }
        func walk(_ parentID: UUID?, _ depth: Int) -> [TodoRow] {
            todos.filter { parent(of: $0) == parentID }
                .flatMap { t in [TodoRow(todo: t, depth: depth)] + walk(t.id, depth + 1) }
        }
        return walk(nil, 0)
    }
    /// Plan vs actual counts leaf tasks only: a parent is a container, its subtasks are the work.
    var plannedDone: Int { todos.filter { planned.contains($0.id) && $0.done }.count }
    var unplannedDone: Int { unplannedDoneTodos.count }
    private var unplannedDoneTodos: [Todo] {
        guard let sessionStart else { return [] }
        return todos.filter { !planned.contains($0.id) && isLeaf($0.id) && ($0.doneAt ?? .distantPast) > sessionStart }
    }
    private func isLeaf(_ id: UUID) -> Bool { !todos.contains { $0.parentID == id } }
    private func descendants(of id: UUID) -> [UUID] {
        todos.filter { $0.parentID == id }.flatMap { [$0.id] + descendants(of: $0.id) }
    }
    var targetReached: Bool { target > 0 && worked >= target }
    var breakOver: Bool { breakLength > 0 && breakElapsed >= breakLength }
    /// Break countdown, "+mm:ss" once over; counts up when there is no break timer.
    var breakClock: String {
        let left = breakLength - breakElapsed
        let s = Int(breakLength == 0 ? breakElapsed : abs(left))
        return (breakLength > 0 && left < 0 ? "+" : "") + String(format: "%02d:%02d", s / 60, s % 60)
    }
    var clock: String {
        let s = Int(phase == .idle ? Double(minutes * 60) : remaining.rounded(.up))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    // MARK: Session control
    func start() {
        sessionStart = Date()
        worked = 0
        target = targetOn ? TimeInterval(targetMinutes * 60) : 0
        targetAlerted = false
        breakTotal = 0
        sessionNotes = []
        review = nil
        planned = Set(todos.filter { !$0.done && isLeaf($0.id) }.map(\.id))
        log("start", todos.filter { planned.contains($0.id) }.map(\.title).joined(separator: " | "))
        // One 1-second ticker for the whole session; each tick decides what to count by phase
        lastTick = Date()
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        runInterval(TimeInterval(minutes * 60))
        focus(true)
    }

    func pause() {
        guard phase == .running else { return }
        remaining = max(0, endsAt?.timeIntervalSinceNow ?? 0)
        phase = .paused
        pausedAt = Date(); breakElapsed = 0; breakAlerted = false
        breakLength = TimeInterval(breakMinutes * 60)
        log("pause")
        focus(false)
    }

    func resume() {
        guard phase == .paused else { return }
        finishBreak()
        runInterval(remaining)
        focus(true)
    }

    func submitCheckIn() {
        log("checkin", note)
        if !note.isEmpty { sessionNotes.append(Session.Note(at: Date(), text: note)) }
        note = ""
        recentApps = []; recentSites = []          // activity report is discarded once you've answered
        runInterval(TimeInterval(minutes * 60))
    }

    func extendTarget() {
        target += 15 * 60
        targetAlerted = worked >= target
        log("target_extend", "now \(fmtHM(target))")
    }

    func end() {
        ticker?.invalidate(); ticker = nil
        if phase == .paused { finishBreak() }
        if !note.isEmpty {
            log("checkin", note); sessionNotes.append(Session.Note(at: Date(), text: note)); note = ""
        }
        review = SessionReview(
            start: sessionStart ?? Date(), end: Date(), worked: worked, breaks: breakTotal, target: target,
            plannedDone: plannedDone, plannedTotal: planned.count,
            openPlanned: todos.filter { planned.contains($0.id) && !$0.done }.map(\.title),
            unplannedDone: unplannedDoneTodos.map(\.title),
            notes: sessionNotes)
        log("end", "worked \(fmtHM(worked)), breaks \(fmtHM(breakTotal)), planned \(plannedDone)/\(planned.count) done, +\(unplannedDone) unplanned",
            worked: worked)
        phase = .idle; planned = []; sessionStart = nil; worked = 0; target = 0
        recentApps = []; recentSites = []; sampler.reset(); sinceSample = 0
        focus(false)
    }

    /// Closes the current pause: adds it to the session's break total and logs its length.
    private func finishBreak() {
        breakTotal += breakElapsed
        log("resume", "after \(fmtMin(breakElapsed))")
        pausedAt = nil; breakElapsed = 0; breakLength = 0
    }

    private func runInterval(_ seconds: TimeInterval) {
        phase = .running
        remaining = seconds
        endsAt = Date().addingTimeInterval(seconds)
    }

    private func tick() {
        let now = Date()
        let dt = min(now.timeIntervalSince(lastTick), 2)   // cap: time asleep doesn't count
        lastTick = now

        // Paused → run the break timer; tell once when it's over (resuming stays manual)
        if phase == .paused, let pausedAt {
            breakElapsed = now.timeIntervalSince(pausedAt)
            if breakOver, !breakAlerted {
                breakAlerted = true
                log("break_over")
                onAlert?()
            }
            return
        }
        guard phase == .running, let endsAt else { return }

        worked += dt
        sinceSample += dt
        if sinceSample >= 5 { sampler.sample(sinceSample); sinceSample = 0 }

        if target > 0, !targetAlerted, worked >= target {   // tell once; keeps running until End
            targetAlerted = true
            log("target_reached")
            onAlert?()
        }

        remaining = max(0, endsAt.timeIntervalSinceNow)
        guard remaining == 0 else { return }

        // Interval over → freeze the activity report and ask for the check-in
        sampler.sample(sinceSample); sinceSample = 0
        recentApps = top(sampler.apps); recentSites = top(sampler.sites)
        sampler.reset()
        phase = .checkIn
        log("checkin_due")
        onAlert?()
    }

    private func top(_ d: [String: TimeInterval]) -> [Usage] {
        Array(d.map { Usage(name: $0.key, secs: $0.value) }.sorted { $0.secs > $1.secs }.prefix(6))
    }

    // MARK: Todos
    func addTodo() {
        let t = newTodo.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        todos.append(Todo(title: t))
        newTodo = ""
        log("todo_add", t)
    }

    func addSubtask() {
        let t = newSubtask.trimmingCharacters(in: .whitespaces)
        defer { cancelSubtask() }
        guard let parent = addingUnder, !t.isEmpty,
              let parentTitle = todos.first(where: { $0.id == parent })?.title else { return }
        todos.append(Todo(title: t, parentID: parent))
        log("todo_add", "\(parentTitle) > \(t)")
    }

    func cancelSubtask() { addingUnder = nil; newSubtask = "" }

    /// Checking a task also checks its open subtasks; unchecking affects only the task itself.
    func toggle(_ id: UUID) {
        guard let item = todos.first(where: { $0.id == id }) else { return }
        let done = !item.done
        let affected = Set(done ? [id] + descendants(of: id) : [id])
        var updated = todos                       // edit a copy so the list is saved once
        for i in updated.indices where affected.contains(updated[i].id) && updated[i].done != done {
            updated[i].done = done
            updated[i].doneAt = done ? Date() : nil
        }
        todos = updated
        log(done ? "todo_done" : "todo_undone", item.title)
    }

    /// Removes done tasks together with their subtasks.
    func clearDone() {
        let gone = Set(todos.filter(\.done).flatMap { [$0.id] + descendants(of: $0.id) })
        todos.removeAll { gone.contains($0.id) }
    }

    // MARK: Side effects
    /// Runs the Shortcuts "FocusLog On" / "FocusLog Off" (apps can't set macOS Focus directly).
    private func focus(_ on: Bool) {
        guard useFocus else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        p.arguments = ["run", on ? "FocusLog On" : "FocusLog Off"]
        try? p.run()
    }

    private func saveTodos() {
        let enc = JSONEncoder(); enc.outputFormatting = .prettyPrinted; enc.dateEncodingStrategy = .iso8601
        try? enc.encode(todos).write(to: todosURL)
    }

    /// Appends one JSON line per event. App/website usage is never logged.
    private func log(_ kind: String, _ text: String = "", worked: TimeInterval? = nil) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard var line = try? enc.encode(Event(at: Date(), kind: kind, text: text, worked: worked)) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: eventsURL) {
            h.seekToEndOfFile(); h.write(line); try? h.close()
        } else {
            try? line.write(to: eventsURL)
        }
    }
}
