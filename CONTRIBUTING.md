# Contributing to SessionOrb

Thanks for your interest in contributing to SessionOrb!

## Development Setup

Requirements:
- macOS 14.0+
- Swift 5.9+ (via Xcode or Command Line Tools)

Clone the repository and run the unit test suite:

```bash
git clone https://github.com/Stanleytowne/session-orb.git
cd session-orb
swift test
```

Build and run the app bundle locally:

```bash
./scripts/build_app.sh
open dist/SessionOrb.app
```

To enable the local debug endpoint (`GET http://127.0.0.1:47821/debug`) during development:

```bash
SESSION_ORB_DEBUG=1 ./dist/SessionOrb.app/Contents/MacOS/SessionOrb
```

## Adding a New AI Tool Adapter

SessionOrb keeps every AI client integration isolated behind the `SessionAdapter` protocol (`Sources/SessionOrb/Services/SessionAdapter.swift`):

1. Add a new case to `SessionSource` in `Sources/SessionOrb/Models/AgentSession.swift` (and a matching filter in `SessionFilter` if desired).
2. Add icon lookup support in `Sources/SessionOrb/UI/AppIconProvider.swift`.
3. Create a new adapter conforming to `SessionAdapter` under `Sources/SessionOrb/Services/`.
4. Register the adapter in `SessionStore` and add jump handling in `SessionJumpService`.
5. Add unit tests in `Tests/SessionOrbTests/SessionOrbTests.swift` using synthetic fixtures (never real user data or local machine paths).

## Design Principles

- **Zero external dependencies** — stick to Swift standard library and native macOS frameworks (`SwiftUI`, `AppKit`, `Network`, `sqlite3`).
- **Generic & privacy-first** — never hardcode personal paths, hostnames, credentials, or machine-specific SSH workarounds.
- **Non-intrusive** — never mutate another AI tool's database or files; read databases via `SQLiteReader` (read-only / WAL-safe snapshot copy).
