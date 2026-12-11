import AppKit

/// Samples the frontmost app and, for browsers, the active tab's domain.
/// Memory only: the Store reads it at check-in and resets it.
@MainActor
final class UsageSampler {
    private(set) var apps: [String: TimeInterval] = [:]
    private(set) var sites: [String: TimeInterval] = [:]

    // Browser bundle id → AppleScript returning the active tab's URL (Firefox has no AppleScript support)
    private let tabScripts: [String: NSAppleScript] = {
        let chromium = ["com.google.Chrome", "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac"]
        var s = Dictionary(uniqueKeysWithValues: chromium.map {
            ($0, "tell application id \"\($0)\" to get URL of active tab of front window")
        })
        s["com.apple.Safari"] = "tell application id \"com.apple.Safari\" to get URL of current tab of front window"
        return s.compactMapValues { NSAppleScript(source: $0) }
    }()

    /// Credits `dt` seconds to whatever is in front right now.
    func sample(_ dt: TimeInterval) {
        guard dt > 0, let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }   // ignore FocusLog itself
        apps[app.localizedName ?? "Unknown", default: 0] += dt

        // Browser in front → ask it for the tab URL (first time triggers a macOS permission prompt)
        guard let id = app.bundleIdentifier, let script = tabScripts[id],
              let url = script.executeAndReturnError(nil).stringValue,
              var host = URL(string: url)?.host else { return }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        sites[host, default: 0] += dt
    }

    func reset() { apps = [:]; sites = [:] }
}
