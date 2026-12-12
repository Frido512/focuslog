# FocusLog: working rules

Write everything as if this repository is public. It may become public at any time.

- Leave secrets, tokens, passwords, server names, hostnames, IP addresses and personal data out of code, comments,
  commits and docs. Machine-specific settings (e.g. a future sync server) are entered in the app and stored locally
  (UserDefaults or Keychain).
- Use placeholders in examples, and write code, comments, commit messages and docs in English so a stranger can
  follow them without private context.
- Keep the README accurate for a stranger: what the app does, how to install it, what it stores and where.
- Privacy by default: activity data stays on the user's Mac, and the README says exactly what is recorded.
- Stay minimal: native Swift/SwiftUI, macOS 13+, no third-party dependencies unless clearly worth it.
- Every push to `main` builds on GitHub Actions and replaces the `latest` release; keep that build green.
