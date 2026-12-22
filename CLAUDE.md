# FocusLog: working rules

This repository is public. Write everything with that in mind; the build also scans every commit for secrets (gitleaks) and stops if it finds one.

- Leave secrets, tokens, passwords, server names, hostnames, IP addresses and personal data out of code, comments,
  commits and docs. Machine-specific settings (e.g. a future sync server) are entered in the app and stored locally
  (UserDefaults or Keychain).
- Use placeholders in examples, and write code, comments, commit messages and docs in English so a stranger can
  follow them without private context.
- Keep the README accurate for a stranger: what the app does, how to install it, what it stores and where.
- Privacy by default: activity data stays on the user's Mac, and the README says exactly what is recorded.
- Stay minimal: native Swift/SwiftUI, macOS 13+, no third-party dependencies unless clearly worth it.
- Every push to `main` builds on GitHub Actions and replaces the `latest` release; keep that build green.
- After any change to the panel's layout, check the CI snapshots: the build runs `FocusLog --snapshot panel`
  (sample data in a temporary folder) and prints the `panel-*.png` files (panel states and the stats window) base64-encoded into the
  "Panel snapshots" step log, plus each window's size. A ScrollView whose height comes from measuring its own
  content must never start at height 0: it then never lays out the content and stays empty.
- Keep per-second work small: the 1-second ticker redraws the panel, so derived data (task tree, list) is rebuilt
  only when the tasks change, file writes and log reads run on a background queue, and browser tab queries
  (Apple events, which can take seconds) never run on the main thread.
