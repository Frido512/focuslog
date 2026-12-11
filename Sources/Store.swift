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

@MainActor
final class Store: ObservableObject {
    // Persistent state
    @Published var todos: [Todo] = [] { didSet { saveTodos() } }
    @Published var minutes = UserDefaults.standard.object(forKey: "minutes") as? Int ?? 15 {
        didSet { UserDefaults.standard.set(minutes, forKey: "minutes") }
    }
    @Published var useFocus = UserDefaults.standard.bool(forKey: "useFocus") {
        didSet { UserDefaults.standard.set(useFocus, forKey: "useFocus") }
    }

    // Session state
    @Published private(set) var phase = Phase.idle
    @Published private(set) var remaining: TimeInterval = 0
    @Published private(set) var planned = Set<UUID>()   // open todos at session start = the plan
    @Published var note = ""                             // check-in answer
    @Published var newTodo = ""
    @Published var focusRequest = 0                      // bumped by the hotkey to focus the add field
    var onCheckIn: (() -> Void)?                         // AppDelegate shows the panel

    private var sessionStart: Date?
    private var endsAt: Date?
    private var ticker: Timer?
    private let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FocusLog")
    private var todosURL: URL { dir.appendingPathComponent("todos.json") }
    private var eventsURL: URL { dir.appendingPathComponent("events.jsonl") }

    init() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: todosURL), let t = try? JSONDecoder().decode([Todo].self, from: d) { todos = t }
    }

    // MARK: Plan vs actual
    var plannedDone: Int { todos.filter { planned.contains($0.id) && $0.done }.count }
    var unplannedDone: Int {
        guard let sessionStart else { return 0 }
        return todos.filter { !planned.contains($0.id) && ($0.doneAt ?? .distantPast) > sessionStart }.count
    }

    var clock: String {
        let s = Int(phase == .idle ? Double(minutes * 60) : remaining.rounded(.up))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    // MARK: Session control
    func start() {
        sessionStart = Date()
        planned = Set(todos.filter { !$0.done }.map(\.id))
        log("start", todos.filter { planned.contains($0.id) }.map(\.title).joined(separator: " | "))
        run(for: TimeInterval(minutes * 60))
        focus(true)
    }

    func pause() {
        guard phase == .running else { return }
        ticker?.invalidate()
        remaining = max(0, endsAt?.timeIntervalSinceNow ?? 0)
        phase = .paused
        log("pause")
        focus(false)
    }

    func resume() {
        log("resume")
        run(for: remaining)
        focus(true)
    }

    func submitCheckIn() {
        log("checkin", note)
        note = ""
        run(for: TimeInterval(minutes * 60))   // next interval starts once you answered
    }

    func end() {
        ticker?.invalidate()
        if !note.isEmpty { log("checkin", note); note = "" }
        log("end", "planned \(plannedDone)/\(planned.count) done, +\(unplannedDone) unplanned")
        phase = .idle; planned = []; sessionStart = nil
        focus(false)
    }

    private func run(for seconds: TimeInterval) {
        phase = .running
        remaining = seconds
        endsAt = Date().addingTimeInterval(seconds)
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard phase == .running, let endsAt else { return }
        remaining = max(0, endsAt.timeIntervalSinceNow)
        guard remaining == 0 else { return }
        ticker?.invalidate()
        phase = .checkIn
        log("checkin_due")
        onCheckIn?()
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

    /// Appends one JSON line per event.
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
