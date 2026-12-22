import AppKit

/// Samples the frontmost app and, for browsers, the active tab's domain.
/// Memory only: the Store reads it at check-in and resets it.
@MainActor
final class UsageSampler {
    private(set) var apps: [String: TimeInterval] = [:]
    private(set) var sites: [String: TimeInterval] = [:]
    private var asking = false   // a tab query is still running: skip, don't pile up

    /// Credits `dt` seconds to whatever is in front right now.
    func sample(_ dt: TimeInterval) {
        guard dt > 0, let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }   // ignore FocusLog itself
        apps[app.localizedName ?? "Unknown", default: 0] += dt

        // Browser in front → ask it for the tab URL. Apple events can take seconds (a busy browser, the first-time
        // permission prompt), so they run on a background queue; the main thread, and so the panel, never waits.
        guard let id = app.bundleIdentifier, TabReader.supports(id), !asking else { return }
        asking = true
        TabReader.queue.async {
            let host = TabReader.host(of: id)
            Task { @MainActor in
                self.asking = false
                if let host { self.sites[host, default: 0] += dt }
            }
        }
    }

    func reset() { apps = [:]; sites = [:] }
}

/// AppleScript access to the active browser tab. All script work stays on `queue` (NSAppleScript isn't thread-safe).
private enum TabReader {
    static let queue = DispatchQueue(label: "FocusLog.tabs", qos: .utility)

    // Browser bundle id → AppleScript returning the active tab's URL (Firefox has no AppleScript support)
    private static let sources: [String: String] = {
        let chromium = ["com.google.Chrome", "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac"]
        var s = Dictionary(uniqueKeysWithValues: chromium.map {
            ($0, "tell application id \"\($0)\" to get URL of active tab of front window")
        })
        s["com.apple.Safari"] = "tell application id \"com.apple.Safari\" to get URL of current tab of front window"
        return s
    }()
    private static var scripts: [String: NSAppleScript] = [:]   // used on `queue` only

    static func supports(_ id: String) -> Bool { sources[id] != nil }

    /// The tab's domain without "www."; call on `queue`.
    static func host(of id: String) -> String? {
        if scripts[id] == nil, let src = sources[id] { scripts[id] = NSAppleScript(source: src) }
        guard let url = scripts[id]?.executeAndReturnError(nil).stringValue, var host = URL(string: url)?.host
        else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }
}
