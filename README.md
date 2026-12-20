# SessionOrb

**English** | [简体中文](README.zh-CN.md)

A lightweight, native macOS floating orb for monitoring active AI coding sessions across **Codex**, **Antigravity**, and **DeepSeek Harness (DSH)**—with live status indicators, nested side-chat tracking, and one-click jump directly into the conversation.

Built with pure Swift 5.9, SwiftUI, AppKit, and zero third-party dependencies.

---

## Why SessionOrb?

When you run multiple AI agents in parallel across different desktop apps, it is easy to lose track of which session is waiting for your approval, which one is still running in the background, and which one just finished.

SessionOrb stays out of your way as a translucent 36 pt floating orb on your screen:

- **Glanceable status** — the orb glows amber when any session needs your approval, blue while agents are actively running, bright emerald (with count badge) when finished sessions are still unread, muted green when read, and subtle gray when idle.
- **Hover to inspect, leave to dismiss** — hover over the orb to reveal your recent & active sessions (capped to keep noise low), move away to dismiss immediately, or click the pin icon to keep it open.
- **One-click jump** — click any session (or nested side chat) to jump straight to that thread inside its native desktop app.
- **Nested side chats** — side chats / "by the way" threads from both Codex and Antigravity appear directly underneath their parent session and roll up active status to the top.
- **Hide noisy threads** — hover any row to hide conversations you no longer need (persisted locally in `UserDefaults`, restorable anytime from the menu).
- **Local-first & zero-dependency** — reads local SQLite/JSON metadata directly and optionally accepts localhost webhook events on `127.0.0.1:47821`. Nothing ever leaves your Mac.

---

## Supported AI Tools

| Tool | Local Sessions | Remote Sessions | Side Chats | Live Status Detection | Jump Method |
| --- | :---: | :---: | :---: | --- | --- |
| **Codex Desktop** | ✅ | ✅ (SSH / managed hosts) | ✅ Nested | Local SQLite (`sqlite/codex.db`, `state_5.sqlite`, `.codex-global-state.sqlite`) + Codex Desktop local logs (`~/Library/Logs/com.openai.codex/`) — **zero Accessibility needed** | `codex://threads/<id>` deep link (with `hostId` for remote) |
| **Antigravity** | ✅ | ✅ (via Accessibility sidebar scan) | ✅ Nested | Local SQLite (`conversation_summaries.db`), `annotations/*.pbtxt`, `transcript.jsonl`, live Accessibility sidebar & optional Hooks | Accessibility sidebar click + Search Conversations fallback + side-chat tab activation |
| **DeepSeek Harness (DSH)** | ✅ | — | — | Local session cache (`~/.dsh/storages/session_projcache/sessions/*.json`) | `dsh://session/<id>` deep link + sidebar fallback |

### Note on Antigravity Remote Sessions

Antigravity streams remote sessions (`rc~...`) in memory rather than persisting them into local SQLite. To stay completely generic and avoid machine-specific SSH hacks, SessionOrb discovers active remote Antigravity sessions directly from the Antigravity app sidebar via macOS Accessibility when the Antigravity window is open on your Mac (and caches them across macOS Space switches).

---

## Requirements

- **macOS 14.0 (Sonoma)** or later
- **Xcode Command Line Tools** / Swift 5.9+ (for building from source)
- **macOS Accessibility permission** (optional, recommended for Antigravity exact conversation jumping and live remote session detection)

---

## Quick Start

### 1. Clone and Build

```bash
git clone https://github.com/Stanleytowne/session-orb.git
cd session-orb
./scripts/build_app.sh
```

This compiles a release binary and packages `dist/SessionOrb.app`.

### 2. Launch

```bash
open dist/SessionOrb.app
```

You can also drag `dist/SessionOrb.app` into `/Applications` and add it to **System Settings → General → Login Items** to launch on startup.

### 3. Grant Accessibility Permission (Recommended for Antigravity)

Open the orb menu (`...`) → **Enable exact conversation jump permission (Accessibility)**, or go to:

**System Settings → Privacy & Security → Accessibility** and enable **SessionOrb**.

> **Code Signing Tip:** `scripts/build_app.sh` automatically signs the app with your local `Apple Development` certificate if one exists in your Keychain (falling back to ad-hoc signing). Using a stable signing identity ensures macOS preserves your Accessibility trust across local rebuilds. You can also set `SESSION_ORB_SIGN_IDENTITY` or `SESSION_ORB_BUNDLE_ID` explicitly before running the build script.

---

## Optional: Real-Time Webhook & Antigravity Hooks

SessionOrb runs an ultra-lightweight localhost HTTP server (`127.0.0.1:47821`, bound strictly to loopback) that accepts real-time lifecycle events from hooks or custom scripts.

### Endpoints

- `GET /health` → returns `{"ok":true}`
- `POST /v1/event` → updates a session's real-time status overlay
- `GET /debug` → **disabled by default** (`404`); launch with `SESSION_ORB_DEBUG=1` to inspect parsed session state during local development

### Webhook Payload Example

```json
{
  "source": "antigravity",
  "sessionId": "0195f1a2-...",
  "title": "Refactor auth middleware",
  "workspace": "/path/to/repo",
  "status": "waiting_approval",
  "detail": "Waiting for confirmation",
  "timestamp": 1760000000
}
```

Valid `source` values: `codex`, `antigravity`, `deepseek_harness`  
Valid `status` values: `waiting_approval`, `running`, `done`, `error`, `idle`

### Antigravity Hooks Setup

An example non-blocking hook script is included in [`hooks/antigravity_hook.sh`](hooks/antigravity_hook.sh) along with [`hooks/hooks.antigravity.example.json`](hooks/hooks.antigravity.example.json). Replace `/path/to/session-orb` with your local clone path and merge it into your Antigravity hooks configuration.

---

## Project Architecture

```text
Sources/SessionOrb/
├── SessionOrbApp.swift                  # App entry point & menu bar fallback item
├── Models/
│   └── AgentSession.swift               # Core session, status, source & jump target models
├── Services/
│   ├── SessionAdapter.swift             # Common protocol for all AI tool adapters
│   ├── SessionStore.swift               # Polling loop, 24h relevance filter, hide/unhide & webhook merge
│   ├── SessionJumpService.swift         # Deep-link & Accessibility conversation jump routing
│   ├── CodexAdapter.swift               # Codex catalog (codex.db), local/remote SQLite & side-chat adapter
│   ├── CodexDesktopLogReader.swift      # Pure-local Codex Desktop log turn lifecycle state machine
│   ├── AntigravityAdapter.swift         # Antigravity SQLite, pbtxt side-chats & live AX adapter
│   ├── DeepSeekHarnessAdapter.swift     # DeepSeek Harness JSON session cache adapter
│   ├── SQLiteReader.swift               # WAL-safe read-only SQLite3 C wrapper (with snapshot fallback)
│   ├── LocalEventServer.swift           # Loopback-only Network.framework HTTP webhook server
│   └── Accessibility/
│       ├── AXElementHelpers.swift       # Type-safe macOS Accessibility attribute wrappers
│       ├── AXSidebarScanner.swift       # Sidebar scraping, relative age parsing & status inference
│       └── AXSidebarNavigator.swift     # Cross-Space activation, row clicking & search fallback
└── UI/
    ├── FloatingWindowManager.swift      # Always-on-top NSPanel lifecycle, hover & top-edge resize anchoring
    ├── OrbView.swift                    # 36 pt frosted-glass adaptive orb with circular NSVisualEffectView mask
    ├── SessionPopoverView.swift         # Filter bar, header controls & scrollable session list
    ├── SessionRowViews.swift            # Main session rows & nested side-chat sub-rows
    ├── AppIconProvider.swift            # Native macOS app icon loader
    └── VisualEffectView.swift           # AppKit NSVisualEffectView bridge for SwiftUI
```

---

## Development & Testing

Run the unit test suite:

```bash
swift test
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for instructions on adding a new `SessionAdapter` for other AI assistants.

---

## License

Released under the [MIT License](LICENSE).
