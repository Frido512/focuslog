import AppKit

/// Finds a newer build on the repository's "latest" GitHub release and installs it on request.
/// The CI build writes the repository and commit into Info.plist (FocusLogRepo, FocusLogBuild); a local build has
/// neither, so it never looks for updates. A private repository needs a GitHub token (read-only), kept in the Keychain.
@MainActor
final class Updater: ObservableObject {
    struct Release { let notes: String; let assetURL: URL }

    @Published private(set) var available: Release?
    @Published private(set) var status = ""
    @Published private(set) var busy = false
    @Published private(set) var hasToken = Keychain.read("github-token") != nil
    @Published var autoCheck = UserDefaults.standard.object(forKey: "autoCheckUpdates") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoCheck, forKey: "autoCheckUpdates") }
    }

    let repo = Bundle.main.object(forInfoDictionaryKey: "FocusLogRepo") as? String
    let build = Bundle.main.object(forInfoDictionaryKey: "FocusLogBuild") as? String
    var enabled: Bool { repo != nil && build != nil }
    var shortBuild: String { build.map { String($0.prefix(7)) } ?? "local build" }

    private struct Failure: LocalizedError { let errorDescription: String? }

    func saveToken(_ token: String) {
        Keychain.write("github-token", token.trimmingCharacters(in: .whitespacesAndNewlines))
        hasToken = Keychain.read("github-token") != nil
        status = hasToken ? "Token saved." : "Token removed."
    }

    /// Asks GitHub for the "latest" release; it is new if its notes don't name this build's commit.
    func check() async {
        guard let repo, let build, !busy else { return }
        busy = true; defer { busy = false }
        do {
            let (data, code) = try await get("https://api.github.com/repos/\(repo)/releases/tags/latest",
                                             accept: "application/vnd.github+json")
            if code == 404 || code == 401 {
                throw Failure(errorDescription: hasToken ? "GitHub refused the token (\(code))."
                              : "Release not visible: a private repository needs a GitHub token.")
            }
            guard code == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let assets = json["assets"] as? [[String: Any]],
                  let zip = assets.first(where: { $0["name"] as? String == "FocusLog.zip" }),
                  let url = (zip["url"] as? String).flatMap(URL.init(string:))
            else { throw Failure(errorDescription: "Unexpected answer from GitHub (\(code)).") }
            let notes = json["body"] as? String ?? ""
            available = notes.contains(build) ? nil : Release(notes: notes, assetURL: url)
            status = available == nil ? "Up to date (checked \(Date().formatted(date: .omitted, time: .shortened)))."
                                      : "Update available."
        } catch {
            status = error.localizedDescription
        }
    }

    /// One line describing the update: the commit message the release notes carry, if any.
    var summary: String {
        let lines = (available?.notes ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.first { !$0.isEmpty && !$0.hasPrefix("Built from") } ?? "New build"
    }

    /// Downloads and unpacks the new app, then quits; a helper swaps the bundles once FocusLog has exited and reopens it.
    func install() async {
        guard let release = available, !busy else { return }
        let current = Bundle.main.bundleURL
        guard !current.path.contains("/AppTranslocation/") else {
            status = "Move FocusLog.app to Applications first, open it from there, then update."; return
        }
        guard FileManager.default.isWritableFile(atPath: current.deletingLastPathComponent().path) else {
            status = "No permission to replace the app in \(current.deletingLastPathComponent().path)."; return
        }
        busy = true; defer { busy = false }
        status = "Downloading…"
        do {
            let (file, code) = try await download(release.assetURL)
            guard code == 200 else { throw Failure(errorDescription: "Download failed (\(code)).") }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FocusLog-update-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard run("/usr/bin/ditto", ["-x", "-k", file.path, dir.path]) == 0 else {
                throw Failure(errorDescription: "Couldn't unpack the download.")
            }
            let new = dir.appendingPathComponent("FocusLog.app")
            // Only ever replace FocusLog with FocusLog
            guard Bundle(url: new)?.bundleIdentifier == Bundle.main.bundleIdentifier,
                  run("/usr/bin/codesign", ["--verify", new.path]) == 0 else {
                throw Failure(errorDescription: "The download isn't a valid FocusLog.app.")
            }
            // Waits for this process to exit, swaps the bundles (keeping the old one if the move fails), reopens
            let script = """
                while kill -0 "$0" 2>/dev/null; do sleep 0.2; done
                mv "$1" "$1.old" && { mv "$2" "$1" && rm -rf "$1.old" || mv "$1.old" "$1"; }
                open "$1"
                """
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", script, "\(ProcessInfo.processInfo.processIdentifier)", current.path, new.path]
            try p.run()
            NSApp.terminate(nil)   // ends a running session and logs an open review first
        } catch {
            status = error.localizedDescription
        }
    }

    // MARK: Networking
    private func request(_ url: URL, accept: String) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue(accept, forHTTPHeaderField: "Accept")
        if let t = Keychain.read("github-token") { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        return r
    }

    private func get(_ url: String, accept: String) async throws -> (Data, Int) {
        let (d, r) = try await URLSession.shared.data(for: request(URL(string: url)!, accept: accept))
        return (d, (r as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// GitHub answers an asset request with a redirect to a storage host, which must not get the token.
    private func download(_ url: URL) async throws -> (URL, Int) {
        let (file, r) = try await URLSession.shared.download(for: request(url, accept: "application/octet-stream"),
                                                             delegate: DropAuthOnRedirect())
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("FocusLog-\(UUID().uuidString).zip")
        try FileManager.default.moveItem(at: file, to: kept)   // the system deletes `file` when this returns
        return (kept, (r as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}

private final class DropAuthOnRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        var r = request
        r.setValue(nil, forHTTPHeaderField: "Authorization")
        return r
    }
}
