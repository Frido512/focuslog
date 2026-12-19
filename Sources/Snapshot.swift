import AppKit
import SwiftUI

/// Developer aid: `FocusLog --snapshot <prefix>` renders the panel with sample tasks into
/// `<prefix>-few.png`, `-many.png`, `-pick.png` (picking tasks) and `-picked.png` (session running), then exits. CI uses it to show what the panel looks like.
/// It works in a temporary folder, so it never touches the user's real data.
enum Snapshot {
    @MainActor static func run(prefix: String) {
        NSApplication.shared.setActivationPolicy(.accessory)
        for (name, count) in [("few", 3), ("many", 30), ("pick", 12), ("picked", 12)] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("focuslog-snapshot-\(name)")
            try? FileManager.default.removeItem(at: dir)
            let store = Store(dir: dir)
            store.todos = sample(count)
            store.pickAtStart = true
            if name == "pick" || name == "picked" {
                // A task left over from an earlier pick (pink), then pick two tasks
                if let i = store.todos.firstIndex(where: { store.canPick($0.id) }) { store.todos[i].missedAt = Date() }
                store.beginStart()
                for t in store.todos.filter({ store.canPick($0.id) }).dropFirst(1).prefix(2) { store.togglePick(t.id) }
                if name == "picked" { store.start() }
            }

            let host = NSHostingController(rootView: ContentView(s: store, notion: NotionSync(), updater: Updater()))
            host.sizingOptions = .preferredContentSize
            let window = NSWindow(contentViewController: host)
            window.orderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(2))   // let SwiftUI measure and re-layout

            let view = host.view
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: "\(prefix)-\(name).png"))
            }
            print("\(name): \(count) tasks, window \(Int(window.frame.width))×\(Int(window.frame.height))")
            window.close()
        }
    }

    /// Two Notion-style weeks with subtasks, then local tasks.
    private static func sample(_ count: Int) -> [Todo] {
        var out: [Todo] = []
        for i in 1...count {
            let subjects = ["Week 50 › Math", "Week 50 › Physics", "Week 51 › Math"]
            let section: String? = i <= count * 3 / 4 ? subjects[min((i - 1) * 4 / max(count, 1), 2)] : nil
            var t = Todo(title: "Sample task \(i)", done: i % 5 == 0)
            t.section = section
            t.notionID = section == nil ? nil : "sample-\(i)"
            if i % 4 == 0, let parent = out.last, parent.parentID == nil {
                t.parentID = parent.id   // every 4th task is a subtask of the one before
            }
            out.append(t)
        }
        return out
    }
}
