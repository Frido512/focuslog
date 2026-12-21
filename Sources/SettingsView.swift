import SwiftUI

/// Notion connection: token (stored in the Keychain), page/database links, toggle choice.
struct SettingsView: View {
    @ObservedObject var sync: NotionSync
    @ObservedObject var store: Store
    @ObservedObject var updater: Updater
    @State private var token = ""
    @State private var githubToken = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Session").font(.headline)
            Toggle("Pick the tasks to work on when starting a session", isOn: $store.pickAtStart)
            Divider()

            Text("Notion").font(.headline)

            HStack {
                SecureField(sync.hasToken ? "Token saved; paste a new one to replace it" : "Integration token", text: $token)
                    .onSubmit(saveToken)   // Enter saves too
                Button("Save", action: saveToken).disabled(token.isEmpty)
            }
            Label(sync.hasToken ? "Token saved in the Keychain" : "No token saved yet",
                  systemImage: sync.hasToken ? "checkmark.circle.fill" : "exclamationmark.circle")
                .font(.caption).foregroundStyle(sync.hasToken ? Color.green : Color.orange)

            Text("Pages or databases, one link per line").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $sync.sources)
                .font(.callout)
                .frame(height: 70)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))

            Picker("On pages with toggles, read", selection: $sync.pick) {
                ForEach(WeekPick.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("Show toggle titles (e.g. weeks) as headings in the task list", isOn: $store.showHeadings)
            Toggle("Check tasks in Notion when I check them here (nothing else is written)", isOn: $sync.writeChecks)

            HStack {
                Button("Sync now") { Task { await sync.sync(store) } }.disabled(sync.busy)
                Text(sync.busy ? "Syncing…" : sync.status).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("""
                 Setup: on notion.so/profile/integrations create an internal integration and copy its secret. \
                 Then open each page or database in Notion → ••• → Connections → add the integration. \
                 To check tasks in Notion, the integration needs "Update content" (in its capabilities). \
                 FocusLog syncs at launch, at each check-in, after each session and every 30 minutes.
                 """)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            updates
        }
        .padding()
        .frame(width: 460)
    }

    /// Updates from the GitHub release "latest"; only builds made by CI know their repository and commit.
    @ViewBuilder private var updates: some View {
        Divider()
        Text("Updates").font(.headline)
        if updater.enabled {
            Toggle("Check for new builds automatically (at launch and every 6 hours)", isOn: $updater.autoCheck)
            HStack {
                SecureField(updater.hasToken ? "GitHub token saved; paste a new one to replace it"
                                             : "GitHub token (only for a private repository)", text: $githubToken)
                    .onSubmit(saveGitHubToken)
                Button("Save", action: saveGitHubToken).disabled(githubToken.isEmpty)
                if updater.hasToken { Button("Remove") { updater.saveToken("") } }
            }
            HStack {
                Button("Check now") { Task { await updater.check() } }.disabled(updater.busy)
                if updater.available != nil {
                    Button("Install") { Task { await updater.install() } }.disabled(updater.busy || store.phase != .idle)
                }
                Text(updater.busy ? "Working…" : updater.status).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("""
                 Build \(updater.shortBuild). A private repository needs a fine-grained GitHub token with read-only \
                 access to its contents (github.com → Settings → Developer settings). It is kept in the Keychain.
                 """)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("This is a local build: it doesn't check for updates.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func saveGitHubToken() {
        guard !githubToken.isEmpty else { return }
        updater.saveToken(githubToken)
        githubToken = ""
        Task { await updater.check() }
    }

    /// Saves the token, then syncs right away if links are already there.
    private func saveToken() {
        guard !token.isEmpty else { return }
        sync.saveToken(token)
        token = ""
        if sync.configured { Task { await sync.sync(store) } }
    }
}
