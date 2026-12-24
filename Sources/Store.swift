import AppKit
import SwiftUI

enum Phase { case idle, running, paused, checkIn }

struct Todo: Codable, Identifiable {
    var id = UUID()
    var title: String
    var done = false
    var doneAt: Date? = nil
    var parentID: UUID? = nil    // set for subtasks; missing in older files → top-level
    var notionID: String? = nil  // set for tasks imported from Notion
    var section: String? = nil   // Notion toggle title it belongs to; shown as a heading, never a task
    var missedAt: Date? = nil    // picked for a session that ended before it was done (shown pink until done)
    var notionCheckProperty: String? = nil   // Notion database rows: checkbox property to check when done
    var notionPending: Bool? = nil           // checked here, not yet checked in Notion
}

/// A todo as shown in the list: tree order, with its nesting depth.
struct TodoRow: Identifiable { let todo: Todo; let depth: Int; var id: UUID { todo.id } }

/// One line of the task list: a heading (not a task) or a task.
/// `level` is the heading's depth in the path; `indent` is how many heading levels a task sits under.
enum ListEntry: Identifiable {
    case heading(String, level: Int, position: Int)   // position keeps ids unique when titles repeat
    case task(TodoRow, indent: Int)
    var id: String {
        switch self {
        case .heading(let title, _, let position): return "h\(position):" + title
        case .task(let row, _):                     return row.id.uuidString
        }
    }
}

/// One line in events.jsonl — the raw log every later layer (stats, sync) builds on.
/// `worked` (seconds): session total on "end", interval time on "checkin", extra review time on "review".
/// `tasks`: titles checked during the interval, on "checkin". Older logs have neither.
struct Event: Codable {
    let at: Date
    let kind: String
    let text: String
    var worked: TimeInterval? = nil
    var tasks: [String]? = nil
    var until: Date? = nil   // on "end": when work actually stopped (End can come long after a pause or check-in)
}

/// One row of an activity report (apps or websites). Never written to disk.
struct Usage: Identifiable { let name: String; let secs: TimeInterval; var id: String { name } }

extension Color {
    /// Picked tasks left open after their session: a clear pink, distinct from the red of picked tasks.
    static let missed = Color(red: 0.93, green: 0.42, blue: 0.78)
}

/// A check-in or review open this long means you were probably away: its time stops counting as work
/// (the toggle turns off; you can turn it back on).
let awayAfter: TimeInterval = 10 * 60

func fmtHM(_ s: TimeInterval) -> String { let m = Int(s) / 60; return String(format: "%d:%02d", m / 60, m % 60) }
func fmtMS(_ s: TimeInterval) -> String { let x = Int(s); return String(format: "%d:%02d", x / 60, x % 60) }
func fmtMin(_ s: TimeInterval) -> String { s < 60 ? "<1m" : "\(Int(s / 60))m" }

/// All file writes (todos.json, events.jsonl) and log reads run here, in order, off the main thread.
let diskQueue = DispatchQueue(label: "FocusLog.disk", qos: .utility)

@MainActor
final class Store: ObservableObject {
    // MARK: Persistent settings
    @Published var todos: [Todo] = [] { didSet { rebuildIndex(); saveTodos() } }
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
    @Published var showHeadings = UserDefaults.standard.object(forKey: "showHeadings") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showHeadings, forKey: "showHeadings"); rebuildIndex() }
    }
    @Published var pickAtStart = UserDefaults.standard.object(forKey: "pickAtStart") as? Bool ?? true {
        didSet { UserDefaults.standard.set(pickAtStart, forKey: "pickAtStart") }
    }

    // MARK: Picking tasks at start
    @Published private(set) var choosing = false                 // the list is in pick mode
    @Published private(set) var chosen = Set<UUID>()             // picked for this session (shown red)

    // MARK: Session state
    @Published private(set) var phase = Phase.idle
    @Published private(set) var remaining: TimeInterval = 0      // current interval
    @Published private(set) var worked: TimeInterval = 0         // committed active time
    @Published private(set) var target: TimeInterval = 0         // 0 = no target this session
    @Published private(set) var planned = Set<UUID>()            // open leaf tasks at start = the plan
    @Published private(set) var recentApps: [Usage] = []         // check-in part 2: deleted after answering
    @Published private(set) var recentSites: [Usage] = []
    @Published private(set) var breakElapsed: TimeInterval = 0   // current pause
    @Published private(set) var breakLength: TimeInterval = 0    // fixed when the pause starts; 0 = no timer
    @Published private(set) var answerElapsed: TimeInterval = 0  // time the open check-in has been waiting
    @Published var countAnswer = true                            // add that time to worked (per check-in)
    @Published var note = ""
    @Published var newTodo = ""
    @Published var addingUnder: UUID?                            // task showing the inline subtask field
    @Published var newSubtask = ""
    @Published var focusRequest = 0                              // bumped by the hotkey

    // MARK: End-of-session review
    @Published private(set) var review: SessionReview?           // shown after End until dismissed
    @Published private(set) var reviewElapsed: TimeInterval = 0  // time the review has been open
    @Published var countReview = true                            // add that time to the session's worked time

    var onAlert: (() -> Void)?                                   // AppDelegate shows the panel
    var onShowHistory: (() -> Void)?                             // AppDelegate opens the history window
    var onShowStats: (() -> Void)?                               // AppDelegate opens the stats window
    var onShowSettings: (() -> Void)?                            // AppDelegate opens the settings window
    var onHidePanel: (() -> Void)?                               // AppDelegate closes the panel
    var onNotionCheck: (() -> Void)?                             // AppDelegate checks the task in Notion too
    var quickAdd = false                                         // panel opened by the hotkey: close after adding

    private let sampler = UsageSampler()
    private var sessionApps: [String: TimeInterval] = [:]        // review part 2: whole session, memory only
    private var sessionSites: [String: TimeInterval] = [:]
    private var sessionStart: Date? { didSet { rebuildIndex() } }   // tasks done since then stay listed
    private var intervalStart = Date()
    private var workedAtIntervalStart: TimeInterval = 0
    private var endsAt: Date?
    private var ticker: Timer?
    private var lastTick = Date()
    private var sinceSample: TimeInterval = 0
    private var targetAlerted = false
    private var pausedAt: Date?
    private var lastActive = Date()    // last moment of counted work; the session's end time
    private var breakAlerted = false
    private var breakTotal: TimeInterval = 0
    private var sessionNotes: [Session.Note] = []
    private let dir: URL
    private var todosURL: URL { dir.appendingPathComponent("todos.json") }
    var eventsURL: URL { dir.appendingPathComponent("events.jsonl") }

    /// `dir` holds todos.json and events.jsonl; tests and snapshots pass a temporary folder.
    init(dir: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FocusLog")) {
        self.dir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601   // must match saveTodos()
        if let d = try? Data(contentsOf: todosURL), let t = try? dec.decode([Todo].self, from: d) { todos = t }
        rebuildIndex()   // observers don't run inside init
    }

    // MARK: Derived values
    // The tree and the list are rebuilt once per change of `todos` (not on every timer tick, which redraws the panel):
    // with a long Notion list, walking the tree on each redraw made the app slow.
    private var childIDs: [UUID: [UUID]] = [:]   // parent → subtasks, in list order (raw parent ids)
    /// Finished tasks: done, with every subtask done too. They leave the panel (at once, or when the session they were finished in ends) and are listed
    /// under History → Done; a done task with an open subtask stays in the panel so the subtask has its place.
    private(set) var finished: Set<UUID> = []
    private var archived: Set<UUID> = []       // finished and out of the list (finished in this session: still listed)
    /// What the task list shows (see `buildEntries`).
    private(set) var listEntries: [ListEntry] = []

    /// Finished tasks, most recently done first (History → Done).
    var doneList: [Todo] {
        todos.filter { finished.contains($0.id) }.sorted { ($0.doneAt ?? .distantPast) > ($1.doneAt ?? .distantPast) }
    }

    private func rebuildIndex() {
        var kids: [UUID: [UUID]] = [:]
        for t in todos { if let p = t.parentID { kids[p, default: []].append(t.id) } }
        childIDs = kids
        // A task is finished if it is done and all its subtasks are finished (memoized, so each task is visited once)
        let byID = Dictionary(todos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var memo: [UUID: Bool] = [:]
        func allDone(_ id: UUID) -> Bool {
            if let m = memo[id] { return m }
            memo[id] = false   // guards against a parent loop in a damaged file
            let v = (byID[id]?.done ?? false) && (kids[id] ?? []).allSatisfy(allDone)
            memo[id] = v
            return v
        }
        finished = Set(todos.map(\.id).filter(allDone))
        // During a session, tasks finished in it stay in the list (checked) and move to Done when it ends.
        // A parent stays too if a subtask was finished in this session, so the subtask keeps its place.
        archived = finished
        if let since = sessionStart {
            var recent: [UUID: Bool] = [:]
            func doneInSession(_ id: UUID) -> Bool {
                if let m = recent[id] { return m }
                recent[id] = false
                let v = (byID[id]?.doneAt ?? .distantPast) >= since || (kids[id] ?? []).contains(where: doneInSession)
                recent[id] = v
                return v
            }
            archived = finished.filter { !doneInSession($0) }
        }
        listEntries = buildEntries(rows())
    }

    /// Open tasks in tree order (each parent followed by its subtasks). A subtask whose parent is gone shows top-level.
    private func rows() -> [TodoRow] {
        let shown = todos.filter { !archived.contains($0.id) }
        let ids = Set(shown.map(\.id))
        var under: [UUID?: [Todo]] = [:]
        for t in shown { under[t.parentID.flatMap { ids.contains($0) ? $0 : nil }, default: []].append(t) }
        var out: [TodoRow] = []
        var seen = Set<UUID>()
        func walk(_ parentID: UUID?, _ depth: Int) {
            for t in under[parentID] ?? [] where seen.insert(t.id).inserted {
                out.append(TodoRow(todo: t, depth: depth))
                walk(t.id, depth + 1)
            }
        }
        walk(nil, 0)
        return out
    }

    /// Tasks in tree order, with a heading wherever the Notion section changes.
    /// Tasks without a section after a section get an "Other" heading, so they don't look like part of it.
    /// Headings are nested like in Notion: a path "Week 8 › LEN" shows "Week 8" once and "LEN" indented below it;
    /// only the levels that change are repeated.
    private func buildEntries(_ rows: [TodoRow]) -> [ListEntry] {
        guard showHeadings else { return rows.map { .task($0, indent: 0) } }
        var out: [ListEntry] = []
        var shown: [String]?   // heading path currently shown; nil = nothing shown yet
        for r in rows {
            if r.depth == 0 {
                let path = r.todo.section.map { $0.components(separatedBy: " › ") } ?? (shown == nil ? [] : ["Other"])
                if path != shown {
                    let same = zip(path, shown ?? []).prefix { $0 == $1 }.count
                    for (level, title) in path.enumerated().dropFirst(same) {
                        out.append(.heading(title, level: level, position: out.count))
                    }
                    shown = path
                }
            }
            out.append(.task(r, indent: max((shown ?? []).count - 1, 0)))
        }
        return out
    }
    /// Plan vs actual counts leaf tasks only: a parent is a container, its subtasks are the work.
    var plannedDone: Int { todos.filter { planned.contains($0.id) && $0.done }.count }
    var unplannedDone: Int { unplannedDoneTodos.count }
    private var unplannedDoneTodos: [Todo] {
        guard let sessionStart else { return [] }
        return todos.filter { !planned.contains($0.id) && isLeaf($0.id) && ($0.doneAt ?? .distantPast) > sessionStart }
    }
    /// Tasks checked since the current interval started (check-in part 1).
    var doneThisInterval: [String] {
        todos.filter { ($0.doneAt ?? .distantPast) >= intervalStart }.map(\.title)
    }
    private func isLeaf(_ id: UUID) -> Bool { childIDs[id]?.isEmpty ?? true }
    private func descendants(of id: UUID) -> [UUID] {
        var out: [UUID] = [], stack = childIDs[id] ?? [], seen = Set<UUID>()
        while let c = stack.popLast() {
            guard seen.insert(c).inserted else { continue }
            out.append(c); stack += childIDs[c] ?? []
        }
        return out
    }

    /// Worked time as shown: committed time plus the open check-in's answering time, if it counts.
    var shownWorked: TimeInterval { worked + (phase == .checkIn && countAnswer ? answerElapsed : 0) }
    /// Active time in the current interval, including answering time if it counts.
    var intervalWorked: TimeInterval { shownWorked - workedAtIntervalStart }
    var targetReached: Bool { target > 0 && shownWorked >= target }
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
    /// Start button: with "pick at start" on and open tasks around, the list turns into a picker first.
    func beginStart() {
        guard phase == .idle else { return }
        if pickAtStart && todos.contains(where: { canPick($0.id) }) {
            chosen = []
            choosing = true
        } else {
            start()
        }
    }

    /// Only open tasks without subtasks can be picked (the same tasks a plan counts).
    func canPick(_ id: UUID) -> Bool { isLeaf(id) && todos.contains { $0.id == id && !$0.done } }

    func togglePick(_ id: UUID) {
        guard choosing, canPick(id) else { return }
        if chosen.contains(id) { chosen.remove(id) } else { chosen.insert(id) }
    }

    func cancelPick() { choosing = false; chosen = [] }

    func start() {
        choosing = false
        finishReview()
        sessionStart = Date(); lastActive = Date()
        worked = 0
        target = targetOn ? TimeInterval(targetMinutes * 60) : 0
        targetAlerted = false
        breakTotal = 0
        sessionNotes = []
        sessionApps = [:]; sessionSites = [:]
        // Picked tasks are the plan; without a pick, every open task is
        planned = chosen.isEmpty ? Set(todos.filter { !$0.done && isLeaf($0.id) }.map(\.id)) : chosen
        log("start", todos.filter { planned.contains($0.id) }.map(\.title).joined(separator: " | "))
        startTicker()
        runInterval(TimeInterval(minutes * 60), fresh: true)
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
        runInterval(remaining, fresh: false)
        focus(true)
    }

    func submitCheckIn() {
        guard phase == .checkIn else { return }
        commitCheckIn()
        runInterval(TimeInterval(minutes * 60), fresh: true)
        onHidePanel?()   // answered: back to work
    }

    func extendTarget() {
        target += 15 * 60
        targetAlerted = shownWorked >= target
        log("target_extend", "now \(fmtHM(target))")
    }

    func end() {
        guard phase != .idle else { return }
        switch phase {
        case .paused:  pausedAt = nil; breakElapsed = 0; breakLength = 0   // a pause at the end isn't a break
        case .checkIn: commitCheckIn()
        default:       sampleNow()
        }
        mergeIntervalUsage()
        let now = Date()
        if phase == .running { lastActive = now }
        // Ended after a pause or an unanswered check-in: the session ends when work stopped, not at this click
        let endAt = min(lastActive, now)
        // Picked tasks left open turn pink until done; picked tasks that got done lose the mark
        var updated = todos
        for i in updated.indices where chosen.contains(updated[i].id) {
            updated[i].missedAt = updated[i].done ? nil : now
        }
        if !chosen.isEmpty { todos = updated }
        review = SessionReview(
            start: sessionStart ?? now, end: endAt, worked: worked, breaks: breakTotal, target: target,
            plannedDone: plannedDone, plannedTotal: planned.count,
            picked: !chosen.isEmpty,
            plannedItems: todos.filter { planned.contains($0.id) }.map { ($0.title, $0.done) },
            unplannedDone: unplannedDoneTodos.map(\.title),
            notes: sessionNotes,
            apps: top(sessionApps), sites: top(sessionSites))
        log("end", "worked \(fmtHM(worked)), breaks \(fmtHM(breakTotal)), planned \(plannedDone)/\(planned.count) done, +\(unplannedDone) unplanned",
            worked: worked, until: endAt)
        phase = .idle; planned = []; chosen = []; sessionStart = nil; worked = 0; target = 0
        recentApps = []; recentSites = []; sessionApps = [:]; sessionSites = [:]
        reviewElapsed = 0; countReview = true   // ticker keeps running to time the review
        focus(false)
    }

    /// Closes the review: logs its open time if it counts as work (History adds it to the session).
    func finishReview() {
        guard review != nil else { return }
        if countReview, reviewElapsed >= 1 {
            log("review", "review time added", worked: reviewElapsed)
        }
        review = nil   // part 2 (apps, websites) is gone with it
        reviewElapsed = 0
        if phase == .idle { ticker?.invalidate(); ticker = nil }
    }

    // MARK: Internals
    /// Saves check-in part 1 (note, tasks, interval time) and deletes part 2 (apps, websites).
    private func commitCheckIn() {
        if countAnswer { worked += answerElapsed; lastActive = Date() }   // answering counted: work ran until now
        let tasks = doneThisInterval
        let secs = worked - workedAtIntervalStart
        log("checkin", note, worked: secs, tasks: tasks)
        if !note.isEmpty || !tasks.isEmpty {
            sessionNotes.append(Session.Note(at: Date(), text: note, worked: secs, tasks: tasks))
        }
        note = ""
        recentApps = []; recentSites = []
        answerElapsed = 0; countAnswer = true
    }

    /// Closes the current pause: adds it to the session's break total and logs its length.
    private func finishBreak() {
        breakTotal += breakElapsed
        log("resume", "after \(fmtMin(breakElapsed))")
        pausedAt = nil; breakElapsed = 0; breakLength = 0
    }

    /// `fresh` starts a new interval (resets per-interval bookkeeping); false continues after a pause.
    private func runInterval(_ seconds: TimeInterval, fresh: Bool) {
        if fresh { intervalStart = Date(); workedAtIntervalStart = worked }
        phase = .running
        remaining = seconds
        endsAt = Date().addingTimeInterval(seconds)
    }

    /// One 1-second ticker from Start until the review is closed; each tick acts by phase.
    private func startTicker() {
        lastTick = Date()
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        let now = Date()
        let dt = min(now.timeIntervalSince(lastTick), 2)   // cap: time asleep doesn't count
        lastTick = now

        switch phase {
        case .idle:
            guard review != nil else { return }
            reviewElapsed += dt
            if reviewElapsed >= awayAfter, reviewElapsed - dt < awayAfter { countReview = false }
            return
        case .paused:
            // Break timer; tell once when it's over (resuming stays manual)
            if let pausedAt { breakElapsed = now.timeIntervalSince(pausedAt) }
            if breakOver, !breakAlerted { breakAlerted = true; log("break_over"); onAlert?() }
            return
        case .checkIn:
            answerElapsed += dt
            if answerElapsed >= awayAfter, answerElapsed - dt < awayAfter { countAnswer = false }
            checkTarget()
            return
        case .running:
            break
        }
        guard let endsAt else { return }

        worked += dt
        lastActive = now
        sinceSample += dt
        if sinceSample >= 5 { sampleNow() }
        checkTarget()

        remaining = max(0, endsAt.timeIntervalSinceNow)
        guard remaining == 0 else { return }

        // Interval over → freeze the activity report and ask for the check-in
        sampleNow()
        recentApps = top(sampler.apps); recentSites = top(sampler.sites)
        mergeIntervalUsage()
        phase = .checkIn
        answerElapsed = 0; countAnswer = true
        log("checkin_due")
        onAlert?()
    }

    private func checkTarget() {   // tell once; the session keeps running until End
        guard target > 0, !targetAlerted, shownWorked >= target else { return }
        targetAlerted = true
        log("target_reached")
        onAlert?()
    }

    private func sampleNow() { sampler.sample(sinceSample); sinceSample = 0 }

    /// Adds the interval's usage to the session totals (for the review) and clears the sampler.
    private func mergeIntervalUsage() {
        sessionApps.merge(sampler.apps, uniquingKeysWith: +)
        sessionSites.merge(sampler.sites, uniquingKeysWith: +)
        sampler.reset()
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
        if quickAdd { quickAdd = false; onHidePanel?() }   // quick capture via ⌃⌥T closes again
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
            if updated[i].notionID != nil { updated[i].notionPending = done ? true : nil }   // Notion never unchecks
        }
        todos = updated
        if done, todos.contains(where: { $0.notionPending == true }) { onNotionCheck?() }
        log(done ? "todo_done" : "todo_undone", item.title)
    }

    /// Notion has checked this task too.
    func markPushed(_ id: UUID) {
        if let i = todos.firstIndex(where: { $0.id == id }) { todos[i].notionPending = nil }
    }

    /// Mirrors Notion: updates titles and nesting, adds new tasks, drops open tasks gone from Notion
    /// (done ones stay in the Done list).
    /// A task checked in FocusLog stays checked; a task checked in Notion gets checked here.
    /// Tasks already done in Notion that aren't in FocusLog are not imported. FocusLog-only tasks are kept.
    func applyNotion(_ items: [NotionItem]) {
        var existing = Dictionary(todos.compactMap { t in t.notionID.map { ($0, t) } }, uniquingKeysWith: { a, _ in a })
        var mirrored: [Todo] = []
        func add(_ items: [NotionItem], parent: UUID?, section: String?) {
            for it in items {
                guard existing[it.id] != nil || !it.allChecked else { continue }
                var t = existing.removeValue(forKey: it.id) ?? Todo(title: it.title, notionID: it.id)
                t.title = it.title
                t.parentID = parent
                t.section = it.section ?? section   // subtasks inherit their parent's heading
                t.notionCheckProperty = it.checkProperty
                if it.checked && !t.done { t.done = true; t.doneAt = Date() }
                if it.checked { t.notionPending = nil }   // already checked there
                mirrored.append(t)
                add(it.children, parent: t.id, section: t.section)
            }
        }
        add(items, parent: nil, section: nil)
        let keptDone = todos.filter { t in t.done && t.notionID.map { existing[$0] != nil } == true }
        todos = mirrored + keptDone + todos.filter { $0.notionID == nil }
        // Safe during a session: kept tasks keep their ids; drop plan entries whose task left Notion
        let ids = Set(todos.map(\.id))
        planned.formIntersection(ids); chosen.formIntersection(ids)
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

    /// Encodes here, writes in the background (in order), so a save never holds up the panel.
    private func saveTodos() {
        let enc = JSONEncoder(); enc.outputFormatting = .prettyPrinted; enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(todos) else { return }
        let url = todosURL
        diskQueue.async { try? data.write(to: url, options: .atomic) }
    }

    /// Appends one JSON line per event. App/website usage is never logged.
    private func log(_ kind: String, _ text: String = "", worked: TimeInterval? = nil, tasks: [String]? = nil,
                     until: Date? = nil) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let event = Event(at: Date(), kind: kind, text: text, worked: worked, tasks: tasks, until: until)
        guard var line = try? enc.encode(event) else { return }
        line.append(0x0A)
        let url = eventsURL
        diskQueue.async {   // same queue as todos.json, so writes stay in order
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(line); try? h.close()
            } else {
                try? line.write(to: url)
            }
        }
    }
}
