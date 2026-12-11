import AppKit

enum Phase { case idle, running, paused, checkIn }

struct Todo: Codable, Identifiable {
    var id = UUID()
    var title: String
    var done = false
    var doneAt: Date? = nil
}

/// One line in events.jsonl — the raw log every later layer (stats, sync) builds on.
struct Event: Codable { let at: Date; let kind: String; let text: String }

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

    // Session state
    @Published private(set) var phase = Phase.idle
    @Published private(set) var remaining: TimeInterval = 0      // current interval
    @Published private(set) var worked: TimeInterval = 0         // active time: only while running
    @Published private(set) var target: TimeInterval = 0         // 0 = no target this session
    @Published private(set) var planned = Set<UUID>()            // open todos at start = the plan
    @Published private(set) var recentApps: [Usage] = []         // last interval; cleared after the report
    @Published private(set) var recentSites: [Usage] = []
    @Published var note = ""
    @Published var newTodo = ""
    @Published var focusRequest = 0                              // bumped by the hotkey
    var onAlert: (() -> Void)?                                   // AppDelegate shows the panel

    private let sampler = UsageSampler()
    private var sessionStart: Date?
    private var endsAt: Date?
    private var ticker: Timer?
    private var lastTick = Date()
    private var sinceSample: TimeInterval = 0
    private var targetAlerted = false
    private let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FocusLog")
    private var todosURL: URL { dir.appendingPathComponent("todos.json") }
    private var eventsURL: URL { dir.appendingPathComponent("events.jsonl") }

    init() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: todosURL), let t = try? JSONDecoder().decode([Todo].self, from: d) { todos = t }
    }

    // MARK: Derived values
    var plannedDone: Int { todos.filter { planned.contains($0.id) && $0.done }.count }
    var unplannedDone: Int {
        guard let sessionStart else { return 0 }
        return todos.filter { !planned.contains($0.id) && ($0.doneAt ?? .distantPast) > sessionStart }.count
    }
    var targetReached: Bool { target > 0 && worked >= target }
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
        planned = Set(todos.filter { !$0.done }.map(\.id))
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
        log("pause")
        focus(false)
    }

    func resume() {
        guard phase == .paused else { return }
        log("resume")
        runInterval(remaining)
        focus(true)
    }

    func submitCheckIn() {
        log("checkin", note)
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
        if !note.isEmpty { log("checkin", note); note = "" }
        log("end", "worked \(fmtHM(worked)), planned \(plannedDone)/\(planned.count) done, +\(unplannedDone) unplanned")
        phase = .idle; planned = []; sessionStart = nil; worked = 0; target = 0
        recentApps = []; recentSites = []; sampler.reset(); sinceSample = 0
        focus(false)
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

    func toggle(_ id: UUID) {
        guard let i = todos.firstIndex(where: { $0.id == id }) else { return }
        todos[i].done.toggle()
        todos[i].doneAt = todos[i].done ? Date() : nil
        log(todos[i].done ? "todo_done" : "todo_undone", todos[i].title)
    }

    func clearDone() { todos.removeAll { $0.done } }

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
    private func log(_ kind: String, _ text: String = "") {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard var line = try? enc.encode(Event(at: Date(), kind: kind, text: text)) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: eventsURL) {
            h.seekToEndOfFile(); h.write(line); try? h.close()
        } else {
            try? line.write(to: eventsURL)
        }
    }
}
