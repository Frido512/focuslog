import Foundation
import Security

/// A to-do read from Notion; nested to-dos become children (subtasks).
struct NotionItem {
    let id: String
    let title: String
    let checked: Bool
    var children: [NotionItem] = []
    var section: String? = nil   // text lines it sits under, e.g. "Uni › Week 50"; shown as a heading
    var allChecked: Bool { checked && children.allSatisfy(\.allChecked) }
}

/// Which part of a page to read when the page groups to-dos in toggles (e.g. one toggle per week).
enum WeekPick: String, CaseIterable, Identifiable {
    case all = "Whole page", last = "Last toggle", first = "First toggle"
    var id: String { rawValue }
}

/// Tokens kept in the macOS Keychain (never in files or UserDefaults): Notion, and GitHub for updates.
enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "FocusLog",
         kSecAttrAccount as String: account]
    }

    static func read(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    /// nil or "" deletes the entry.
    static func write(_ account: String, _ value: String?) {
        SecItemDelete(query(account) as CFDictionary)
        guard let v = value, !v.isEmpty else { return }
        var q = query(account)
        q[kSecValueData as String] = Data(v.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }

    static var token: String? {   // Notion
        get { read("notion-token") }
        set { write("notion-token", newValue) }
    }
}

/// Read-only Notion API client: reads to-dos from pages and rows from databases.
struct NotionClient {
    struct APIError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    let token: String

    /// Reads every source (page or database link/ID), in order. Databases are detected automatically.
    func fetch(sources: [String], pick: WeekPick) async throws -> [NotionItem] {
        var all: [NotionItem] = []
        for source in sources {
            guard let id = Self.id(from: source) else { throw APIError(message: "Not a Notion link: \(source)") }
            if let db = try? await request("databases/\(id)"), db["object"] as? String == "database" {
                all += try await queryDatabase(id)
            } else {
                all += try await readPage(id, pick: pick)
            }
        }
        return all
    }

    /// The 32-hex-digit ID at the end of a Notion link (or a bare ID, with or without dashes).
    static func id(from link: String) -> String? {
        let path = link.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init) ?? link
        let hex = path.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).lowercased().filter { $0 != "-" }
        let last = String(hex.suffix(32))
        return last.count == 32 && last.allSatisfy(\.isHexDigit) ? last : nil
    }

    // MARK: Pages
    private func readPage(_ id: String, pick: WeekPick) async throws -> [NotionItem] {
        let top = try await children(of: id)
        if pick != .all, let chosen = pick == .last ? top.last(where: Self.isSection) : top.first(where: Self.isSection) {
            return try await collect([chosen], path: [])
        }
        return try await collect(top, path: [])
    }

    /// Toggles and toggleable headings group to-dos (e.g. one per week, or one list of weeks per area).
    private static func isSection(_ block: [String: Any]) -> Bool {
        guard let type = block["type"] as? String else { return false }
        if type == "toggle" { return true }
        return type.hasPrefix("heading_") && ((block[type] as? [String: Any])?["is_toggleable"] as? Bool ?? false)
    }

    /// Block types whose text can label to-dos as a heading.
    private static let textTypes: Set<String> = ["paragraph", "bulleted_list_item", "numbered_list_item",
                                                 "toggle", "quote", "callout"]

    /// To-dos among `blocks`, in page order; nested to-dos become children. Only to-dos become tasks.
    /// Every other text line becomes part of a to-do's heading path ("Week 50 › Math"): a line with nested
    /// content heads that content; a line without heads only the to-dos after it on its level, never later groups.
    /// Headings ("#" blocks) and text starting with "#" are not shown, but start a new group and their content
    /// is still read. Sub-pages and databases inside the page are skipped.
    private func collect(_ blocks: [[String: Any]], path: [String]) async throws -> [NotionItem] {
        var out: [NotionItem] = []
        var label: String?   // last text line without nested content on this level
        for b in blocks {
            guard let type = b["type"] as? String, let id = b["id"] as? String,
                  type != "child_page", type != "child_database" else { continue }
            let hasChildren = b["has_children"] as? Bool ?? false
            let body = b[type] as? [String: Any]
            let text = Self.text(body?["rich_text"])
            let here = path + (label.map { [$0] } ?? [])

            if type == "to_do" {
                var item = NotionItem(id: id, title: text.isEmpty ? "Untitled" : text,
                                      checked: body?["checked"] as? Bool ?? false,
                                      section: here.isEmpty ? nil : here.joined(separator: " › "))
                if hasChildren { item.children = try await collect(children(of: id), path: here) }
                if !text.isEmpty || !item.children.isEmpty { out.append(item) }
            } else if type.hasPrefix("heading_") || text.hasPrefix("#") {
                label = nil
                if hasChildren { out += try await collect(children(of: id), path: path) }
            } else if Self.textTypes.contains(type), !text.isEmpty, hasChildren {
                // A line with nested content is its own group, beside (not under) earlier lines
                label = nil
                out += try await collect(children(of: id), path: path + [text])
            } else if Self.textTypes.contains(type), !text.isEmpty, type != "toggle" {
                label = text   // heads the to-dos that follow on this level (an empty toggle heads nothing)
            } else if hasChildren {   // columns, synced blocks, empty lines with content…
                out += try await collect(children(of: id), path: here)
            }
        }
        return out
    }

    private func children(of id: String) async throws -> [[String: Any]] {
        var out: [[String: Any]] = []
        var cursor: String?
        repeat {
            let json = try await request("blocks/\(id)/children?page_size=100" + (cursor.map { "&start_cursor=\($0)" } ?? ""))
            out += json["results"] as? [[String: Any]] ?? []
            cursor = json["has_more"] as? Bool == true ? json["next_cursor"] as? String : nil
        } while cursor != nil
        return out
    }

    // MARK: Databases
    /// Each row is a task: its title property is the name, its checkbox property is done
    /// (with several checkboxes, the first by name).
    private func queryDatabase(_ id: String) async throws -> [NotionItem] {
        var out: [NotionItem] = []
        var cursor: String?
        repeat {
            var body: [String: Any] = ["page_size": 100]
            if let cursor { body["start_cursor"] = cursor }
            let json = try await request("databases/\(id)/query", body: body)
            for row in json["results"] as? [[String: Any]] ?? [] {
                guard let rowID = row["id"] as? String,
                      let props = row["properties"] as? [String: [String: Any]] else { continue }
                let sorted = props.sorted { $0.key < $1.key }.map(\.value)
                let title = sorted.first { $0["type"] as? String == "title" }.map { Self.text($0["title"]) } ?? ""
                let checked = sorted.first { $0["type"] as? String == "checkbox" }?["checkbox"] as? Bool ?? false
                if !title.isEmpty { out.append(NotionItem(id: rowID, title: title, checked: checked)) }
            }
            cursor = json["has_more"] as? Bool == true ? json["next_cursor"] as? String : nil
        } while cursor != nil
        return out
    }

    // MARK: HTTP
    private func request(_ path: String, body: [String: Any]? = nil, retry: Bool = true) async throws -> [String: Any] {
        guard let url = URL(string: "https://api.notion.com/v1/" + path) else { throw APIError(message: "Bad request") }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if status == 429, retry {   // rate limited: wait as told, then try once more
            let wait = Double(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 1
            try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            return try await request(path, body: body, retry: false)
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        switch status {
        case 200: return json
        case 401: throw APIError(message: "Notion rejected the token. Paste it again in Settings.")
        case 404: throw APIError(message: "Notion can't see a page. Open it in Notion → ••• → Connections → add your integration.")
        default:  throw APIError(message: json["message"] as? String ?? "Notion error \(status)")
        }
    }

    private static func text(_ rich: Any?) -> String {
        ((rich as? [[String: Any]]) ?? []).compactMap { $0["plain_text"] as? String }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Notion settings and sync state. Sync is read-only and runs only between sessions, so a plan never changes mid-session.
@MainActor
final class NotionSync: ObservableObject {
    @Published var sources = UserDefaults.standard.string(forKey: "notionSources") ?? "" {
        didSet { UserDefaults.standard.set(sources, forKey: "notionSources") }
    }
    @Published var pick = WeekPick(rawValue: UserDefaults.standard.string(forKey: "notionPick") ?? "") ?? .all {
        didSet { UserDefaults.standard.set(pick.rawValue, forKey: "notionPick") }
    }
    @Published private(set) var hasToken = Keychain.token != nil
    @Published private(set) var status = ""
    @Published private(set) var busy = false

    /// One link per line.
    var links: [String] {
        sources.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    var configured: Bool { hasToken && !links.isEmpty }

    /// Stores the token and reports whether the Keychain accepted it.
    func saveToken(_ token: String) {
        Keychain.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        hasToken = Keychain.token != nil
        status = hasToken ? "Token saved." : "Couldn't save the token in the Keychain."
    }

    /// Syncs, or says in `status` what is missing.
    func sync(_ store: Store) async {
        guard !busy else { return }
        guard let token = Keychain.token else { status = "Paste your token and click Save first."; return }
        guard !links.isEmpty else { status = "Add a page or database link (one per line)."; return }
        busy = true
        defer { busy = false }
        do {
            let items = try await NotionClient(token: token).fetch(sources: links, pick: pick)
            store.applyNotion(items)
            status = "Synced \(Self.count(items)) tasks at \(Date().formatted(date: .omitted, time: .shortened))"
        } catch {
            status = error.localizedDescription
        }
    }

    private static func count(_ items: [NotionItem]) -> Int { items.reduce(0) { $0 + 1 + count($1.children) } }
}
