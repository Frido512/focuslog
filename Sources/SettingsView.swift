import SwiftUI

/// Notion connection: token (stored in the Keychain), page/database links, toggle choice.
struct SettingsView: View {
    @ObservedObject var sync: NotionSync
    @ObservedObject var store: Store
    @State private var token = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Session").font(.headline)
            Toggle("Pick the tasks to work on when starting a session", isOn: $store.pickAtStart)
            Divider()

            Text("Notion (read-only)").font(.headline)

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

            HStack {
                Button("Sync now") { Task { await sync.sync(store) } }.disabled(sync.busy)
                Text(sync.busy ? "Syncing…" : sync.status).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("""
                 Setup: on notion.so/profile/integrations create an internal integration and copy its secret. \
                 Then open each page or database in Notion → ••• → Connections → add the integration. \
                 FocusLog only reads; it syncs at launch, after each session and every 30 minutes.
                 """)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
        .frame(width: 460)
    }

    /// Saves the token, then syncs right away if links are already there.
    private func saveToken() {
        guard !token.isEmpty else { return }
        sync.saveToken(token)
        token = ""
        if sync.configured { Task { await sync.sync(store) } }
    }
}
